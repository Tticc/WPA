import AVFoundation
import Foundation
import MediaPlayer

@MainActor
final class SpeechManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = SpeechManager()

    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var currentParagraphIndex: Int = -1
    @Published private(set) var activeBookTitle: String = ""
    @Published private(set) var activeChapterTitle: String = ""
    @Published var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var remainingSeconds: Int = 0

    var onRequestNextChapter: (() async -> ChapterContent?)?
    var onRequestPrevChapter: (() async -> ChapterContent?)?

    private let synthesizer = AVSpeechSynthesizer()
    private var paragraphs: [String] = []
    private var activeBookKey: String = ""
    private var speechRate: Float = 0.52
    private var voiceIdentifier: String = ""
    private var stopToken: UUID = UUID()
    private var sleepTimerTask: Task<Void, Never>?
    private var remoteCommandsConfigured = false

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    func availableChineseVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .sorted { a, b in
                if a.quality != b.quality {
                    return a.quality.rawValue > b.quality.rawValue
                }
                return a.name < b.name
            }
    }

    private func preferredVoice() -> AVSpeechSynthesisVoice? {
        if !voiceIdentifier.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            return v
        }
        let zhVoices = availableChineseVoices()
        if let mainland = zhVoices.first(where: { $0.language == "zh-CN" }) {
            return mainland
        }
        return zhVoices.first ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetooth, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            // 某些模拟器环境忽略音频错误
        }
        configureRemoteCommandsIfNeeded()
    }

    private func configureRemoteCommandsIfNeeded() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPaused {
                    self.resume()
                } else if self.isSpeaking {
                    self.pause()
                }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, let next = await self.onRequestNextChapter?() else { return }
                self.startReading(chapter: next, fromParagraph: 0, rate: self.speechRate, voiceId: self.voiceIdentifier)
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, let prev = await self.onRequestPrevChapter?() else { return }
                self.startReading(chapter: prev, fromParagraph: 0, rate: self.speechRate, voiceId: self.voiceIdentifier)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo(playing: Bool) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: activeChapterTitle.isEmpty ? "正在听书" : activeChapterTitle,
            MPMediaItemPropertyArtist: activeBookTitle.isEmpty ? "WPA" : activeBookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, currentParagraphIndex),
            MPMediaItemPropertyPlaybackDuration: max(1, paragraphs.count)
        ]
        if #available(iOS 10.0, *) {
            info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func startReading(chapter: ChapterContent, fromParagraph startIdx: Int = 0, rate: Float, voiceId: String) {
        self.speechRate = rate
        self.voiceIdentifier = voiceId
        self.activeBookKey = chapter.bookKey
        self.activeBookTitle = chapter.bookTitle
        self.activeChapterTitle = chapter.chapterTitle
        var lines = [chapter.chapterTitle] + chapter.paragraphs
        lines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }

        configureAudioSession()
        stopToken = UUID()
        synthesizer.stopSpeaking(at: .immediate)

        self.paragraphs = lines
        let safeIdx = max(0, min(startIdx, lines.count - 1))
        self.isSpeaking = true
        self.isPaused = false
        ReadingTimeTracker.shared.beginListening(bookKey: chapter.bookKey)
        speakParagraph(at: safeIdx, expectedToken: stopToken)
    }

    func updateRateAndVoice(rate: Float, voiceId: String) {
        self.speechRate = rate
        self.voiceIdentifier = voiceId
        if isSpeaking && !isPaused, currentParagraphIndex >= 0, currentParagraphIndex < paragraphs.count {
            let idx = currentParagraphIndex
            stopToken = UUID()
            synthesizer.stopSpeaking(at: .immediate)
            speakParagraph(at: idx, expectedToken: stopToken)
        }
    }

    func pause() {
        guard isSpeaking, !isPaused else { return }
        synthesizer.pauseSpeaking(at: .word)
        isPaused = true
        ReadingTimeTracker.shared.endListening()
        updateNowPlayingInfo(playing: false)
    }

    func resume() {
        guard isSpeaking, isPaused else { return }
        configureAudioSession()
        synthesizer.continueSpeaking()
        isPaused = false
        if !activeBookKey.isEmpty {
            ReadingTimeTracker.shared.beginListening(bookKey: activeBookKey)
        }
        updateNowPlayingInfo(playing: true)
    }

    func stop() {
        stopToken = UUID()
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
        isPaused = false
        activeBookKey = ""
        currentParagraphIndex = -1
        paragraphs = []
        cancelSleepTimer()
        ReadingTimeTracker.shared.endListening()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = option
        if option == .off || option == .finishChapter {
            remainingSeconds = 0
            return
        }
        remainingSeconds = option.rawValue * 60
        sleepTimerTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if self.remainingSeconds > 0 {
                    self.remainingSeconds -= 1
                }
                if self.remainingSeconds <= 0 {
                    self.stop()
                    break
                }
            }
        }
    }

    private func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = .off
        remainingSeconds = 0
    }

    private func speakParagraph(at index: Int, expectedToken: UUID) {
        guard expectedToken == stopToken, index >= 0, index < paragraphs.count else { return }
        currentParagraphIndex = index
        let text = paragraphs[index]
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = preferredVoice()
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, speechRate))
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.12
        synthesizer.speak(utterance)
        updateNowPlayingInfo(playing: true)
    }

    private func handleUtteranceFinished(token: UUID) {
        guard token == stopToken, isSpeaking else { return }
        ReadingTimeTracker.shared.noteListeningProgress()
        let nextIdx = currentParagraphIndex + 1
        if nextIdx < paragraphs.count {
            speakParagraph(at: nextIdx, expectedToken: token)
            return
        }

        // 本章全部朗读完毕
        if sleepTimerOption == .finishChapter {
            stop()
            return
        }

        Task {
            if let nextChapter = await onRequestNextChapter?() {
                guard self.isSpeaking else { return }
                self.startReading(
                    chapter: nextChapter,
                    fromParagraph: 0,
                    rate: self.speechRate,
                    voiceId: self.voiceIdentifier
                )
            } else {
                self.stop()
            }
        }
    }

    // 供单词卡片单独朗读英文单词/例句（不影响后台状态）
    func speakEnglish(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isSpeaking {
            stop()
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: trimmed)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.46
        synthesizer.speak(u)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.handleUtteranceFinished(token: self.stopToken)
        }
    }
}
