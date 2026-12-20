import AVFoundation
import Foundation
import Speech

private final class ModernAssetWarmupRegistry: @unchecked Sendable {
    static let shared = ModernAssetWarmupRegistry()

    private let lock = NSLock()
    private var inFlightLocaleIDs: Set<String> = []

    func tryBegin(localeIdentifier: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return inFlightLocaleIDs.insert(localeIdentifier).inserted
    }

    func finish(localeIdentifier: String) {
        lock.lock()
        inFlightLocaleIDs.remove(localeIdentifier)
        lock.unlock()
    }
}

@available(iOS 26.0, *)
private final class ModernInputSink: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var isClosed = false

    init(continuation: AsyncStream<AnalyzerInput>.Continuation) {
        self.continuation = continuation
    }

    func yield(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let closed = isClosed
        lock.unlock()
        guard !closed else { return }
        continuation.yield(AnalyzerInput(buffer: buffer))
    }

    func finish() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        lock.unlock()
        continuation.finish()
    }
}

@available(iOS 26.0, *)
struct AgentModernSpeechPrepared {
    let locale: Locale
    let transcriber: SpeechTranscriber
    let audioFormat: AVAudioFormat
}

@available(iOS 26.0, *)
final class AgentModernSpeechSession: @unchecked Sendable {
    private let transcriber: SpeechTranscriber
    private let audioFormat: AVAudioFormat
    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var inputSink: ModernInputSink?
    private var resultsTask: Task<Void, Never>?

    init(transcriber: SpeechTranscriber, audioFormat: AVAudioFormat) {
        self.transcriber = transcriber
        self.audioFormat = audioFormat
    }

    /// 仅当模型已本地就绪时立即返回可用会话配置；若仅受支持或正在下载则后台预热并返回 nil 无缝回退旧引擎。
    static func prepareIfReady(preferredLocales: [Locale]) async -> AgentModernSpeechPrepared? {
        guard SpeechTranscriber.isAvailable else { return nil }

        var resolvedLocale: Locale?
        for candidate in preferredLocales {
            if let matched = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) {
                resolvedLocale = matched
                break
            }
        }
        guard let locale = resolvedLocale else { return nil }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: []
        )

        let status = await AssetInventory.status(forModules: [transcriber])
        switch status {
        case .installed:
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                return nil
            }
            return AgentModernSpeechPrepared(
                locale: locale,
                transcriber: transcriber,
                audioFormat: format
            )
        case .supported, .downloading:
            scheduleWarmup(locale: locale, transcriber: transcriber)
            return nil
        case .unsupported:
            return nil
        @unknown default:
            return nil
        }
    }

    private static func scheduleWarmup(locale: Locale, transcriber: SpeechTranscriber) {
        let key = locale.identifier
        guard ModernAssetWarmupRegistry.shared.tryBegin(localeIdentifier: key) else { return }

        Task.detached(priority: .utility) {
            defer { ModernAssetWarmupRegistry.shared.finish(localeIdentifier: key) }
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
            } catch {
                // 静默忽略预热失败，本次与后续会话仍可自动回退至 SFSpeechRecognizer。
            }
        }
    }

    func start(
        onResult: @escaping @Sendable (String, Bool) -> Void,
        onError: @escaping @Sendable (String) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) async throws -> @Sendable (AVAudioPCMBuffer) -> Void {
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let sink = ModernInputSink(continuation: continuation)
        let activeAnalyzer = SpeechAnalyzer(modules: [transcriber])
        let activeTranscriber = transcriber

        let consumerTask = Task {
            do {
                for try await result in activeTranscriber.results {
                    if Task.isCancelled { break }
                    let text = String(result.text.characters)
                    onResult(text, result.isFinal)
                }
                if !Task.isCancelled {
                    onEnded()
                }
            } catch is CancellationError {
                // 主动取消无需报错。
            } catch {
                if !Task.isCancelled {
                    onError(error.localizedDescription)
                }
            }
        }

        lock.lock()
        analyzer = activeAnalyzer
        inputSink = sink
        resultsTask = consumerTask
        lock.unlock()

        do {
            try await activeAnalyzer.prepareToAnalyze(in: audioFormat)
            try await activeAnalyzer.start(inputSequence: stream)
        } catch {
            sink.finish()
            consumerTask.cancel()
            lock.lock()
            analyzer = nil
            inputSink = nil
            resultsTask = nil
            lock.unlock()
            throw error
        }

        return { [sink] buffer in
            sink.yield(buffer)
        }
    }

    func finishGracefully() async {
        lock.lock()
        let sink = inputSink
        let activeAnalyzer = analyzer
        let consumerTask = resultsTask
        lock.unlock()

        sink?.finish()
        if let activeAnalyzer {
            try? await activeAnalyzer.finalizeAndFinishThroughEndOfInput()
        }
        await consumerTask?.value
        clearReferences()
    }

    func cancelImmediately() async {
        lock.lock()
        let sink = inputSink
        let activeAnalyzer = analyzer
        let consumerTask = resultsTask
        analyzer = nil
        inputSink = nil
        resultsTask = nil
        lock.unlock()

        sink?.finish()
        consumerTask?.cancel()
        if let activeAnalyzer {
            await activeAnalyzer.cancelAndFinishNow()
        }
    }

    private func clearReferences() {
        lock.lock()
        analyzer = nil
        inputSink = nil
        resultsTask = nil
        lock.unlock()
    }
}
