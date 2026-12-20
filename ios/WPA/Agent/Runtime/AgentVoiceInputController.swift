import AVFoundation
import Foundation
import Speech
import SwiftUI
import UIKit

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

private final class CallbackSequenceCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        current += 1
        return current
    }
}

@MainActor
final class AgentVoiceInputController: ObservableObject {
    static let waveformBarCount = 14
    private static let idleWaveformLevel: CGFloat = 0.14
    private static let finalizeFallbackNanoseconds: UInt64 = 1_200_000_000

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
    private var accumulator = AgentVoiceTranscriptAccumulator()
    private var lastAppliedLegacySeq: UInt64 = 0
    private var onTextChange: ((String) -> Void)?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var modernSessionBox: AnyObject?
    private var isUsingModernEngine = false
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
        accumulator.reset()
        lastAppliedLegacySeq = 0
        self.onTextChange = onTextChange
        liveTranscript = ""
        elapsedSeconds = 0
        isOnDeviceRecognition = false
        isUsingModernEngine = false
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

        if isUsingModernEngine {
            if #available(iOS 26.0, *), let session = modernSessionBox as? AgentModernSpeechSession {
                Task {
                    await session.finishGracefully()
                }
            }
        } else {
            recognitionRequest?.endAudio()
        }

        finalizeFallbackTask?.cancel()
        finalizeFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.finalizeFallbackNanoseconds)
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
        let committed = accumulator.fullText(prefix: baselinePrefixText)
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

    // MARK: - 双引擎启动编排

    private func beginSession(token: UUID) async {
        let micPermitted = await ensureMicrophonePermission(token: token)
        guard micPermitted, sessionToken == token, phase == .requestingPermission else { return }

        if #available(iOS 26.0, *) {
            let startedModern = await tryStartModernSession(token: token)
            if startedModern {
                return
            }
            guard sessionToken == token, phase == .requestingPermission else { return }
        }

        await startLegacySession(token: token)
    }

    @available(iOS 26.0, *)
    private func tryStartModernSession(token: UUID) async -> Bool {
        guard let prepared = await AgentModernSpeechSession.prepareIfReady(
            preferredLocales: preferredLocales()
        ) else {
            return false
        }
        guard sessionToken == token, phase == .requestingPermission else { return false }

        do {
            try activateAudioSession()
        } catch {
            return false
        }

        let session = AgentModernSpeechSession(
            transcriber: prepared.transcriber,
            audioFormat: prepared.audioFormat
        )
        let yieldBuffer: @Sendable (AVAudioPCMBuffer) -> Void
        do {
            yieldBuffer = try await session.start(
                onResult: { [weak self] text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleModernResult(token: token, text: text, isFinal: isFinal)
                    }
                },
                onError: { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.handleModernError(token: token, message: message)
                    }
                },
                onEnded: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleModernEnded(token: token)
                    }
                }
            )
        } catch {
            await session.cancelImmediately()
            deactivateAudioSessionIfNeeded()
            accumulator.reset()
            return false
        }

        guard sessionToken == token, phase == .requestingPermission else {
            await session.cancelImmediately()
            deactivateAudioSessionIfNeeded()
            return false
        }

        modernSessionBox = session
        do {
            try audioCapture.start(
                targetFormat: prepared.audioFormat,
                onPCMBuffer: yieldBuffer,
                onAudioLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        self?.pushWaveformLevel(level, token: token)
                    }
                }
            )
        } catch {
            modernSessionBox = nil
            await session.cancelImmediately()
            deactivateAudioSessionIfNeeded()
            accumulator.reset()
            return false
        }

        isUsingModernEngine = true
        isOnDeviceRecognition = true
        phase = .listening
        startTimer(token: token)
        return true
    }

    private func startLegacySession(token: UUID) async {
        let speechPermitted = await ensureSpeechRecognitionPermission(token: token)
        guard speechPermitted, sessionToken == token, phase == .requestingPermission else { return }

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
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isOnDeviceRecognition = true
        } else {
            isOnDeviceRecognition = false
        }

        let seqCounter = CallbackSequenceCounter()
        recognitionRequest = request
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let seq = seqCounter.next()
            let hasResult = result != nil
            let segments = result?.bestTranscription.segments
            let snapshot = AgentVoiceRecognitionSnapshot(
                transcript: result?.bestTranscription.formattedString ?? "",
                isFinal: result?.isFinal ?? false,
                firstSegmentTimestamp: segments?.first?.timestamp,
                lastSegmentTimestamp: segments?.last?.timestamp,
                firstSegmentConfidence: segments?.first?.confidence,
                speechStartTimestamp: result?.speechRecognitionMetadata?.speechStartTimestamp
            )
            let nsError = error as NSError?
            let domain = nsError?.domain
            let code = nsError?.code
            let description = nsError?.localizedDescription

            Task { @MainActor [weak self] in
                self?.handleLegacyCallback(
                    token: token,
                    sequence: seq,
                    hasResult: hasResult,
                    snapshot: snapshot,
                    errorDomain: domain,
                    errorCode: code,
                    errorDescription: description
                )
            }
        }

        do {
            try audioCapture.start(
                targetFormat: nil,
                onPCMBuffer: { buffer in
                    request.append(buffer)
                },
                onAudioLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        self?.pushWaveformLevel(level, token: token)
                    }
                }
            )
        } catch {
            failSession(message: error.localizedDescription, token: token)
            return
        }

        isUsingModernEngine = false
        phase = .listening
        startTimer(token: token)
    }

    // MARK: - 权限与 Locale

    private func ensureMicrophonePermission(token: UUID) async -> Bool {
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
        return true
    }

    private func ensureSpeechRecognitionPermission(token: UUID) async -> Bool {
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

    private func preferredLocales() -> [Locale] {
        var locales: [Locale] = []
        if let preferred = Locale.preferredLanguages.first {
            locales.append(Locale(identifier: preferred))
        }
        locales.append(Locale(identifier: "zh-Hans-CN"))
        locales.append(Locale(identifier: "zh-CN"))
        locales.append(Locale.current)
        return locales
    }

    private func resolveRecognizer() -> SFSpeechRecognizer? {
        for locale in preferredLocales() {
            if let recognizer = SFSpeechRecognizer(locale: locale) {
                return recognizer
            }
        }
        return SFSpeechRecognizer()
    }

    // MARK: - 音频会话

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

    // MARK: - 识别回调

    private func handleModernResult(token: UUID, text: String, isFinal: Bool) {
        guard token == sessionToken, phase != .idle else { return }
        let combined = accumulator.ingestModern(text: text, isFinal: isFinal)
        liveTranscript = combined
        onTextChange?(accumulator.fullText(prefix: baselinePrefixText))
    }

    private func handleModernError(token: UUID, message: String) {
        guard token == sessionToken, phase != .idle else { return }
        if phase != .finalizing {
            errorMessage = message
        }
        finalizeAndReturnToIdle()
    }

    private func handleModernEnded(token: UUID) {
        guard token == sessionToken, phase != .idle else { return }
        finalizeAndReturnToIdle()
    }

    private func handleLegacyCallback(
        token: UUID,
        sequence: UInt64,
        hasResult: Bool,
        snapshot: AgentVoiceRecognitionSnapshot,
        errorDomain: String?,
        errorCode: Int?,
        errorDescription: String?
    ) {
        guard token == sessionToken, phase != .idle else { return }
        guard sequence > lastAppliedLegacySeq else { return }
        lastAppliedLegacySeq = sequence

        if hasResult {
            let combined = accumulator.ingestLegacy(snapshot)
            liveTranscript = combined
            onTextChange?(accumulator.fullText(prefix: baselinePrefixText))
        }

        if hasResult && snapshot.isFinal {
            finalizeAndReturnToIdle()
            return
        }

        if let errorCode {
            if phase == .finalizing || isBenignCompletionError(domain: errorDomain, code: errorCode) {
                if phase == .listening,
                   errorDomain == "kAFAssistantErrorDomain",
                   errorCode == 1110,
                   accumulator.combinedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

    // MARK: - 清理与状态归位

    private func finalizeAndReturnToIdle() {
        let finalText = accumulator.fullText(prefix: baselinePrefixText)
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

        if let box = modernSessionBox {
            modernSessionBox = nil
            if #available(iOS 26.0, *), let session = box as? AgentModernSpeechSession {
                Task {
                    await session.cancelImmediately()
                }
            }
        }
    }

    private func resetSessionState() {
        phase = .idle
        elapsedSeconds = 0
        isOnDeviceRecognition = false
        isUsingModernEngine = false
        liveTranscript = ""
        baselinePrefixText = ""
        accumulator.reset()
        lastAppliedLegacySeq = 0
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
