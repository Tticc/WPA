import Foundation

// MARK: - 阅读来源与待上报会话

enum ReadingSource: String, Codable, Hashable, Sendable {
    case iosTxt = "ios_txt"
    case iosEpub = "ios_epub"
    case iosListen = "ios_listen"

    /// 亮屏阅读启用 120s 闲置超时与退后台暂停；锁屏听书不启用。
    var usesIdleTimeout: Bool {
        self != .iosListen
    }
}

struct PendingReadingSession: Codable, Hashable, Sendable, Identifiable {
    let sessionId: String
    let bookKey: String
    let source: String
    let startedAt: Int
    let endedAt: Int
    let durationSec: Int

    var id: String { sessionId }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case bookKey = "book_key"
        case source
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationSec = "duration_sec"
    }
}

struct ReadingSessionsUploadResponse: Codable {
    let ok: Bool
    let accepted: Int
    let duplicate: Int
    let ignored: Int
}

// MARK: - 两阶段阅读计时状态机（Pending 200s -> Committed 60s Checkpoint）

struct ReadingSessionEngine {
    static let qualificationSeconds: Double = 200
    static let idleTimeoutSeconds: Double = 120
    static let checkpointIntervalSeconds: Double = 60
    static let maxSingleSegmentSeconds: Int = 14400

    struct ActiveSegment: Equatable {
        let bookKey: String
        let source: ReadingSource
        let sessionStartedWall: Int
        var segmentStartedWall: Int
        var segmentStartedClock: Double
        var lastActivityClock: Double
        var committed: Bool
        var idlePaused: Bool
    }

    private(set) var activeSegment: ActiveSegment?

    mutating func startReading(
        bookKey: String,
        source: ReadingSource,
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard !bookKey.isEmpty, source.usesIdleTimeout else { return [] }
        if let seg = activeSegment {
            // 听书进行中不抢占，杜绝边看边听双计。
            if !seg.source.usesIdleTimeout {
                return []
            }
            // 同书同源且未闲置暂停（例如切章），延续当前预热/正式段。
            if seg.bookKey == bookKey && seg.source == source && !seg.idlePaused {
                return noteActivity(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
            }
        }
        let emitted = finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
        activeSegment = ActiveSegment(
            bookKey: bookKey,
            source: source,
            sessionStartedWall: nowWall,
            segmentStartedWall: nowWall,
            segmentStartedClock: nowClock,
            lastActivityClock: nowClock,
            committed: false,
            idlePaused: false
        )
        return emitted
    }

    mutating func startListening(
        bookKey: String,
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard !bookKey.isEmpty else { return [] }
        if let seg = activeSegment, seg.source == .iosListen && seg.bookKey == bookKey && !seg.idlePaused {
            // 同书自动连播下一章，不中断当前预热/正式段。
            return tick(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
        }
        let emitted = finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
        activeSegment = ActiveSegment(
            bookKey: bookKey,
            source: .iosListen,
            sessionStartedWall: nowWall,
            segmentStartedWall: nowWall,
            segmentStartedClock: nowClock,
            lastActivityClock: nowClock,
            committed: false,
            idlePaused: false
        )
        return emitted
    }

    mutating func noteActivity(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard var seg = activeSegment else { return [] }
        if seg.idlePaused {
            activeSegment = ActiveSegment(
                bookKey: seg.bookKey,
                source: seg.source,
                sessionStartedWall: nowWall,
                segmentStartedWall: nowWall,
                segmentStartedClock: nowClock,
                lastActivityClock: nowClock,
                committed: false,
                idlePaused: false
            )
            return []
        }

        if seg.source.usesIdleTimeout && (nowClock - seg.lastActivityClock) >= Self.idleTimeoutSeconds {
            let emitted = finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
            activeSegment = ActiveSegment(
                bookKey: seg.bookKey,
                source: seg.source,
                sessionStartedWall: nowWall,
                segmentStartedWall: nowWall,
                segmentStartedClock: nowClock,
                lastActivityClock: nowClock,
                committed: false,
                idlePaused: false
            )
            return emitted
        }

        seg.lastActivityClock = max(seg.lastActivityClock, nowClock)
        activeSegment = seg
        return flushCheckpointIfDue(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    mutating func tick(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard let seg = activeSegment, !seg.idlePaused else { return [] }
        if seg.source.usesIdleTimeout && (nowClock - seg.lastActivityClock) >= Self.idleTimeoutSeconds {
            let emitted = finalizeSegment(seg, nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
            activeSegment = ActiveSegment(
                bookKey: seg.bookKey,
                source: seg.source,
                sessionStartedWall: seg.sessionStartedWall,
                segmentStartedWall: nowWall,
                segmentStartedClock: nowClock,
                lastActivityClock: seg.lastActivityClock,
                committed: false,
                idlePaused: true
            )
            return emitted
        }
        return flushCheckpointIfDue(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    mutating func endReading(
        bookKey: String,
        source: ReadingSource,
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard let seg = activeSegment,
              seg.bookKey == bookKey,
              seg.source == source else {
            return []
        }
        return finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    mutating func endListening(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard let seg = activeSegment, seg.source == .iosListen else { return [] }
        return finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    mutating func handleAppBackground(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        guard let seg = activeSegment, seg.source.usesIdleTimeout else { return [] }
        return finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    mutating func terminateActive(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String = { UUID().uuidString.lowercased() }
    ) -> [PendingReadingSession] {
        finalizeActive(nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    private mutating func flushCheckpointIfDue(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String
    ) -> [PendingReadingSession] {
        guard var seg = activeSegment, !seg.idlePaused else { return [] }
        let elapsed = max(0, nowClock - seg.segmentStartedClock)
        if !seg.committed {
            guard elapsed >= Self.qualificationSeconds else { return [] }
            let dur = min(Int(floor(elapsed)), Self.maxSingleSegmentSeconds)
            let startWall = seg.sessionStartedWall
            let endWall = max(startWall, nowWall)
            let session = PendingReadingSession(
                sessionId: idGenerator(),
                bookKey: seg.bookKey,
                source: seg.source.rawValue,
                startedAt: startWall,
                endedAt: endWall,
                durationSec: dur
            )
            seg.committed = true
            seg.segmentStartedClock = nowClock
            seg.segmentStartedWall = nowWall
            activeSegment = seg
            return [session]
        }

        guard elapsed >= Self.checkpointIntervalSeconds else { return [] }
        let dur = min(Int(floor(elapsed)), Self.maxSingleSegmentSeconds)
        let startWall = seg.segmentStartedWall
        let endWall = max(startWall, nowWall)
        let session = PendingReadingSession(
            sessionId: idGenerator(),
            bookKey: seg.bookKey,
            source: seg.source.rawValue,
            startedAt: startWall,
            endedAt: endWall,
            durationSec: dur
        )
        seg.segmentStartedClock = nowClock
        seg.segmentStartedWall = nowWall
        activeSegment = seg
        return [session]
    }

    private mutating func finalizeActive(
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String
    ) -> [PendingReadingSession] {
        guard let seg = activeSegment else { return [] }
        activeSegment = nil
        if seg.idlePaused { return [] }
        return finalizeSegment(seg, nowClock: nowClock, nowWall: nowWall, idGenerator: idGenerator)
    }

    private func finalizeSegment(
        _ seg: ActiveSegment,
        nowClock: Double,
        nowWall: Int,
        idGenerator: () -> String
    ) -> [PendingReadingSession] {
        let effectiveEndClock: Double
        if seg.source.usesIdleTimeout {
            effectiveEndClock = min(nowClock, seg.lastActivityClock + Self.idleTimeoutSeconds)
        } else {
            effectiveEndClock = nowClock
        }
        let rawElapsed = Int(floor(max(0, effectiveEndClock - seg.segmentStartedClock)))
        if !seg.committed {
            guard Double(rawElapsed) >= Self.qualificationSeconds else { return [] }
            let dur = min(rawElapsed, Self.maxSingleSegmentSeconds)
            let startWall = seg.sessionStartedWall
            let computedEnd = startWall + dur
            let endWall = max(startWall, min(max(startWall, nowWall), computedEnd))
            return [
                PendingReadingSession(
                    sessionId: idGenerator(),
                    bookKey: seg.bookKey,
                    source: seg.source.rawValue,
                    startedAt: startWall,
                    endedAt: endWall,
                    durationSec: dur
                )
            ]
        }

        guard rawElapsed >= 1 else { return [] }
        let dur = min(rawElapsed, Self.maxSingleSegmentSeconds)
        let startWall = seg.segmentStartedWall
        let computedEnd = startWall + dur
        let endWall = max(startWall, min(max(startWall, nowWall), computedEnd))
        return [
            PendingReadingSession(
                sessionId: idGenerator(),
                bookKey: seg.bookKey,
                source: seg.source.rawValue,
                startedAt: startWall,
                endedAt: endWall,
                durationSec: dur
            )
        ]
    }
}

// MARK: - 「我的阅读」纯计算与格式化

struct ReadingBookSnapshot: Equatable, Sendable {
    let bookKey: String
    let bookTitle: String
    let author: String
    let isReadFinished: Bool
    let readingProgressRatio: Double
    let readSeconds: Int
    let startedAt: Int
    let finishedAt: Int
    let updatedAt: Int
}

struct MyReadingBookItem: Identifiable, Equatable, Sendable {
    let bookKey: String
    let isReadFinished: Bool
    let progressPercent: Int
    let effectiveReadSeconds: Int
    let effectiveStartedAt: Int
    let finishedAt: Int
    let sortTimestamp: Int
    let subtitle: String

    var id: String { bookKey }
}

struct MyReadingYearSection: Identifiable, Equatable, Sendable {
    let year: Int
    let title: String
    let totalReadSeconds: Int
    let items: [MyReadingBookItem]

    var id: Int { year }
}

enum MyReadingLogic {
    static func effectiveStats(
        for snapshot: ReadingBookSnapshot,
        pendingSessions: [PendingReadingSession]
    ) -> (readSeconds: Int, startedAt: Int) {
        var extraSeconds = 0
        var earliestStart = snapshot.startedAt > 0 ? snapshot.startedAt : 0
        for s in pendingSessions where s.bookKey == snapshot.bookKey {
            if s.durationSec > 0 {
                extraSeconds += s.durationSec
            }
            if s.startedAt > 0 && (earliestStart == 0 || s.startedAt < earliestStart) {
                earliestStart = s.startedAt
            }
        }
        return (max(0, snapshot.readSeconds) + extraSeconds, earliestStart)
    }

    static func shouldDisplay(
        _ snapshot: ReadingBookSnapshot,
        effectiveReadSeconds: Int,
        effectiveStartedAt: Int
    ) -> Bool {
        effectiveReadSeconds > 0
            || effectiveStartedAt > 0
            || snapshot.isReadFinished
            || snapshot.readingProgressRatio > 0
    }

    static func progressPercent(ratio: Double, isReadFinished: Bool) -> Int {
        if isReadFinished { return 100 }
        let clamped = max(0.0, ratio)
        return min(99, Int(floor(clamped * 100.0)))
    }

    static func formatDurationParts(seconds: Int) -> (hours: Int, minutes: Int) {
        let totalMinutes = max(0, seconds) / 60
        return (totalMinutes / 60, totalMinutes % 60)
    }

    static func formatDurationInline(seconds: Int, spaced: Bool = false) -> String {
        let clamped = max(0, seconds)
        if clamped == 0 { return "0分钟" }
        let parts = formatDurationParts(seconds: clamped)
        let sep = spaced ? " " : ""
        if parts.hours > 0 && parts.minutes > 0 {
            return "\(parts.hours)\(sep)小时\(sep)\(parts.minutes)\(sep)分钟"
        }
        if parts.hours > 0 {
            return "\(parts.hours)\(sep)小时"
        }
        if parts.minutes > 0 {
            return "\(parts.minutes)\(sep)分钟"
        }
        return "不足\(sep)1\(sep)分钟"
    }

    static func formatYearMonth(timestamp: Int, calendar: Calendar = .current) -> String? {
        guard timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard let y = comps.year, let m = comps.month else { return nil }
        return "\(y)年\(m)月"
    }

    static func subtitleText(
        isReadFinished: Bool,
        startedAt: Int,
        finishedAt: Int,
        readSeconds: Int,
        calendar: Calendar = .current
    ) -> String {
        if isReadFinished {
            if let ym = formatYearMonth(timestamp: finishedAt, calendar: calendar) {
                return "\(ym)读完"
            }
            return "已读完"
        }
        var parts: [String] = []
        if let ym = formatYearMonth(timestamp: startedAt, calendar: calendar) {
            parts.append("\(ym)开始")
        }
        if readSeconds > 0 {
            parts.append("已读 \(formatDurationInline(seconds: readSeconds))")
        }
        return parts.isEmpty ? "在读" : parts.joined(separator: " · ")
    }

    static func groupByYear(
        snapshots: [ReadingBookSnapshot],
        pendingSessions: [PendingReadingSession],
        query: String = "",
        calendar: Calendar = .current
    ) -> [MyReadingYearSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var buckets: [Int: [MyReadingBookItem]] = [:]

        for snap in snapshots {
            let (effSec, effStart) = effectiveStats(for: snap, pendingSessions: pendingSessions)
            guard shouldDisplay(snap, effectiveReadSeconds: effSec, effectiveStartedAt: effStart) else {
                continue
            }
            if !trimmed.isEmpty {
                let hitTitle = snap.bookTitle.localizedCaseInsensitiveContains(trimmed)
                let hitAuthor = snap.author.localizedCaseInsensitiveContains(trimmed)
                if !hitTitle && !hitAuthor { continue }
            }

            let anchorTs = snap.isReadFinished
                ? (snap.finishedAt > 0 ? snap.finishedAt : snap.updatedAt)
                : (effStart > 0 ? effStart : snap.updatedAt)
            let year: Int
            if anchorTs > 0 {
                let date = Date(timeIntervalSince1970: TimeInterval(anchorTs))
                year = calendar.component(.year, from: date)
            } else {
                year = 0
            }

            let item = MyReadingBookItem(
                bookKey: snap.bookKey,
                isReadFinished: snap.isReadFinished,
                progressPercent: progressPercent(ratio: snap.readingProgressRatio, isReadFinished: snap.isReadFinished),
                effectiveReadSeconds: effSec,
                effectiveStartedAt: effStart,
                finishedAt: snap.finishedAt,
                sortTimestamp: max(snap.finishedAt, max(snap.updatedAt, effStart)),
                subtitle: subtitleText(
                    isReadFinished: snap.isReadFinished,
                    startedAt: effStart,
                    finishedAt: snap.finishedAt,
                    readSeconds: effSec,
                    calendar: calendar
                )
            )
            buckets[year, default: []].append(item)
        }

        let sortedYears = buckets.keys.sorted { a, b in
            if a == 0 { return false }
            if b == 0 { return true }
            return a > b
        }

        return sortedYears.compactMap { year in
            guard let list = buckets[year], !list.isEmpty else { return nil }
            let sortedItems = list.sorted { $0.sortTimestamp > $1.sortTimestamp }
            let totalSec = sortedItems.reduce(0) { $0 + $1.effectiveReadSeconds }
            let title = year > 0 ? "\(year)年" : "更早"
            return MyReadingYearSection(year: year, title: title, totalReadSeconds: totalSec, items: sortedItems)
        }
    }
}
