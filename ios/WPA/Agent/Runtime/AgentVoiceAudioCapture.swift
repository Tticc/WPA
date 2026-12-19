import AVFoundation
import Foundation

final class NotificationObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func add(_ token: NSObjectProtocol) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    deinit {
        lock.lock()
        let current = tokens
        tokens.removeAll()
        lock.unlock()
        for token in current {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

final class AgentVoiceAudioCapture: @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case invalidInputFormat
        case formatConversionUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidInputFormat:
                return "当前音频输入格式不可用，请检查麦克风或连接设备"
            case .formatConversionUnavailable:
                return "无法初始化语音音频格式转换器"
            }
        }
    }

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var hasInstalledTap = false
    private var activeConverter: AVAudioConverter?
    private var activeTargetFormat: AVAudioFormat?
    private var bufferHandler: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var lastLevelEmitTime: CFAbsoluteTime = 0

    func start(
        targetFormat: AVAudioFormat? = nil,
        onPCMBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onAudioLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        stop()

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw CaptureError.invalidInputFormat
        }

        var converter: AVAudioConverter?
        if let targetFormat, targetFormat != inputFormat {
            guard let created = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                throw CaptureError.formatConversionUnavailable
            }
            created.primeMethod = .none
            converter = created
        }

        lock.lock()
        engine = audioEngine
        hasInstalledTap = false
        activeConverter = converter
        activeTargetFormat = targetFormat
        bufferHandler = onPCMBuffer
        lastLevelEmitTime = 0
        lock.unlock()

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let handler: (@Sendable (AVAudioPCMBuffer) -> Void)?
            let target: AVAudioFormat?
            let currentConverter: AVAudioConverter?
            var shouldEmitLevel = false

            self.lock.lock()
            handler = self.bufferHandler
            target = self.activeTargetFormat
            currentConverter = self.activeConverter
            if now - self.lastLevelEmitTime >= 0.06 {
                self.lastLevelEmitTime = now
                shouldEmitLevel = true
            }
            self.lock.unlock()

            if let handler {
                if let target {
                    let prepared: AVAudioPCMBuffer?
                    if let currentConverter {
                        prepared = Self.convertPCMBuffer(buffer, using: currentConverter, targetFormat: target)
                    } else {
                        prepared = Self.copyPCMBuffer(buffer)
                    }
                    if let prepared, prepared.frameLength > 0 {
                        handler(prepared)
                    }
                } else {
                    handler(buffer)
                }
            }

            if shouldEmitLevel {
                onAudioLevel(Self.normalizedLevel(from: buffer))
            }
        }

        lock.lock()
        hasInstalledTap = true
        lock.unlock()

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        lock.lock()
        let currentEngine = engine
        let hadTap = hasInstalledTap
        engine = nil
        hasInstalledTap = false
        activeConverter = nil
        activeTargetFormat = nil
        bufferHandler = nil
        lastLevelEmitTime = 0
        lock.unlock()

        guard let currentEngine else { return }
        if hadTap {
            currentEngine.inputNode.removeTap(onBus: 0)
        }
        if currentEngine.isRunning {
            currentEngine.stop()
        }
        currentEngine.reset()
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        for index in 0..<srcList.count {
            guard let srcData = srcList[index].mData, let dstData = dstList[index].mData else { continue }
            let byteCount = Int(min(srcList[index].mDataByteSize, dstList[index].mDataByteSize))
            memcpy(dstData, srcData, byteCount)
            dstList[index].mDataByteSize = UInt32(byteCount)
        }
        return copy
    }

    private static func convertPCMBuffer(
        _ source: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = targetFormat.sampleRate / max(source.format.sampleRate, 1)
        let capacity = AVAudioFrameCount((Double(source.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(capacity, 1)) else {
            return nil
        }

        var error: NSError?
        var supplied = false
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return source
        }

        if status == .error || error != nil || output.frameLength == 0 {
            return nil
        }
        return output
    }

    private static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        let samples = channelData[0]
        let step = max(1, frameLength / 128)
        var sumSquares: Float = 0
        var count = 0
        var index = 0
        while index < frameLength {
            let sample = samples[index]
            sumSquares += sample * sample
            count += 1
            index += step
        }
        guard count > 0 else { return 0 }
        let rms = sqrtf(sumSquares / Float(count))
        let db = 20 * log10f(max(rms, 1e-6))
        let minDb: Float = -52
        let maxDb: Float = -8
        let normalized = (db - minDb) / (maxDb - minDb)
        return min(1, max(0, normalized))
    }
}
