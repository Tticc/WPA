import Foundation

enum BookshelfTab: String, CaseIterable, Identifiable {
    case `default`
    case updated
    case progress
    case title
    case category
    case wordCount

    var id: String { rawValue }

    var label: String {
        switch self {
        case .default: return "默认"
        case .updated: return "更新"
        case .progress: return "进度"
        case .title: return "书名"
        case .category: return "分类"
        case .wordCount: return "字数"
        }
    }
}

struct BookshelfSection: Identifiable, Hashable {
    let id: String
    let title: String
    let books: [Book]
}

struct BookshelfGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let books: [Book]

    var countText: String { "\(books.count)本书" }
    var coverBooks: [Book] { Array(books.prefix(3)) }
}

enum BookshelfGrouper {
    static let unclassifiedCategory = "未分类"

    /// 17 个固定题材分类（微信读书 14 类 + 科幻奇幻 / 悬疑推理 / 传记回忆）。
    static let presetCategories: [String] = [
        "文学", "精品小说", "科幻奇幻", "悬疑推理",
        "历史", "社会文化", "心理", "哲学宗教",
        "经济理财", "计算机", "科学技术", "艺术",
        "个人成长", "教育学习", "政治军事", "传记回忆",
        "生活百科"
    ]

    // MARK: - 离线完整度（单点事实）

    static func isFullyOffline(
        _ book: Book,
        localChapterCount: Int,
        hasLocalEpub: Bool
    ) -> Bool {
        book.isEpub
            ? hasLocalEpub
            : (book.cacheCount > 0 && localChapterCount >= book.cacheCount)
    }

    // MARK: - 默认（保持置顶 + 最近阅读顺序）

    static func defaultBooks(_ books: [Book]) -> [Book] {
        books.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    // MARK: - 更新（按入库/出版时间分段：三个月内 / YYYY年）

    static func updatedSections(_ books: [Book], now: Date = Date()) -> [BookshelfSection] {
        let cal = Calendar.current
        let threeMonthsAgo = now.timeIntervalSince1970 - 90.0 * 86400.0
        var recent: [Book] = []
        var byYear: [Int: [Book]] = [:]
        var unknown: [Book] = []

        let sorted = books.sorted { lhs, rhs in
            let lts = lhs.createdAt > 0 ? lhs.createdAt : lhs.updatedAt
            let rts = rhs.createdAt > 0 ? rhs.createdAt : rhs.updatedAt
            if lts != rts { return lts > rts }
            return lhs.bookTitle < rhs.bookTitle
        }

        for book in sorted {
            let ts = book.createdAt > 0 ? book.createdAt : book.updatedAt
            if ts > 0 {
                if Double(ts) >= threeMonthsAgo {
                    recent.append(book)
                } else {
                    let year = cal.component(.year, from: Date(timeIntervalSince1970: TimeInterval(ts)))
                    byYear[year, default: []].append(book)
                }
            } else if let yr = Int(book.publishedYear), yr > 1000 {
                byYear[yr, default: []].append(book)
            } else {
                unknown.append(book)
            }
        }

        var sections: [BookshelfSection] = []
        if !recent.isEmpty {
            sections.append(BookshelfSection(id: "recent", title: "三个月内", books: recent))
        }
        for year in byYear.keys.sorted(by: >) {
            sections.append(BookshelfSection(id: "y_\(year)", title: "\(year)年", books: byYear[year] ?? []))
        }
        if !unknown.isEmpty {
            sections.append(BookshelfSection(id: "unknown_date", title: "更早", books: unknown))
        }
        return sections
    }

    // MARK: - 进度（0% / >0~10% / 10~85% / >=85% / 已读完）

    enum ProgressBucket: Int, CaseIterable {
        case unread = 0
        case justStarted
        case reading
        case nearlyDone
        case finished

        var title: String {
            switch self {
            case .unread: return "尚未阅读"
            case .justStarted: return "刚刚阅读"
            case .reading: return "正在阅读"
            case .nearlyDone: return "即将读完"
            case .finished: return "已读完"
            }
        }
    }

    static func progressBucket(for book: Book, localProgressRatio: Double? = nil) -> ProgressBucket {
        if book.isReadFinished { return .finished }
        let ratio = max(book.readingProgressRatio, localProgressRatio ?? 0.0)
        if ratio >= 1.0 { return .finished }
        if ratio >= 0.85 { return .nearlyDone }
        if ratio >= 0.10 { return .reading }
        if ratio > 0.0 { return .justStarted }
        return .unread
    }

    static func progressGroups(_ books: [Book], ratioProvider: (Book) -> Double?) -> [BookshelfGroup] {
        var buckets: [ProgressBucket: [Book]] = [:]
        for book in books {
            let b = progressBucket(for: book, localProgressRatio: ratioProvider(book))
            buckets[b, default: []].append(book)
        }
        return ProgressBucket.allCases.compactMap { bucket in
            guard let list = buckets[bucket], !list.isEmpty else { return nil }
            let sorted = list.sorted { $0.updatedAt > $1.updatedAt }
            return BookshelfGroup(id: "prog_\(bucket.rawValue)", title: bucket.title, books: sorted)
        }
    }

    // MARK: - 书名（按拼音首字母分组：A-Z / #）

    static func pinyinInitial(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstChar = trimmed.first else { return "#" }
        let firstStr = String(firstChar)
        if let ascii = firstChar.asciiValue {
            if (65...90).contains(ascii) || (97...122).contains(ascii) {
                return firstStr.uppercased()
            }
            return "#"
        }
        let mutable = NSMutableString(string: firstStr) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ch = latin.first, let ascii = ch.asciiValue,
              (65...90).contains(ascii) || (97...122).contains(ascii) else {
            return "#"
        }
        return String(ch).uppercased()
    }

    static func titleGroups(_ books: [Book]) -> [BookshelfGroup] {
        var map: [String: [Book]] = [:]
        for book in books {
            let initial = pinyinInitial(for: book.bookTitle)
            map[initial, default: []].append(book)
        }
        let keys = map.keys.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs < rhs
        }
        return keys.compactMap { key in
            guard let list = map[key], !list.isEmpty else { return nil }
            let sorted = list.sorted {
                $0.bookTitle.localizedStandardCompare($1.bookTitle) == .orderedAscending
            }
            let firstTitle = sorted[0].bookTitle
            return BookshelfGroup(id: "title_\(key)", title: "\(key) \(firstTitle)", books: sorted)
        }
    }

    // MARK: - 分类（解析分类 / 手动分类优先，缺省分导入书籍或网页小说）

    static func categoryGroups(_ books: [Book]) -> [BookshelfGroup] {
        var map: [String: [Book]] = [:]
        for book in books {
            map[book.effectiveCategory, default: []].append(book)
        }
        return map.keys.sorted { lhs, rhs in
            if lhs == unclassifiedCategory { return false }
            if rhs == unclassifiedCategory { return true }
            let lc = map[lhs]?.count ?? 0
            let rc = map[rhs]?.count ?? 0
            if lc != rc { return lc > rc }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }.compactMap { cat in
            guard let list = map[cat], !list.isEmpty else { return nil }
            let sorted = list.sorted { $0.updatedAt > $1.updatedAt }
            return BookshelfGroup(id: "cat_\(cat)", title: cat, books: sorted)
        }
    }

    // MARK: - 字数（3-5 万字 ~ 100 万字以上 + 兜底未知字数）

    enum WordCountBucket: Int, CaseIterable {
        case under3w = 0
        case w3to5
        case w5to10
        case w10to20
        case w20to30
        case w30to50
        case w50to100
        case over100w
        case unknown

        var title: String {
            switch self {
            case .under3w: return "3 万字以下"
            case .w3to5: return "3-5 万字"
            case .w5to10: return "5-10 万字"
            case .w10to20: return "10-20 万字"
            case .w20to30: return "20-30 万字"
            case .w30to50: return "30-50 万字"
            case .w50to100: return "50-100 万字"
            case .over100w: return "100 万字以上"
            case .unknown: return "未知字数"
            }
        }
    }

    static func wordCountBucket(for wordCount: Int) -> WordCountBucket {
        if wordCount <= 0 { return .unknown }
        if wordCount < 30_000 { return .under3w }
        if wordCount < 50_000 { return .w3to5 }
        if wordCount < 100_000 { return .w5to10 }
        if wordCount < 200_000 { return .w10to20 }
        if wordCount < 300_000 { return .w20to30 }
        if wordCount < 500_000 { return .w30to50 }
        if wordCount < 1_000_000 { return .w50to100 }
        return .over100w
    }

    static func wordCountGroups(_ books: [Book]) -> [BookshelfGroup] {
        var map: [WordCountBucket: [Book]] = [:]
        for book in books {
            let b = wordCountBucket(for: book.effectiveWordCount)
            map[b, default: []].append(book)
        }
        return WordCountBucket.allCases.compactMap { bucket in
            guard let list = map[bucket], !list.isEmpty else { return nil }
            let sorted = list.sorted { $0.effectiveWordCount < $1.effectiveWordCount }
            return BookshelfGroup(id: "wc_\(bucket.rawValue)", title: bucket.title, books: sorted)
        }
    }
}
