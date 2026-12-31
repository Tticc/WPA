"""WSL Swift unit tests for ReadingSessionEngine and MyReadingLogic (Foundation-only)."""
from pathlib import Path
import shutil
import subprocess
import unittest


class ReadingTrackerTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_engine_and_my_reading_logic(self):
        model = Path(__file__).resolve().parents[1] / "ios/WPA/Models/ReadingTimeModels.swift"
        program = model.read_text(encoding="utf-8") + r'''
var seq = 0
func nextId() -> String {
    seq += 1
    return "s-\(seq)"
}

func assertEq<T: Equatable>(_ lhs: T, _ rhs: T, _ msg: String) {
    if lhs != rhs {
        fatalError("ASSERT FAILED: \(msg) (got \(lhs), expected \(rhs))")
    }
}

// 1. 200s 预热门槛：199s 退出 / 退后台 / 闲置均作废
do {
    var eng = ReadingSessionEngine()
    assertEq(eng.startReading(bookKey: "b1", source: .iosTxt, nowClock: 0, nowWall: 1000, idGenerator: nextId), [], "start")
    assertEq(eng.noteActivity(nowClock: 100, nowWall: 1100, idGenerator: nextId), [], "act 100")
    assertEq(eng.tick(nowClock: 199, nowWall: 1199, idGenerator: nextId), [], "tick 199")
    assertEq(eng.endReading(bookKey: "b1", source: .iosTxt, nowClock: 199, nowWall: 1199, idGenerator: nextId), [], "end 199")

    _ = eng.startReading(bookKey: "b1", source: .iosEpub, nowClock: 300, nowWall: 1300, idGenerator: nextId)
    _ = eng.noteActivity(nowClock: 400, nowWall: 1400, idGenerator: nextId)
    assertEq(eng.handleAppBackground(nowClock: 499, nowWall: 1499, idGenerator: nextId), [], "bg 199")

    _ = eng.startReading(bookKey: "b1", source: .iosTxt, nowClock: 600, nowWall: 1600, idGenerator: nextId)
    // 00:30 最后交互，04:00 触发闲置 -> 00:30 + 02:00 = 150s < 200s
    assertEq(eng.noteActivity(nowClock: 630, nowWall: 1630, idGenerator: nextId), [], "act 30")
    assertEq(eng.tick(nowClock: 840, nowWall: 1840, idGenerator: nextId), [], "idle 150 < 200")
}

// 2. 满 200s 整算，并写入真实打开时刻 sessionStartedWall
do {
    var eng = ReadingSessionEngine()
    _ = eng.startReading(bookKey: "b1", source: .iosTxt, nowClock: 100, nowWall: 1700000000, idGenerator: nextId)
    _ = eng.noteActivity(nowClock: 200, nowWall: 1700000100, idGenerator: nextId)
    let out = eng.endReading(bookKey: "b1", source: .iosTxt, nowClock: 300, nowWall: 1700000200, idGenerator: nextId)
    assertEq(out.count, 1, "exact 200 emits 1")
    assertEq(out[0].durationSec, 200, "exact 200 duration")
    assertEq(out[0].startedAt, 1700000000, "exact 200 startedAt")
}

// 3. 连续 330s 切片：200 + 60 + 60 + 10 = 330s，且 sessionId 唯一
do {
    var eng = ReadingSessionEngine()
    var collected: [PendingReadingSession] = []
    _ = eng.startReading(bookKey: "b2", source: .iosEpub, nowClock: 0, nowWall: 2000, idGenerator: nextId)
    collected += eng.noteActivity(nowClock: 100, nowWall: 2100, idGenerator: nextId)
    collected += eng.tick(nowClock: 199, nowWall: 2199, idGenerator: nextId)
    collected += eng.noteActivity(nowClock: 200, nowWall: 2200, idGenerator: nextId)
    collected += eng.noteActivity(nowClock: 260, nowWall: 2260, idGenerator: nextId)
    collected += eng.noteActivity(nowClock: 320, nowWall: 2320, idGenerator: nextId)
    collected += eng.endReading(bookKey: "b2", source: .iosEpub, nowClock: 330, nowWall: 2330, idGenerator: nextId)
    assertEq(collected.map(\.durationSec), [200, 60, 60, 10], "330 split")
    assertEq(Set(collected.map(\.sessionId)).count, 4, "unique session ids")
    assertEq(collected.first?.startedAt, 2000, "first segment startedAt")
}

// 4. 120s 闲置截断：00:00 开始，01:30 交互，05:00 tick -> 计 210s；再次交互重新开预热
do {
    var eng = ReadingSessionEngine()
    _ = eng.startReading(bookKey: "b3", source: .iosTxt, nowClock: 0, nowWall: 3000, idGenerator: nextId)
    _ = eng.noteActivity(nowClock: 90, nowWall: 3090, idGenerator: nextId)
    let out = eng.tick(nowClock: 300, nowWall: 3300, idGenerator: nextId)
    assertEq(out.count, 1, "idle 210 emits 1")
    assertEq(out[0].durationSec, 210, "idle 210 clamped to lastActivity + 120")
    assertEq(eng.activeSegment?.idlePaused, true, "enters idlePaused")
    // 闲置恢复后重新进入预热
    assertEq(eng.noteActivity(nowClock: 350, nowWall: 3350, idGenerator: nextId), [], "resume starts pending")
    assertEq(eng.endReading(bookKey: "b3", source: .iosTxt, nowClock: 400, nowWall: 3400, idGenerator: nextId), [], "resume 50s discarded")
}

// 5. 同书同源切章不打断预热；同书听书连播不打断预热
do {
    var eng = ReadingSessionEngine()
    _ = eng.startReading(bookKey: "b4", source: .iosTxt, nowClock: 0, nowWall: 4000, idGenerator: nextId)
    _ = eng.startReading(bookKey: "b4", source: .iosTxt, nowClock: 100, nowWall: 4100, idGenerator: nextId)
    let out = eng.endReading(bookKey: "b4", source: .iosTxt, nowClock: 205, nowWall: 4205, idGenerator: nextId)
    assertEq(out.map(\.durationSec), [205], "chapter switch keeps warmup")

    _ = eng.startListening(bookKey: "b4", nowClock: 500, nowWall: 4500, idGenerator: nextId)
    _ = eng.startListening(bookKey: "b4", nowClock: 610, nowWall: 4610, idGenerator: nextId)
    // 听书后台不中断
    assertEq(eng.handleAppBackground(nowClock: 720, nowWall: 4720, idGenerator: nextId), [], "bg keeps listening")
    // 亮屏阅读不抢占听书
    assertEq(eng.startReading(bookKey: "b4", source: .iosTxt, nowClock: 730, nowWall: 4730, idGenerator: nextId), [], "reading does not preempt listening")
    let listenOut = eng.endListening(nowClock: 750, nowWall: 4750, idGenerator: nextId)
    assertEq(listenOut.map(\.durationSec), [250], "listen auto next keeps warmup & ignores bg")
    assertEq(listenOut.first?.source, "ios_listen", "listen source")
}

// 6. 防双计：亮屏阅读 210s 后切听书，先结算阅读 210s，再开听书预热
do {
    var eng = ReadingSessionEngine()
    _ = eng.startReading(bookKey: "b5", source: .iosTxt, nowClock: 0, nowWall: 5000, idGenerator: nextId)
    _ = eng.noteActivity(nowClock: 100, nowWall: 5100, idGenerator: nextId)
    let switched = eng.startListening(bookKey: "b5", nowClock: 210, nowWall: 5210, idGenerator: nextId)
    assertEq(switched.count, 1, "switch settles reading")
    assertEq(switched[0].source, "ios_txt", "settled reading source")
    assertEq(switched[0].durationSec, 210, "settled reading duration")
    // 听书只听了 30s -> 作废
    assertEq(eng.endListening(nowClock: 240, nowWall: 5240, idGenerator: nextId), [], "short listen discarded")
}

// 7. 单段 14400s (4h) 封顶
do {
    var eng = ReadingSessionEngine()
    _ = eng.startListening(bookKey: "b6", nowClock: 0, nowWall: 6000, idGenerator: nextId)
    let out = eng.endListening(nowClock: 20000, nowWall: 26000, idGenerator: nextId)
    assertEq(out.map(\.durationSec), [14400], "capped at 4h")
}

// 8. MyReadingLogic：99% 封顶、队列合并、过滤、文案、按年分组
do {
    assertEq(MyReadingLogic.progressPercent(ratio: 0.999, isReadFinished: false), 99, "cap 99%")
    assertEq(MyReadingLogic.progressPercent(ratio: 0.429, isReadFinished: false), 42, "floor 42%")
    assertEq(MyReadingLogic.progressPercent(ratio: 0.5, isReadFinished: true), 100, "finished 100%")

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    func ts(_ y: Int, _ m: Int, _ d: Int) -> Int {
        Int(cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!.timeIntervalSince1970)
    }

    let sUnread = ReadingBookSnapshot(bookKey: "u", bookTitle: "未读书", author: "", isReadFinished: false, readingProgressRatio: 0, readSeconds: 0, startedAt: 0, finishedAt: 0, updatedAt: ts(2026, 12, 1))
    let sReading = ReadingBookSnapshot(bookKey: "r", bookTitle: "置身事内", author: "兰小欢", isReadFinished: false, readingProgressRatio: 0.999, readSeconds: 3600, startedAt: ts(2026, 11, 2), finishedAt: 0, updatedAt: ts(2026, 12, 10))
    let sDone = ReadingBookSnapshot(bookKey: "d", bookTitle: "纳瓦尔宝典", author: "埃里克", isReadFinished: true, readingProgressRatio: 1.0, readSeconds: 33060, startedAt: ts(2025, 8, 1), finishedAt: ts(2025, 9, 10), updatedAt: ts(2025, 9, 10))
    let sDoneNoTs = ReadingBookSnapshot(bookKey: "dn", bookTitle: "老书", author: "", isReadFinished: true, readingProgressRatio: 1.0, readSeconds: 0, startedAt: 0, finishedAt: 0, updatedAt: 0)

    let pending = [
        PendingReadingSession(sessionId: "p1", bookKey: "r", source: "ios_txt", startedAt: ts(2026, 10, 5), endedAt: ts(2026, 10, 5) + 300, durationSec: 300)
    ]

    let sections = MyReadingLogic.groupByYear(snapshots: [sUnread, sReading, sDone, sDoneNoTs], pendingSessions: pending, calendar: cal)
    assertEq(sections.map(\.year), [2026, 2025, 0], "year order desc with unknown last")
    assertEq(sections[0].title, "2026年", "2026 title")
    assertEq(sections[0].items.count, 1, "unread hidden")
    assertEq(sections[0].items[0].progressPercent, 99, "99%")
    assertEq(sections[0].items[0].effectiveReadSeconds, 3900, "merged seconds")
    assertEq(sections[0].items[0].subtitle, "2026年10月开始 · 已读 1小时5分钟", "reading subtitle uses earliest pending start")
    assertEq(sections[1].items[0].subtitle, "2025年9月读完", "done subtitle")
    assertEq(sections[2].title, "更早", "unknown year title")
    assertEq(sections[2].items[0].subtitle, "已读完", "done without finishedAt")

    let searched = MyReadingLogic.groupByYear(snapshots: [sUnread, sReading, sDone], pendingSessions: pending, query: "兰小欢", calendar: cal)
    assertEq(searched.count, 1, "search by author")
    assertEq(searched[0].items.map(\.bookKey), ["r"], "search hit")
}

print("READING_TRACKER_SWIFT_OK")
'''
        subprocess.run(["swift", "-swift-version", "5", "-"], input=program.encode(), check=True, timeout=60)
