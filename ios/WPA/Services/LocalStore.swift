import CryptoKit
import Foundation

@MainActor
final class LocalStore: ObservableObject {
    static let shared = LocalStore()

    @Published private(set) var cachedCountByBook: [String: Int] = [:]
    @Published private(set) var downloadProgressByBook: [String: String] = [:]
    @Published private(set) var totalDiskBytes: Int64 = 0
    @Published private(set) var translationHistory: [TranslationRecord] = []

    private static let maxTranslationHistory = 50

    private let fm = FileManager.default
    private let rootDir: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var scrollPositionMap: [String: ScrollPositionRecord] = [:]

    private struct ScrollPositionRecord: Codable {
        let y: Double
        let updatedAt: TimeInterval
    }

    private init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.rootDir = appSupport.appendingPathComponent("WPA", isDirectory: true)
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: rootDir.appendingPathComponent("books", isDirectory: true), withIntermediateDirectories: true)
        self.scrollPositionMap = Self.loadScrollMapFromDisk(url: rootDir.appendingPathComponent("scroll_positions.json"), decoder: decoder)
        self.translationHistory = Self.loadTranslationHistoryFromDisk(
            url: rootDir.appendingPathComponent("translation_history.json"),
            decoder: decoder
        )
        refreshStorageStats()
    }

    private func sha256Hex(_ str: String) -> String {
        let digest = SHA256.hash(data: Data(str.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func bookDir(for bookKey: String) -> URL {
        rootDir.appendingPathComponent("books", isDirectory: true).appendingPathComponent(sha256Hex(bookKey), isDirectory: true)
    }

    private func chaptersDir(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("chapters", isDirectory: true)
    }

    private func chapterFileURL(bookKey: String, chapterUrl: String) -> URL {
        chaptersDir(for: bookKey).appendingPathComponent("\(sha256Hex(chapterUrl)).json")
    }

    // MARK: - 书架快照

    private var booksSnapshotURL: URL {
        rootDir.appendingPathComponent("books_snapshot.json")
    }

    func saveBooksSnapshot(_ books: [Book]) {
        if let data = try? encoder.encode(books) {
            try? data.write(to: booksSnapshotURL, options: .atomic)
        }
        refreshCacheCounts(for: books)
    }

    func loadBooksSnapshot() -> [Book] {
        guard let data = try? Data(contentsOf: booksSnapshotURL),
              let books = try? decoder.decode([Book].self, from: data) else {
            return []
        }
        return books
    }

    // MARK: - 目录与本地进度

    func saveTOC(bookKey: String, chapters: [CachedChapterMeta]) {
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tocURL = dir.appendingPathComponent("toc.json")
        if let data = try? encoder.encode(chapters) {
            try? data.write(to: tocURL, options: .atomic)
        }
    }

    func loadTOC(bookKey: String) -> [CachedChapterMeta] {
        let tocURL = bookDir(for: bookKey).appendingPathComponent("toc.json")
        guard let data = try? Data(contentsOf: tocURL),
              let chapters = try? decoder.decode([CachedChapterMeta].self, from: data) else {
            return []
        }
        return chapters
    }

    func saveLocalProgress(bookKey: String, chapterTitle: String, chapterUrl: String) {
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("progress.json")
        let prog = PendingProgress(
            bookKey: bookKey,
            chapterTitle: chapterTitle,
            chapterUrl: chapterUrl,
            updatedAt: Date().timeIntervalSince1970
        )
        if let data = try? encoder.encode(prog) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func loadLocalProgress(bookKey: String) -> PendingProgress? {
        let url = bookDir(for: bookKey).appendingPathComponent("progress.json")
        guard let data = try? Data(contentsOf: url),
              let prog = try? decoder.decode(PendingProgress.self, from: data) else {
            return nil
        }
        return prog
    }

    // MARK: - 章内滚动位置记忆（杀掉 App 重开精准续读）

    private var scrollPositionsURL: URL {
        rootDir.appendingPathComponent("scroll_positions.json")
    }

    private static func loadScrollMapFromDisk(url: URL, decoder: JSONDecoder) -> [String: ScrollPositionRecord] {
        guard let data = try? Data(contentsOf: url),
              let map = try? decoder.decode([String: ScrollPositionRecord].self, from: data) else {
            return [:]
        }
        return map
    }

    func saveScrollPosition(chapterUrl: String, offsetY: Double) {
        guard !chapterUrl.isEmpty else { return }
        let clampedY = max(0, offsetY)
        if clampedY < 1 {
            guard scrollPositionMap.removeValue(forKey: chapterUrl) != nil else { return }
        } else {
            scrollPositionMap[chapterUrl] = ScrollPositionRecord(y: clampedY, updatedAt: Date().timeIntervalSince1970)
            if scrollPositionMap.count > 80 {
                let sortedKeys = scrollPositionMap.sorted { $0.value.updatedAt < $1.value.updatedAt }.map(\.key)
                for k in sortedKeys.prefix(scrollPositionMap.count - 80) {
                    scrollPositionMap.removeValue(forKey: k)
                }
            }
        }
        if let data = try? encoder.encode(scrollPositionMap) {
            try? data.write(to: scrollPositionsURL, options: .atomic)
        }
    }

    func loadScrollPosition(chapterUrl: String) -> Double? {
        guard !chapterUrl.isEmpty,
              let rec = scrollPositionMap[chapterUrl],
              rec.y > 20 else {
            return nil
        }
        return rec.y
    }

    // MARK: - 待同步队列（断网读完，恢复网络自动回传 VPS）

    private var pendingQueueURL: URL {
        rootDir.appendingPathComponent("pending_progress.json")
    }

    private func loadPendingMap() -> [String: PendingProgress] {
        guard let data = try? Data(contentsOf: pendingQueueURL),
              let map = try? decoder.decode([String: PendingProgress].self, from: data) else {
            return [:]
        }
        return map
    }

    private func savePendingMap(_ map: [String: PendingProgress]) {
        if let data = try? encoder.encode(map) {
            try? data.write(to: pendingQueueURL, options: .atomic)
        }
    }

    func queuePendingProgress(bookKey: String, chapterTitle: String, chapterUrl: String) {
        var map = loadPendingMap()
        map[bookKey] = PendingProgress(
            bookKey: bookKey,
            chapterTitle: chapterTitle,
            chapterUrl: chapterUrl,
            updatedAt: Date().timeIntervalSince1970
        )
        savePendingMap(map)
    }

    func flushPendingProgress(baseURL: String) async {
        var map = loadPendingMap()
        guard !map.isEmpty else { return }
        for (bookKey, item) in map {
            do {
                try await APIClient.shared.syncProgress(
                    baseURL: baseURL,
                    bookKey: item.bookKey,
                    chapterTitle: item.chapterTitle,
                    chapterUrl: item.chapterUrl
                )
                if map[bookKey]?.updatedAt == item.updatedAt {
                    map.removeValue(forKey: bookKey)
                }
            } catch {
                // 保持队列，下次联网再重试
            }
        }
        savePendingMap(map)
    }

    // MARK: - 章节正文永久缓存

    func saveChapter(_ chapter: ChapterContent) {
        guard !chapter.bookKey.isEmpty else { return }
        let dir = chaptersDir(for: chapter.bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = chapterFileURL(bookKey: chapter.bookKey, chapterUrl: chapter.chapterUrl)
        if let data = try? encoder.encode(chapter) {
            try? data.write(to: fileURL, options: .atomic)
        }
        cachedCountByBook[chapter.bookKey] = countLocalChapters(for: chapter.bookKey)
    }

    func saveChapters(_ chapters: [ChapterContent], updateDiskStats: Bool = true) {
        var touchedBooks: Set<String> = []
        for ch in chapters where !ch.bookKey.isEmpty {
            let dir = chaptersDir(for: ch.bookKey)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = chapterFileURL(bookKey: ch.bookKey, chapterUrl: ch.chapterUrl)
            if let data = try? encoder.encode(ch) {
                try? data.write(to: fileURL, options: .atomic)
            }
            touchedBooks.insert(ch.bookKey)
        }
        for bk in touchedBooks {
            cachedCountByBook[bk] = countLocalChapters(for: bk)
        }
        if updateDiskStats {
            refreshDiskSize()
        }
    }

    func loadChapter(bookKey: String, chapterUrl: String) -> ChapterContent? {
        let fileURL = chapterFileURL(bookKey: bookKey, chapterUrl: chapterUrl)
        guard let data = try? Data(contentsOf: fileURL),
              let ch = try? decoder.decode(ChapterContent.self, from: data) else {
            return nil
        }
        return ch
    }

    func hasChapter(bookKey: String, chapterUrl: String) -> Bool {
        fm.fileExists(atPath: chapterFileURL(bookKey: bookKey, chapterUrl: chapterUrl).path)
    }

    func aheadCacheInfo(bookKey: String, currentUrl: String, firstNextUrl: String, limit: Int) -> (cachedAhead: Int, firstMissingUrl: String?) {
        var cachedCount = 0
        var cursor = firstNextUrl
        var visited: Set<String> = [currentUrl]
        while cachedCount < limit && !cursor.isEmpty && !visited.contains(cursor) {
            visited.insert(cursor)
            guard let ch = loadChapter(bookKey: bookKey, chapterUrl: cursor) else {
                return (cachedCount, cursor)
            }
            cachedCount += 1
            cursor = ch.nextCachedUrl
        }
        return (cachedCount, nil)
    }

    func countLocalChapters(for bookKey: String) -> Int {
        let dir = chaptersDir(for: bookKey)
        let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.count
    }

    func refreshCacheCounts(for books: [Book]) {
        for book in books {
            cachedCountByBook[book.bookKey] = countLocalChapters(for: book.bookKey)
        }
        refreshDiskSize()
    }

    func clearBookLocalCache(bookKey: String) {
        let dir = bookDir(for: bookKey)
        try? fm.removeItem(at: dir)
        cachedCountByBook[bookKey] = 0
        refreshDiskSize()
    }

    func clearAllLocalCache() {
        let booksRoot = rootDir.appendingPathComponent("books", isDirectory: true)
        try? fm.removeItem(at: booksRoot)
        try? fm.createDirectory(at: booksRoot, withIntermediateDirectories: true)
        cachedCountByBook.removeAll()
        refreshDiskSize()
    }

    func refreshStorageStats() {
        refreshDiskSize()
    }

    private func refreshDiskSize() {
        let booksRoot = rootDir.appendingPathComponent("books", isDirectory: true)
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: booksRoot, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        totalDiskBytes = total
    }

    var formattedDiskSize: String {
        ByteCountFormatter.string(fromByteCount: totalDiskBytes, countStyle: .file)
    }

    // MARK: - 整本/增量批量离线下载

    private static let offlineBatchSize = 25

    private func withTransientRetry<T>(
        label: String,
        maxAttempts: Int = 4,
        onRetry: (Int, Error) -> Void,
        operation: () async throws -> T
    ) async throws -> T {
        let retryDelays: [Double] = [1.5, 3.0, 5.0]
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch {
                if attempt >= maxAttempts || error is CancellationError || !APIClient.isTransientNetworkError(error) {
                    throw error
                }
                let delay = retryDelays[min(attempt - 1, retryDelays.count - 1)]
                let nsErr = error as NSError
                DebugLogStore.log("DL", "\(label) 第 \(attempt) 次失败(\(nsErr.domain) \(nsErr.code))，\(delay)s 后重试（\(attempt)/\(maxAttempts - 1)）")
                onRetry(attempt, error)
                try await Task.sleep(for: .seconds(delay))
                attempt += 1
            }
        }
    }

    func downloadEntireBook(baseURL: String, book: Book) async throws -> Int {
        downloadProgressByBook[book.bookKey] = "正在获取目录..."
        var totalFetched = 0
        defer {
            downloadProgressByBook.removeValue(forKey: book.bookKey)
            if totalFetched > 0 {
                cachedCountByBook[book.bookKey] = countLocalChapters(for: book.bookKey)
                refreshDiskSize()
            }
        }
        DebugLogStore.log("DL", "开始全本下载《\(book.bookTitle)》 base=\(baseURL) batch=\(Self.offlineBatchSize)")

        let detailStart = Date()
        let detail = try await withTransientRetry(
            label: "获取目录",
            onRetry: { attempt, _ in
                self.downloadProgressByBook[book.bookKey] = "正在获取目录（重试 \(attempt)/3）..."
            },
            operation: {
                try await APIClient.shared.fetchBookDetail(baseURL: baseURL, bookKey: book.bookKey)
            }
        )
        let chapters = detail.chapters
        DebugLogStore.log("DL", "获取目录完成：\(chapters.count) 章，耗时 \(Int(Date().timeIntervalSince(detailStart) * 1000))ms")
        saveTOC(bookKey: book.bookKey, chapters: chapters)
        guard !chapters.isEmpty else { return 0 }

        var idx = 0
        while idx < chapters.count {
            // 跳过本机已经缓存过的连续段，只拉缺失部分，断点续下极快
            while idx < chapters.count && hasChapter(bookKey: book.bookKey, chapterUrl: chapters[idx].chapterUrl) {
                idx += 1
            }
            if idx >= chapters.count { break }

            let startUrl = chapters[idx].chapterUrl
            downloadProgressByBook[book.bookKey] = "已离线 \(idx)/\(chapters.count) 章"
            let batchNetStart = Date()
            let batch = try await withTransientRetry(
                label: "批次(idx=\(idx))",
                onRetry: { attempt, _ in
                    self.downloadProgressByBook[book.bookKey] = "已离线 \(idx)/\(chapters.count) 章 · 重试 \(attempt)/3"
                },
                operation: {
                    try await APIClient.shared.fetchChaptersBatch(
                        baseURL: baseURL,
                        startUrl: startUrl,
                        count: Self.offlineBatchSize,
                        includeStart: true,
                        sync: false
                    )
                }
            )
            let netMs = Int(Date().timeIntervalSince(batchNetStart) * 1000)
            if batch.isEmpty {
                break
            }
            let diskStart = Date()
            saveChapters(batch, updateDiskStats: false)
            let diskMs = Int(Date().timeIntervalSince(diskStart) * 1000)
            DebugLogStore.log("DL", "批次 \(batch.count) 章完成：网络 \(netMs)ms + 写盘 \(diskMs)ms（进度 \(idx + batch.count)/\(chapters.count)）")
            totalFetched += batch.count
            idx += batch.count
        }
        DebugLogStore.log("DL", "全本下载结束，新增 \(totalFetched) 章")
        return totalFetched
    }

    // MARK: - 词库离线缓存

    private var vocabCacheURL: URL {
        rootDir.appendingPathComponent("vocab_cache.json")
    }

    func saveVocabCache(_ words: [VocabWord]) {
        if let data = try? encoder.encode(words) {
            try? data.write(to: vocabCacheURL, options: .atomic)
        }
    }

    func loadVocabCache() -> [VocabWord] {
        guard let data = try? Data(contentsOf: vocabCacheURL),
              let words = try? decoder.decode([VocabWord].self, from: data) else {
            return []
        }
        return words
    }

    // MARK: - 离线翻译历史（最多保留 50 篇）

    private var translationHistoryURL: URL {
        rootDir.appendingPathComponent("translation_history.json")
    }

    private static func loadTranslationHistoryFromDisk(url: URL, decoder: JSONDecoder) -> [TranslationRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? decoder.decode([TranslationRecord].self, from: data) else {
            return []
        }
        return records.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func persistTranslationHistory() {
        if let data = try? encoder.encode(translationHistory) {
            try? data.write(to: translationHistoryURL, options: .atomic)
        }
        refreshDiskSize()
    }

    func saveTranslationRecord(_ record: TranslationRecord) {
        var list = translationHistory.filter { $0.id != record.id }
        list.insert(record, at: 0)
        list.sort { $0.updatedAt > $1.updatedAt }
        if list.count > Self.maxTranslationHistory {
            list = Array(list.prefix(Self.maxTranslationHistory))
        }
        translationHistory = list
        persistTranslationHistory()
    }

    func deleteTranslationRecord(id: String) {
        translationHistory.removeAll { $0.id == id }
        persistTranslationHistory()
    }

    func clearTranslationHistory() {
        translationHistory = []
        try? fm.removeItem(at: translationHistoryURL)
        refreshDiskSize()
    }
}
