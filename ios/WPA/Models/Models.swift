import Foundation
import SwiftUI
import UIKit

// MARK: - 书架与章节模型

struct Book: Identifiable, Codable, Hashable {
    let bookKey: String
    var bookTitle: String
    var siteName: String
    var chapterTitle: String
    var chapterUrl: String
    var catalogUrl: String
    var pinned: Int
    var updatedAt: Int
    var cacheCount: Int
    var totalChars: Int
    var hasCache: Int
    var latestCachedUrl: String
    var isComplete: Int
    var bookFormat: String = "text"
    var epubSize: Int = 0
    var epubChapterCount: Int = 0
    var createdAt: Int = 0
    var author: String = ""
    var publishedYear: String = ""
    var category: String = ""
    var categorySource: String = ""
    var rawSubjects: String = ""
    var description: String = ""
    var wordCount: Int = 0
    var readFinished: Int = 0
    var readSeconds: Int = 0
    var startedAt: Int = 0
    var finishedAt: Int = 0
    var chapterIndex: Int = 0
    var epubProgress: EpubProgress? = nil

    var id: String { bookKey }
    var isPinned: Bool { pinned != 0 }
    var isFinished: Bool { isComplete != 0 }
    var isReadFinished: Bool { readFinished != 0 }
    var isEpub: Bool { bookFormat.lowercased() == "epub" }

    var effectiveWordCount: Int {
        if wordCount > 0 { return wordCount }
        return max(0, totalChars)
    }

    var effectiveCategory: String {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未分类" : trimmed
    }

    var isUnclassified: Bool {
        category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 归一化阅读进度比例（0...1），手动标记已读完时固定为 1.0。
    var readingProgressRatio: Double {
        if isReadFinished { return 1.0 }
        if isEpub {
            let total = max(0, epubChapterCount > 0 ? epubChapterCount : cacheCount)
            guard let prog = epubProgress else { return 0.0 }
            guard total > 0 else { return prog.scrollRatio > 0 ? max(0.01, prog.scrollRatio) : 0.0 }
            let raw = (Double(min(prog.spineIndex, total - 1)) + min(max(prog.scrollRatio, 0), 1)) / Double(total)
            return min(max(raw, 0.0), 0.999)
        } else {
            let total = max(0, cacheCount)
            guard total > 0, chapterIndex > 0 else { return 0.0 }
            return min(max(Double(chapterIndex) / Double(total), 0.0), 0.999)
        }
    }

    var formattedEpubSize: String {
        guard epubSize > 0 else { return "" }
        let mb = Double(epubSize) / (1024.0 * 1024.0)
        if mb < 0.1 {
            return "\(max(1, epubSize / 1024)) KB"
        }
        return String(format: "%.1f MB", mb)
    }

    var formattedWords: String {
        let wc = effectiveWordCount
        let wan = Double(wc) / 10000.0
        if wc <= 0 { return "未知字数" }
        if wan < 0.1 { return "\(wc) 字" }
        return String(format: "%.1f 万字", wan)
    }

    /// 用于「更新」标签页的日期展示（优先入库时间，无则回退更新时间）。
    var uploadOrPublishedText: String {
        let ts = createdAt > 0 ? createdAt : updatedAt
        if ts > 0 {
            let df = DateFormatter()
            let cal = Calendar.current
            let date = Date(timeIntervalSince1970: TimeInterval(ts))
            if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
                df.dateFormat = "M月d日上传"
            } else {
                df.dateFormat = "yyyy年M月上传"
            }
            return df.string(from: date)
        }
        if !publishedYear.isEmpty {
            return "\(publishedYear)年出版"
        }
        return ""
    }

    var relativeUpdatedText: String {
        guard updatedAt > 0 else { return "" }
        let diff = max(0, Int(Date().timeIntervalSince1970) - updatedAt)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        if diff < 86400 * 30 { return "\(diff / 86400) 天前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd"
        return df.string(from: Date(timeIntervalSince1970: TimeInterval(updatedAt)))
    }

    enum CodingKeys: String, CodingKey {
        case bookKey = "book_key"
        case bookTitle = "book_title"
        case siteName = "site_name"
        case chapterTitle = "chapter_title"
        case chapterUrl = "chapter_url"
        case catalogUrl = "catalog_url"
        case pinned
        case updatedAt = "updated_at"
        case cacheCount = "cache_count"
        case totalChars = "total_chars"
        case hasCache = "has_cache"
        case latestCachedUrl = "latest_cached_url"
        case isComplete = "is_complete"
        case bookFormat = "book_format"
        case epubSize = "epub_size"
        case epubChapterCount = "epub_chapter_count"
        case createdAt = "created_at"
        case author
        case publishedYear = "published_year"
        case category
        case categorySource = "category_source"
        case rawSubjects = "raw_subjects"
        case description
        case wordCount = "word_count"
        case readFinished = "read_finished"
        case readSeconds = "read_seconds"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case chapterIndex = "chapter_index"
        case epubProgress = "epub_progress"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookKey = try c.decode(String.self, forKey: .bookKey)
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle) ?? "未命名书籍"
        siteName = try c.decodeIfPresent(String.self, forKey: .siteName) ?? ""
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        chapterUrl = try c.decodeIfPresent(String.self, forKey: .chapterUrl) ?? ""
        catalogUrl = try c.decodeIfPresent(String.self, forKey: .catalogUrl) ?? ""
        pinned = try c.decodeIfPresent(Int.self, forKey: .pinned) ?? 0
        updatedAt = try c.decodeIfPresent(Int.self, forKey: .updatedAt) ?? 0
        cacheCount = try c.decodeIfPresent(Int.self, forKey: .cacheCount) ?? 0
        totalChars = try c.decodeIfPresent(Int.self, forKey: .totalChars) ?? 0
        hasCache = try c.decodeIfPresent(Int.self, forKey: .hasCache) ?? 0
        latestCachedUrl = try c.decodeIfPresent(String.self, forKey: .latestCachedUrl) ?? ""
        isComplete = try c.decodeIfPresent(Int.self, forKey: .isComplete) ?? 0
        bookFormat = try c.decodeIfPresent(String.self, forKey: .bookFormat) ?? "text"
        epubSize = try c.decodeIfPresent(Int.self, forKey: .epubSize) ?? 0
        epubChapterCount = try c.decodeIfPresent(Int.self, forKey: .epubChapterCount) ?? 0
        createdAt = try c.decodeIfPresent(Int.self, forKey: .createdAt) ?? 0
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        publishedYear = try c.decodeIfPresent(String.self, forKey: .publishedYear) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        categorySource = try c.decodeIfPresent(String.self, forKey: .categorySource) ?? ""
        rawSubjects = try c.decodeIfPresent(String.self, forKey: .rawSubjects) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount) ?? 0
        readFinished = try c.decodeIfPresent(Int.self, forKey: .readFinished) ?? 0
        readSeconds = try c.decodeIfPresent(Int.self, forKey: .readSeconds) ?? 0
        startedAt = try c.decodeIfPresent(Int.self, forKey: .startedAt) ?? 0
        finishedAt = try c.decodeIfPresent(Int.self, forKey: .finishedAt) ?? 0
        chapterIndex = try c.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0
        epubProgress = try c.decodeIfPresent(EpubProgress.self, forKey: .epubProgress)
    }
}

struct BookMetaResponse: Codable {
    let ok: Bool
    let book: Book?
}

struct BooksResponse: Codable {
    let ok: Bool
    let books: [Book]
}

struct CachedChapterMeta: Identifiable, Codable, Hashable {
    let chapterUrl: String
    let bookKey: String
    let bookTitle: String
    let chapterTitle: String
    let cachedAt: Int
    let prevUrl: String
    let nextUrl: String
    let seq: Int
    let charCount: Int

    var id: String { chapterUrl }

    enum CodingKeys: String, CodingKey {
        case chapterUrl = "chapter_url"
        case bookKey = "book_key"
        case bookTitle = "book_title"
        case chapterTitle = "chapter_title"
        case cachedAt = "cached_at"
        case prevUrl = "prev_url"
        case nextUrl = "next_url"
        case seq
        case charCount = "char_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chapterUrl = try c.decode(String.self, forKey: .chapterUrl)
        bookKey = try c.decodeIfPresent(String.self, forKey: .bookKey) ?? ""
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle) ?? ""
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        cachedAt = try c.decodeIfPresent(Int.self, forKey: .cachedAt) ?? 0
        prevUrl = try c.decodeIfPresent(String.self, forKey: .prevUrl) ?? ""
        nextUrl = try c.decodeIfPresent(String.self, forKey: .nextUrl) ?? ""
        seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        charCount = try c.decodeIfPresent(Int.self, forKey: .charCount) ?? 0
    }
}

struct BookDetailResponse: Codable {
    let ok: Bool
    let book: Book
    let chapters: [CachedChapterMeta]
}

struct ChapterContent: Codable, Hashable {
    let ok: Bool
    let bookKey: String
    let bookTitle: String
    let chapterTitle: String
    let chapterUrl: String
    let paragraphs: [String]
    let prevCachedUrl: String
    let nextCachedUrl: String
    let tocPage: Int
    let tocHref: String
    let chapterIndex: Int
    let totalCached: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case bookKey = "book_key"
        case bookTitle = "book_title"
        case chapterTitle = "chapter_title"
        case chapterUrl = "chapter_url"
        case paragraphs
        case prevCachedUrl = "prev_cached_url"
        case nextCachedUrl = "next_cached_url"
        case tocPage = "toc_page"
        case tocHref = "toc_href"
        case chapterIndex = "chapter_index"
        case totalCached = "total_cached"
    }

    init(
        ok: Bool = true,
        bookKey: String,
        bookTitle: String,
        chapterTitle: String,
        chapterUrl: String,
        paragraphs: [String],
        prevCachedUrl: String,
        nextCachedUrl: String,
        tocPage: Int = 1,
        tocHref: String = "",
        chapterIndex: Int = 1,
        totalCached: Int = 1
    ) {
        self.ok = ok
        self.bookKey = bookKey
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.chapterUrl = chapterUrl
        self.paragraphs = paragraphs
        self.prevCachedUrl = prevCachedUrl
        self.nextCachedUrl = nextCachedUrl
        self.tocPage = tocPage
        self.tocHref = tocHref
        self.chapterIndex = chapterIndex
        self.totalCached = totalCached
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        bookKey = try c.decodeIfPresent(String.self, forKey: .bookKey) ?? ""
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle) ?? ""
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        chapterUrl = try c.decode(String.self, forKey: .chapterUrl)
        paragraphs = try c.decodeIfPresent([String].self, forKey: .paragraphs) ?? []
        prevCachedUrl = try c.decodeIfPresent(String.self, forKey: .prevCachedUrl) ?? ""
        nextCachedUrl = try c.decodeIfPresent(String.self, forKey: .nextCachedUrl) ?? ""
        tocPage = try c.decodeIfPresent(Int.self, forKey: .tocPage) ?? 1
        tocHref = try c.decodeIfPresent(String.self, forKey: .tocHref) ?? ""
        chapterIndex = try c.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 1
        totalCached = try c.decodeIfPresent(Int.self, forKey: .totalCached) ?? 1
    }
}

struct BatchCacheResponse: Codable {
    let ok: Bool
    let count: Int
    let chapters: [ChapterContent]
}

struct ReadTargetResponse: Codable {
    let ok: Bool
    let mode: String
    let url: String
    let bookKey: String

    enum CodingKeys: String, CodingKey {
        case ok, mode, url
        case bookKey = "book_key"
    }
}

struct PendingProgress: Codable, Hashable {
    let bookKey: String
    let chapterTitle: String
    let chapterUrl: String
    let updatedAt: TimeInterval
}

// MARK: - 四六级背单词模型

struct VocabStats: Codable, Hashable {
    let totalWords: Int
    let learnedCount: Int
    let masteredCount: Int
    let unlearnedCount: Int
    let maxSeq: Int
    let scheduleEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case totalWords = "total_words"
        case learnedCount = "learned_count"
        case masteredCount = "mastered_count"
        case unlearnedCount = "unlearned_count"
        case maxSeq = "max_seq"
        case scheduleEnabled = "schedule_enabled"
    }
}

struct VocabMeaning: Codable, Hashable, Sendable {
    let pos: String
    let cn: String
}

struct VocabWord: Identifiable, Codable, Hashable {
    let id: Int
    let word: String
    let level: String
    let phonetic: String
    let usphone: String
    let ukphone: String
    let summary: String
    let exampleEn: String
    let exampleZh: String
    let learnSeq: Int?
    let pushedAt: Int?
    let reviewCount: Int
    let lastReviewedAt: Int?
    let mastered: Int
    let meanings: [VocabMeaning]

    var isMastered: Bool { mastered != 0 }

    var displayPhonetic: String {
        if !usphone.isEmpty { return "美 /\(usphone)/" }
        if !ukphone.isEmpty { return "英 /\(ukphone)/" }
        if !phonetic.isEmpty { return phonetic }
        return ""
    }

    enum CodingKeys: String, CodingKey {
        case id, word, level, phonetic, usphone, ukphone, summary
        case exampleEn = "example_en"
        case exampleZh = "example_zh"
        case learnSeq = "learn_seq"
        case pushedAt = "pushed_at"
        case reviewCount = "review_count"
        case lastReviewedAt = "last_reviewed_at"
        case mastered, meanings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        word = try c.decode(String.self, forKey: .word)
        level = try c.decodeIfPresent(String.self, forKey: .level) ?? ""
        phonetic = try c.decodeIfPresent(String.self, forKey: .phonetic) ?? ""
        usphone = try c.decodeIfPresent(String.self, forKey: .usphone) ?? ""
        ukphone = try c.decodeIfPresent(String.self, forKey: .ukphone) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        exampleEn = try c.decodeIfPresent(String.self, forKey: .exampleEn) ?? ""
        exampleZh = try c.decodeIfPresent(String.self, forKey: .exampleZh) ?? ""
        learnSeq = try c.decodeIfPresent(Int.self, forKey: .learnSeq)
        pushedAt = try c.decodeIfPresent(Int.self, forKey: .pushedAt)
        reviewCount = try c.decodeIfPresent(Int.self, forKey: .reviewCount) ?? 0
        lastReviewedAt = try c.decodeIfPresent(Int.self, forKey: .lastReviewedAt)
        mastered = try c.decodeIfPresent(Int.self, forKey: .mastered) ?? 0
        meanings = try c.decodeIfPresent([VocabMeaning].self, forKey: .meanings) ?? []
    }
}

struct VocabListData: Codable {
    let items: [VocabWord]
    let total: Int
    let page: Int
    let pageSize: Int
    let totalPages: Int
    let desc: Bool

    enum CodingKeys: String, CodingKey {
        case items, total, page
        case pageSize = "page_size"
        case totalPages = "total_pages"
        case desc
    }
}

struct VocabListResponse: Codable {
    let ok: Bool
    let listData: VocabListData
    let stats: VocabStats
    let latestWord: VocabWord?

    enum CodingKeys: String, CodingKey {
        case ok
        case listData = "list_data"
        case stats
        case latestWord = "latest_word"
    }
}

struct VocabActionResponse: Codable {
    let ok: Bool
    let word: VocabWord?
    let newWord: VocabWord?
    let stats: VocabStats?

    enum CodingKeys: String, CodingKey {
        case ok, word, stats
        case newWord = "new_word"
    }
}

struct BarkConfigResponse: Codable {
    let ok: Bool
    let configured: Bool
    let enabled: Bool
    let active: Bool
    let barkServer: String
    let barkKeyMasked: String
    let defaultGroup: String

    enum CodingKeys: String, CodingKey {
        case ok, configured, enabled, active
        case barkServer = "bark_server"
        case barkKeyMasked = "bark_key_masked"
        case defaultGroup = "default_group"
    }
}

struct BarkActionResponse: Codable {
    let ok: Bool
    let code: Int?
    let message: String?
    let error: String?
}

// MARK: - 阅读器样式与听书枚举

enum ReaderTheme: String, CaseIterable, Identifiable {
    case parchment
    case green
    case white
    case oledBlack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .parchment: return "羊皮纸"
        case .green: return "豆沙绿"
        case .white: return "纯净白"
        case .oledBlack: return "OLED 黑"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .parchment: return Color(red: 0.965, green: 0.945, blue: 0.906)
        case .green: return Color(red: 0.890, green: 0.929, blue: 0.804)
        case .white: return Color.white
        case .oledBlack: return Color.black
        }
    }

    var textColor: Color {
        switch self {
        case .parchment: return Color(red: 0.19, green: 0.15, blue: 0.11)
        case .green: return Color(red: 0.14, green: 0.20, blue: 0.14)
        case .white: return Color(red: 0.12, green: 0.12, blue: 0.13)
        case .oledBlack: return Color(red: 0.78, green: 0.78, blue: 0.80)
        }
    }

    var secondaryTextColor: Color {
        switch self {
        case .oledBlack: return Color(white: 0.52)
        default: return Color(white: 0.45)
        }
    }

    var barBackgroundColor: Color {
        switch self {
        case .parchment: return Color(red: 0.935, green: 0.906, blue: 0.855)
        case .green: return Color(red: 0.84, green: 0.89, blue: 0.75)
        case .white: return Color(white: 0.96)
        case .oledBlack: return Color(white: 0.08)
        }
    }

    var colorScheme: ColorScheme {
        self == .oledBlack ? .dark : .light
    }
}

enum ReaderFontFamily: String, CaseIterable, Identifiable {
    case system
    case serif
    case kai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "黑体"
        case .serif: return "宋体"
        case .kai: return "楷体"
        }
    }

    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .system:
            return .system(size: size, weight: weight, design: .default)
        case .serif:
            return .system(size: size, weight: weight, design: .serif)
        case .kai:
            return .custom("STKaitiSC-Regular", size: size)
        }
    }

    func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        switch self {
        case .system:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .serif:
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: desc, size: size)
            }
            return UIFont(name: "STSongti-SC-Regular", size: size) ?? base
        case .kai:
            if let kai = UIFont(name: "STKaitiSC-Regular", size: size) {
                return kai
            }
            return UIFont.systemFont(ofSize: size, weight: weight)
        }
    }
}

enum SleepTimerOption: Int, CaseIterable, Identifiable {
    case off = 0
    case finishChapter = -1
    case min15 = 15
    case min30 = 30
    case min60 = 60

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .finishChapter: return "本章末"
        case .min15: return "15分"
        case .min30: return "30分"
        case .min60: return "60分"
        }
    }
}
