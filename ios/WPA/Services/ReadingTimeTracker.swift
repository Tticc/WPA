import Foundation
import UIKit

@MainActor
final class ReadingTimeTracker: ObservableObject {
    static let shared = ReadingTimeTracker()

    @Published private(set) var pendingSessions: [PendingReadingSession] = []

    private static let uploadBatchSize = 100
    private static let activityThrottleSeconds: Double = 1.0
    private static let foregroundTickInterval: TimeInterval = 5.0

    private let fm = FileManager.default
    private let queueURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var engine = ReadingSessionEngine()
    private var currentBaseURL: String = ""
    private var activeReaderContext: (bookKey: String, source: ReadingSource)?
    private var activeListeningBookKey: String = ""
    private var lastActivityAcceptedAt: Double = -1
    private var foregroundTickTimer: Timer?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var isFlushing: Bool = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let rootDir = appSupport.appendingPathComponent("WPA", isDirectory: true)
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        self.queueURL = rootDir.appendingPathComponent("reading_stats_queue.json")
        self.pendingSessions = Self.loadQueueFromDisk(url: queueURL, decoder: decoder)
        registerLifecycleObservers()
    }

    // MARK: - 配置与时钟

    func configure(baseURL: String) {
        currentBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func nowWallSeconds() -> Int {
        Int(Date().timeIntervalSince1970)
    }

    private func clockSeconds(for source: ReadingSource) -> Double {
        // 亮屏阅读使用单调时钟（防改系统时间）；锁屏后台听书使用挂墙时钟（防休眠暂停）。
        source.usesIdleTimeout ? ProcessInfo.processInfo.systemUptime : Date().timeIntervalSince1970
    }

    private func currentClockSeconds() -> Double {
        guard let seg = engine.activeSegment else {
            return ProcessInfo.processInfo.systemUptime
        }
        return clockSeconds(for: seg.source)
    }

    // MARK: - 亮屏阅读入口

    func beginReading(bookKey: String, source: ReadingSource) {
        guard !bookKey.isEmpty, source.usesIdleTimeout else { return }
        activeReaderContext = (bookKey: bookKey, source: source)
        let nowWall = nowWallSeconds()
        let nowClock = clockSeconds(for: source)
        let emitted = engine.startReading(bookKey: bookKey, source: source, nowClock: nowClock, nowWall: nowWall)
        lastActivityAcceptedAt = nowClock
        updateForegroundTimer()
        handleEmitted(emitted, flushImmediately: true)
    }

    func endReading(bookKey: String, source: ReadingSource) {
        guard !bookKey.isEmpty else { return }
        if activeReaderContext?.bookKey == bookKey && activeReaderContext?.source == source {
            activeReaderContext = nil
        }
        let nowWall = nowWallSeconds()
        let emitted = engine.endReading(
            bookKey: bookKey,
            source: source,
            nowClock: currentClockSeconds(),
            nowWall: nowWall
        )
        updateForegroundTimer()
        handleEmitted(emitted, flushImmediately: true)
    }

    func noteActivity() {
        guard let seg = engine.activeSegment, seg.source.usesIdleTimeout else { return }
        let nowClock = clockSeconds(for: seg.source)
        if lastActivityAcceptedAt >= 0 && (nowClock - lastActivityAcceptedAt) < Self.activityThrottleSeconds {
            return
        }
        lastActivityAcceptedAt = nowClock
        let emitted = engine.noteActivity(nowClock: nowClock, nowWall: nowWallSeconds())
        updateForegroundTimer()
        handleEmitted(emitted, flushImmediately: true)
    }

    // MARK: - 后台听书入口

    func beginListening(bookKey: String) {
        guard !bookKey.isEmpty else { return }
        activeListeningBookKey = bookKey
        let nowWall = nowWallSeconds()
        var emitted: [PendingReadingSession] = []

        // 切源时先用旧源时钟结算旧段，杜绝单调时钟与挂墙时钟混用。
        if let existing = engine.activeSegment, existing.source != .iosListen {
            let oldClock = clockSeconds(for: existing.source)
            emitted.append(contentsOf: engine.terminateActive(nowClock: oldClock, nowWall: nowWall))
        }

        let listenClock = clockSeconds(for: .iosListen)
        emitted.append(contentsOf: engine.startListening(bookKey: bookKey, nowClock: listenClock, nowWall: nowWall))
        updateForegroundTimer()
        handleEmitted(emitted, flushImmediately: true)
    }

    func noteListeningProgress() {
        guard let seg = engine.activeSegment, seg.source == .iosListen else { return }
        let emitted = engine.tick(nowClock: clockSeconds(for: .iosListen), nowWall: nowWallSeconds())
        handleEmitted(emitted, flushImmediately: true)
    }

    func endListening() {
        activeListeningBookKey = ""
        let nowWall = nowWallSeconds()
        var emitted: [PendingReadingSession] = []
        if let seg = engine.activeSegment, seg.source == .iosListen {
            emitted.append(contentsOf: engine.endListening(nowClock: clockSeconds(for: .iosListen), nowWall: nowWall))
        }
        // 若用户仍停留在阅读页前台，自动恢复亮屏预热段。
        if let ctx = activeReaderContext, UIApplication.shared.applicationState == .active {
            let readClock = clockSeconds(for: ctx.source)
            emitted.append(contentsOf: engine.startReading(bookKey: ctx.bookKey, source: ctx.source, nowClock: readClock, nowWall: nowWall))
            lastActivityAcceptedAt = readClock
        }
        updateForegroundTimer()
        handleEmitted(emitted, flushImmediately: true)
    }

    // MARK: - 删书清理与本地队列

    func clearBookPending(bookKey: String) {
        let before = pendingSessions.count
        pendingSessions.removeAll { $0.bookKey == bookKey }
        if pendingSessions.count != before {
            saveQueueToDisk()
        }
    }

    func snapshot(for book: Book, localProgressRatio: Double? = nil) -> ReadingBookSnapshot {
        let ratio = max(book.readingProgressRatio, localProgressRatio ?? 0.0)
        return ReadingBookSnapshot(
            bookKey: book.bookKey,
            bookTitle: book.bookTitle,
            author: book.author,
            isReadFinished: book.isReadFinished,
            readingProgressRatio: ratio,
            readSeconds: book.readSeconds,
            startedAt: book.startedAt,
            finishedAt: book.finishedAt,
            updatedAt: book.updatedAt
        )
    }

    // MARK: - 同步上报

    @discardableResult
    func flushPendingSessions(baseURL: String? = nil) async -> Bool {
        let resolvedURL = (baseURL ?? currentBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedURL.isEmpty, !pendingSessions.isEmpty, !isFlushing else {
            return false
        }
        isFlushing = true
        defer { isFlushing = false }

        var uploadedAny = false
        while !pendingSessions.isEmpty {
            let batch = Array(pendingSessions.prefix(Self.uploadBatchSize))
            let sentIds = Set(batch.map(\.sessionId))
            do {
                let resp = try await APIClient.shared.uploadReadingSessions(baseURL: resolvedURL, sessions: batch)
                guard resp.ok else { break }
                pendingSessions.removeAll { sentIds.contains($0.sessionId) }
                saveQueueToDisk()
                uploadedAny = true
            } catch {
                // 网络中断或旧版服务端 404 时静默保留队列，等待下次补传。
                break
            }
        }
        return uploadedAny
    }

    // MARK: - 内部生命周期与持久化

    private func registerLifecycleObservers() {
        let nc = NotificationCenter.default
        let bgNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        for name in bgNames {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleBackgroundSync()
                }
            }
            observers.append(token)
        }

        let activeToken = nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleBecameActive()
            }
        }
        observers.append(activeToken)

        let terminateToken = nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTerminateSync()
            }
        }
        observers.append(terminateToken)
    }

    private func handleBackgroundSync() {
        stopForegroundTimer()
        guard let seg = engine.activeSegment, seg.source.usesIdleTimeout else {
            if !pendingSessions.isEmpty {
                triggerBackgroundFlush()
            }
            return
        }
        let emitted = engine.handleAppBackground(nowClock: clockSeconds(for: seg.source), nowWall: nowWallSeconds())
        if !emitted.isEmpty {
            pendingSessions.append(contentsOf: emitted)
            saveQueueToDisk()
        }
        if !pendingSessions.isEmpty {
            triggerBackgroundFlush()
        }
    }

    private func handleBecameActive() {
        if let ctx = activeReaderContext, engine.activeSegment == nil, activeListeningBookKey.isEmpty {
            let nowClock = clockSeconds(for: ctx.source)
            let emitted = engine.startReading(bookKey: ctx.bookKey, source: ctx.source, nowClock: nowClock, nowWall: nowWallSeconds())
            lastActivityAcceptedAt = nowClock
            handleEmitted(emitted, flushImmediately: false)
        }
        updateForegroundTimer()
        if !pendingSessions.isEmpty {
            Task { [weak self] in
                await self?.flushPendingSessions()
            }
        }
    }

    private func handleTerminateSync() {
        stopForegroundTimer()
        guard let seg = engine.activeSegment else { return }
        let emitted = engine.terminateActive(nowClock: clockSeconds(for: seg.source), nowWall: nowWallSeconds())
        if !emitted.isEmpty {
            pendingSessions.append(contentsOf: emitted)
            saveQueueToDisk()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskId != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskId)
        backgroundTaskId = .invalid
    }

    private func triggerBackgroundFlush() {
        let baseURL = currentBaseURL
        guard !baseURL.isEmpty else { return }
        endBackgroundTaskIfNeeded()
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "WPA.ReadingStatsFlush") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
        Task { @MainActor [weak self] in
            if let self {
                _ = await self.flushPendingSessions(baseURL: baseURL)
                self.endBackgroundTaskIfNeeded()
            }
        }
    }

    private func handleEmitted(_ emitted: [PendingReadingSession], flushImmediately: Bool) {
        guard !emitted.isEmpty else { return }
        pendingSessions.append(contentsOf: emitted)
        saveQueueToDisk()
        if flushImmediately {
            Task { [weak self] in
                await self?.flushPendingSessions()
            }
        }
    }

    private func updateForegroundTimer() {
        guard let seg = engine.activeSegment, seg.source.usesIdleTimeout,
              UIApplication.shared.applicationState == .active else {
            stopForegroundTimer()
            return
        }
        if foregroundTickTimer != nil { return }
        foregroundTickTimer = Timer.scheduledTimer(withTimeInterval: Self.foregroundTickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleForegroundTick()
            }
        }
    }

    private func stopForegroundTimer() {
        foregroundTickTimer?.invalidate()
        foregroundTickTimer = nil
    }

    private func handleForegroundTick() {
        guard let seg = engine.activeSegment, seg.source.usesIdleTimeout else {
            stopForegroundTimer()
            return
        }
        let emitted = engine.tick(nowClock: clockSeconds(for: seg.source), nowWall: nowWallSeconds())
        handleEmitted(emitted, flushImmediately: true)
    }

    private func saveQueueToDisk() {
        if let data = try? encoder.encode(pendingSessions) {
            try? data.write(to: queueURL, options: .atomic)
        }
    }

    private static func loadQueueFromDisk(url: URL, decoder: JSONDecoder) -> [PendingReadingSession] {
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([PendingReadingSession].self, from: data) else {
            return []
        }
        return list
    }
}
