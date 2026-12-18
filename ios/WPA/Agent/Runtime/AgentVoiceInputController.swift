import AVFoundation
import Foundation
import Speech
import SwiftUI
import UIKit

enum AgentVoiceTranscriptComposer {
    /// 将本次听写结果安全拼接到原有输入框文本之后，保留原有草稿内容。
    static func merge(prefix: String, transcript: String) -> String {
        let spoken = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return spoken }

        if let last = prefix.last,
           let first = spoken.first,
           !last.isWhitespace,
           !last.isNewline,
           last.isASCII,
           first.isASCII,
           (last.isLetter || last.isNumber),
           (first.isLetter || first.isNumber) {
            return prefix + " " + spoken
        }
        return prefix + spoken
    }
}

struct AgentVoicePermissionIssue: Equatable {
    let message: String
    let canOpenSettings: Bool
}

enum AgentVoiceInputPhase: Equatable {
    case idle
    case requestingPermission
    case listening
    case finalizing
}

private final class NotificationObserverBag: @unchecked Sendable {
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

private final class AgentVoiceAudioCapture: @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case invalidInputFormat

        var errorDescription: String? {
            switch self {
            case .invalidInputFormat:
                return "当前音频输入格式不可用，请检查麦克风或连接设备"
            }
        }
    }

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var hasInstalledTap = false
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var lastLevelEmitTime: CFAbsoluteTime = 0

    func start(
        request: SFSpeechAudioBufferRecognitionRequest,
        onAudioLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        stop()

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.invalidInputFormat
        }

        lock.lock()
        engine = audioEngine
        activeRequest = request
        lastLevelEmitTime = 0
        hasInstalledTap = false
        lock.unlock()

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            var targetRequest: SFSpeechAudioBufferRecognitionRequest?
            var shouldEmitLevel = false

            self.lock.lock()
            targetRequest = self.activeRequest
            if now - self.lastLevelEmitTime >= 0.06 {
                self.lastLevelEmitTime = now
                shouldEmitLevel = true
            }
            self.lock.unlock()

            targetRequest?.append(buffer)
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
        activeRequest = nil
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

@MainActor
final class AgentVoiceInputController: ObservableObject {
    static let waveformBarCount = 14
    private static let idleWaveformLevel: CGFloat = 0.14

    @Published private(set) var phase: AgentVoiceInputPhase = .idle
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var waveformLevels: [CGFloat] = Array(
        repeating: AgentVoiceInputController.idleWaveformLevel,
        count: AgentVoiceInputController.waveformBarCount
    )
    @Published private(set) var isOnDeviceRecognition: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var permissionIssue: AgentVoicePermissionIssue?
    @Published private(set) var errorMessage: String?

    var isActive: Bool { phase != .idle }

    var formattedElapsedTime: String {
        String(format: "%02d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
    }

    var statusLabel: String {
        switch phase {
        case .idle:
            return ""
        case .requestingPermission:
            return "请求权限..."
        case .listening:
            if liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "请说话..."
            }
            return isOnDeviceRecognition ? "端侧听写" : "实时听写"
        case .finalizing:
            return "整理中..."
        }
    }

    private let audioCapture = AgentVoiceAudioCapture()
    private let observerBag = NotificationObserverBag()

    private var sessionToken = UUID()
    private var baselinePrefixText: String = ""
    private var onTextChange: ((String) -> Void)?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var timerTask: Task<Void, Never>?
    private var finalizeFallbackTask: Task<Void, Never>?
    private var isAudioSessionActive = false

    init() {
        registerAudioSessionObservers()
    }

    deinit {
        audioCapture.stop()
    }

    func start(initialText: String, onTextChange: @escaping (String) -> Void) {
        guard phase == .idle else { return }

        let token = UUID()
        sessionToken = token
        baselinePrefixText = initialText
        self.onTextChange = onTextChange
        liveTranscript = ""
        elapsedSeconds = 0
        isOnDeviceRecognition = false
        permissionIssue = nil
        errorMessage = nil
        resetWaveform()
        phase = .requestingPermission

        Task { [weak self] in
            await self?.beginSession(token: token)
        }
    }

    func finish() {
        guard phase != .idle else { return }
        if phase == .requestingPermission {
            cancel()
            return
        }
        guard phase == .listening else { return }

        let token = sessionToken
        phase = .finalizing
        stopTimer()
        audioCapture.stop()
        recognitionRequest?.endAudio()
        deactivateAudioSessionIfNeeded()

        finalizeFallbackTask?.cancel()
        finalizeFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.sessionToken == token, self.phase == .finalizing else { return }
            self.finalizeAndReturnToIdle()
        }
    }

    func cancel() {
        guard phase != .idle else { return }
        let restoreText = baselinePrefixText
        let textHandler = onTextChange

        sessionToken = UUID()
        cleanupActiveRecognition(cancelTask: true)
        deactivateAudioSessionIfNeeded()
        resetSessionState()

        textHandler?(restoreText)
    }

    @discardableResult
    func stopImmediatelyAndCommit() -> String {
        guard phase != .idle else { return baselinePrefixText }
        let committed = AgentVoiceTranscriptComposer.merge(
            prefix: baselinePrefixText,
            transcript: liveTranscript
        )
        let textHandler = onTextChange

        sessionToken = UUID()
        cleanupActiveRecognition(cancelTask: true)
        deactivateAudioSessionIfNeeded()
        resetSessionState()

        textHandler?(committed)
        return committed
    }

    func stopIfNeeded(keepTranscript: Bool = true) {
        guard phase != .idle else { return }
        if keepTranscript {
            _ = stopImmediatelyAndCommit()
        } else {
            cancel()
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func dismissPermissionIssue() {
        permissionIssue = nil
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - 内部生命周期

    private func beginSession(token: UUID) async {
        let permitted = await ensurePermissions(token: token)
        guard permitted, sessionToken == token, phase == .requestingPermission else { return }

        guard let recognizer = resolveRecognizer() else {
            failSession(message: "当前系统语言暂不支持语音识别", token: token)
            return
        }
        guard recognizer.isAvailable else {
            failSession(message: "语音识别服务暂不可用，请稍后重试", token: token)
            return
        }

        do {
            try activateAudioSession()
        } catch {
            failSession(message: "无法激活麦克风音频会话：\(error.localizedDescription)", token: token)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isOnDeviceRecognition = true
        } else {
            isOnDeviceRecognition = false
        }

        recognitionRequest = request
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let nsError = error as NSError?
            let domain = nsError?.domain
            let code = nsError?.code
            let description = nsError?.localizedDescription

            Task { @MainActor [weak self] in
                self?.handleRecognitionCallback(
                    token: token,
                    transcript: transcript,
                    isFinal: isFinal,
                    errorDomain: domain,
                    errorCode: code,
                    errorDescription: description
                )
            }
        }

        do {
            try audioCapture.start(request: request) { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.pushWaveformLevel(level, token: token)
                }
            }
        } catch {
            failSession(message: error.localizedDescription, token: token)
            return
        }

        phase = .listening
        startTimer(token: token)
    }

    private func ensurePermissions(token: UUID) async -> Bool {
        let micGranted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micGranted = true
        case .denied:
            permissionIssue = AgentVoicePermissionIssue(
                message: "麦克风权限已关闭，请在系统设置中开启后使用语音输入",
                canOpenSettings: true
            )
            resetToIdle(token: token)
            return false
        case .undetermined:
            micGranted = await AVAudioApplication.requestRecordPermission()
        @unknown default:
            micGranted = false
        }

        guard sessionToken == token else { return false }
        guard micGranted else {
            permissionIssue = AgentVoicePermissionIssue(
                message: "需要麦克风权限才能录入语音，请在系统设置中允许访问",
                canOpenSettings: true
            )
            resetToIdle(token: token)
            return false
        }

        let speechStatus: SFSpeechRecognizerAuthorizationStatus
        let currentSpeechStatus = SFSpeechRecognizer.authorizationStatus()
        if currentSpeechStatus == .notDetermined {
            speechStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
        } else {
            speechStatus = currentSpeechStatus
        }

        guard sessionToken == token else { return false }
        switch speechStatus {
        case .authorized:
            return true
        case .denied:
            permissionIssue = AgentVoicePermissionIssue(
                message: "语音识别权限已关闭，请在系统设置中开启「语音识别」",
                canOpenSettings: true
            )
            resetToIdle(token: token)
            return false
        case .restricted:
            permissionIssue = AgentVoicePermissionIssue(
                message: "当前设备受限制，无法使用语音识别功能",
                canOpenSettings: false
            )
            resetToIdle(token: token)
            return false
        case .notDetermined:
            resetToIdle(token: token)
            return false
        @unknown default:
            permissionIssue = AgentVoicePermissionIssue(
                message: "语音识别权限状态异常，请前往系统设置检查",
                canOpenSettings: true
            )
            resetToIdle(token: token)
            return false
        }
    }

    private func resolveRecognizer() -> SFSpeechRecognizer? {
        if let preferred = Locale.preferredLanguages.first,
           let recognizer = SFSpeechRecognizer(locale: Locale(identifier: preferred)) {
            return recognizer
        }
        if let zhRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) {
            return zhRecognizer
        }
        return SFSpeechRecognizer()
    }

    private func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetooth])
        } catch {
            try session.setCategory(.record, mode: .measurement)
        }
        try session.setActive(true)
        isAudioSessionActive = true
    }

    private func deactivateAudioSessionIfNeeded() {
        guard isAudioSessionActive else { return }
        isAudioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleRecognitionCallback(
        token: UUID,
        transcript: String?,
        isFinal: Bool,
        errorDomain: String?,
        errorCode: Int?,
        errorDescription: String?
    ) {
        guard token == sessionToken else { return }

        if let transcript {
            liveTranscript = transcript
            let merged = AgentVoiceTranscriptComposer.merge(
                prefix: baselinePrefixText,
                transcript: transcript
            )
            onTextChange?(merged)
        }

        if isFinal {
            finalizeAndReturnToIdle()
            return
        }

        if let errorCode {
            if phase == .finalizing || isBenignCompletionError(domain: errorDomain, code: errorCode) {
                if phase == .listening,
                   errorDomain == "kAFAssistantErrorDomain",
                   errorCode == 1110,
                   liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errorMessage = "未检测到语音输入"
                }
                finalizeAndReturnToIdle()
            } else {
                errorMessage = errorDescription ?? "语音识别中断，请重试"
                finalizeAndReturnToIdle()
            }
        }
    }

    private func isBenignCompletionError(domain: String?, code: Int) -> Bool {
        if domain == "kLSRErrorDomain" && code == 301 {
            return true
        }
        if domain == "kAFAssistantErrorDomain" && (code == 203 || code == 209 || code == 216 || code == 1101 || code == 1110 || code == 1700) {
            return true
        }
        if domain == NSURLErrorDomain && code == NSURLErrorCancelled {
            return true
        }
        return false
    }

    private func finalizeAndReturnToIdle() {
        let finalText = AgentVoiceTranscriptComposer.merge(
            prefix: baselinePrefixText,
            transcript: liveTranscript
        )
        let textHandler = onTextChange

        sessionToken = UUID()
        cleanupActiveRecognition(cancelTask: true)
        deactivateAudioSessionIfNeeded()
        resetSessionState()

        textHandler?(finalText)
    }

    private func failSession(message: String, token: UUID) {
        guard sessionToken == token else { return }
        errorMessage = message
        cleanupActiveRecognition(cancelTask: true)
        deactivateAudioSessionIfNeeded()
        resetSessionState()
    }

    private func resetToIdle(token: UUID) {
        guard sessionToken == token else { return }
        cleanupActiveRecognition(cancelTask: true)
        deactivateAudioSessionIfNeeded()
        resetSessionState()
    }

    private func cleanupActiveRecognition(cancelTask: Bool) {
        stopTimer()
        finalizeFallbackTask?.cancel()
        finalizeFallbackTask = nil
        audioCapture.stop()
        recognitionRequest?.endAudio()
        if cancelTask {
            recognitionTask?.cancel()
        }
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func resetSessionState() {
        phase = .idle
        elapsedSeconds = 0
        isOnDeviceRecognition = false
        liveTranscript = ""
        baselinePrefixText = ""
        onTextChange = nil
        resetWaveform()
    }

    private func startTimer(token: UUID) {
        stopTimer()
        timerTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                guard self.sessionToken == token, self.phase == .listening else { break }
                self.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func pushWaveformLevel(_ level: Float, token: UUID) {
        guard sessionToken == token, phase == .listening else { return }
        let clamped = max(Self.idleWaveformLevel, min(1.0, CGFloat(level)))
        if waveformLevels.count >= Self.waveformBarCount {
            waveformLevels.removeFirst()
        }
        waveformLevels.append(clamped)
    }

    private func resetWaveform() {
        waveformLevels = Array(repeating: Self.idleWaveformLevel, count: Self.waveformBarCount)
    }

    private func registerAudioSessionObservers() {
        let center = NotificationCenter.default
        let interruptionToken = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let rawType,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                if type == .began, self.isActive {
                    self.stopIfNeeded(keepTranscript: true)
                    self.errorMessage = "语音输入已被系统音频中断"
                }
            }
        }
        observerBag.add(interruptionToken)

        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let rawReason,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
                if reason == .oldDeviceUnavailable, self.isActive {
                    self.stopIfNeeded(keepTranscript: true)
                }
            }
        }
        observerBag.add(routeToken)
    }
}
