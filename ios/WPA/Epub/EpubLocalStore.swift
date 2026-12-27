import CryptoKit
import Foundation

@MainActor
final class EpubLocalStore: ObservableObject {
    static let shared = EpubLocalStore()

    @Published private(set) var cachedSizeByBook: [String: Int64] = [:]
    @Published private(set) var totalEpubBytes: Int64 = 0

    private let fm = FileManager.default
    private let rootDir: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.rootDir = appSupport
            .appendingPathComponent("WPA", isDirectory: true)
            .appendingPathComponent("epubs", isDirectory: true)
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        refreshStats()
    }

    func bookHash(for bookKey: String) -> String {
        let digest = SHA256.hash(data: Data(bookKey.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func bookDir(for bookKey: String) -> URL {
        rootDir.appendingPathComponent(bookHash(for: bookKey), isDirectory: true)
    }

    func epubFileURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("book.epub")
    }

    func unpackedDirURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("unpacked", isDirectory: true)
    }

    func metaFileURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("meta.json")
    }

    func progressFileURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("progress.json")
    }

    func displayPrefsFileURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("display_prefs.json")
    }

    func coverFileURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent("cover.jpg")
    }

    func coverMissingMarkerURL(for bookKey: String) -> URL {
        bookDir(for: bookKey).appendingPathComponent(".cover_missing")
    }

    private var pendingProgressURL: URL {
        rootDir.appendingPathComponent("pending_epub_progress.json")
    }

    func hasLocalCover(bookKey: String) -> Bool {
        fm.fileExists(atPath: coverFileURL(for: bookKey).path)
    }

    func isCoverMarkedMissing(bookKey: String) -> Bool {
        fm.fileExists(atPath: coverMissingMarkerURL(for: bookKey).path)
    }

    func saveCoverData(_ data: Data, bookKey: String) {
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let missing = coverMissingMarkerURL(for: bookKey)
        if fm.fileExists(atPath: missing.path) { try? fm.removeItem(at: missing) }
        try? data.write(to: coverFileURL(for: bookKey), options: .atomic)
    }

    func markCoverMissing(bookKey: String) {
        guard !hasLocalCover(bookKey: bookKey) else { return }
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data("0".utf8).write(to: coverMissingMarkerURL(for: bookKey), options: .atomic)
    }

    func queuePendingProgress(_ progress: EpubProgress) {
        var map = loadPendingProgressMap()
        map[progress.bookKey] = progress
        if let data = try? encoder.encode(map) {
            try? data.write(to: pendingProgressURL, options: .atomic)
        }
    }

    private func loadPendingProgressMap() -> [String: EpubProgress] {
        guard let data = try? Data(contentsOf: pendingProgressURL),
              let map = try? decoder.decode([String: EpubProgress].self, from: data) else {
            return [:]
        }
        return map
    }

    func flushPendingProgress(baseURL: String) async {
        var map = loadPendingProgressMap()
        guard !map.isEmpty else { return }
        for (bookKey, item) in map {
            do {
                try await APIClient.shared.syncEpubProgress(baseURL: baseURL, progress: item)
                if map[bookKey]?.updatedAt == item.updatedAt {
                    map.removeValue(forKey: bookKey)
                }
            } catch {
                // 保持队列，下次联网重试
            }
        }
        if let data = try? encoder.encode(map) {
            try? data.write(to: pendingProgressURL, options: .atomic)
        }
    }

    func hasLocalEpub(bookKey: String) -> Bool {
        fm.fileExists(atPath: epubFileURL(for: bookKey).path)
    }

    func hasUnpacked(bookKey: String) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: unpackedDirURL(for: bookKey).path, isDirectory: &isDir) && isDir.boolValue
    }

    func hasUnpackedReady(bookKey: String) -> Bool {
        let marker = unpackedDirURL(for: bookKey).appendingPathComponent(".ready")
        return fm.fileExists(atPath: marker.path)
    }

    func saveImportedEpub(bookKey: String, from tempURL: URL) throws {
        let dir = bookDir(for: bookKey)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = epubFileURL(for: bookKey)
        let tmp = dir.appendingPathComponent("book.epub.tmp")
        if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) }
        try fm.copyItem(at: tempURL, to: tmp)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: tmp, to: dest)
        // 清空旧解压目录与封面缓存，确保下次打开/刷新读取新文件
        let unpacked = unpackedDirURL(for: bookKey)
        if fm.fileExists(atPath: unpacked.path) { try? fm.removeItem(at: unpacked) }
        let cover = coverFileURL(for: bookKey)
        if fm.fileExists(atPath: cover.path) { try? fm.removeItem(at: cover) }
        let missing = coverMissingMarkerURL(for: bookKey)
        if fm.fileExists(atPath: missing.path) { try? fm.removeItem(at: missing) }
        refreshStats()
    }

    func saveMeta(_ meta: EpubMeta, bookKey: String) {
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(meta) {
            try? data.write(to: metaFileURL(for: bookKey), options: .atomic)
        }
    }

    func loadMeta(bookKey: String) -> EpubMeta? {
        guard let data = try? Data(contentsOf: metaFileURL(for: bookKey)) else { return nil }
        return try? decoder.decode(EpubMeta.self, from: data)
    }

    func saveProgress(_ progress: EpubProgress) {
        let dir = bookDir(for: progress.bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(progress) {
            try? data.write(to: progressFileURL(for: progress.bookKey), options: .atomic)
        }
    }

    func loadProgress(bookKey: String) -> EpubProgress? {
        guard let data = try? Data(contentsOf: progressFileURL(for: bookKey)) else { return nil }
        return try? decoder.decode(EpubProgress.self, from: data)
    }

    func loadDisplayPrefs(bookKey: String) -> EpubDisplayPrefs {
        guard let data = try? Data(contentsOf: displayPrefsFileURL(for: bookKey)),
              let prefs = try? decoder.decode(EpubDisplayPrefs.self, from: data) else {
            return EpubDisplayPrefs()
        }
        return prefs
    }

    func saveDisplayPrefs(_ prefs: EpubDisplayPrefs, bookKey: String) {
        let dir = bookDir(for: bookKey)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: displayPrefsFileURL(for: bookKey), options: .atomic)
        }
    }

    func isTraditionalToSimplifiedEnabled(bookKey: String) -> Bool {
        loadDisplayPrefs(bookKey: bookKey).convertToSimplified
    }

    func setTraditionalToSimplified(_ enabled: Bool, bookKey: String) {
        var prefs = loadDisplayPrefs(bookKey: bookKey)
        prefs.convertToSimplified = enabled
        saveDisplayPrefs(prefs, bookKey: bookKey)
    }

    func ensureUnpacked(bookKey: String) async throws -> URL {
        let epubURL = epubFileURL(for: bookKey)
        guard fm.fileExists(atPath: epubURL.path) else {
            throw EpubZipError.invalidArchive("本地 EPUB 文件不存在")
        }
        let unpacked = unpackedDirURL(for: bookKey)
        let marker = unpacked.appendingPathComponent(".ready")
        if fm.fileExists(atPath: marker.path) {
            return unpacked
        }
        try await Task.detached(priority: .userInitiated) {
            try EpubZipExtractor.extract(epubURL: epubURL, to: unpacked)
            try Data("ok".utf8).write(to: marker, options: .atomic)
        }.value
        refreshStats()
        return unpacked
    }

    func clearEpub(bookKey: String) {
        let dir = bookDir(for: bookKey)
        if fm.fileExists(atPath: dir.path) {
            try? fm.removeItem(at: dir)
        }
        cachedSizeByBook.removeValue(forKey: bookKey)
        refreshStats()
    }

    func clearAllEpubs() {
        if let children = try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil) {
            for child in children {
                try? fm.removeItem(at: child)
            }
        }
        cachedSizeByBook = [:]
        totalEpubBytes = 0
    }

    func refreshStats(for books: [Book] = []) {
        var total: Int64 = 0
        if let children = try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil) {
            for child in children {
                total += Self.directorySize(url: child)
            }
        }
        totalEpubBytes = total
        if !books.isEmpty {
            var map: [String: Int64] = [:]
            for b in books where b.isEpub {
                let sz = Self.directorySize(url: bookDir(for: b.bookKey))
                if sz > 0 { map[b.bookKey] = sz }
            }
            cachedSizeByBook = map
        }
    }

    private nonisolated static func directorySize(url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var sum: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            sum += Int64(vals.fileSize ?? 0)
        }
        return sum
    }
}
