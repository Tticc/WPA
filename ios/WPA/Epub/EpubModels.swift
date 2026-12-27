import Foundation

struct EpubSpineItem: Codable, Hashable, Identifiable {
    let index: Int
    let href: String
    let title: String

    var id: String { "\(index)#\(href)" }
}

struct EpubTOCItem: Codable, Hashable, Identifiable {
    let title: String
    let href: String
    let fragment: String
    let level: Int

    var id: String { "\(level)|\(href)#\(fragment)|\(title)" }

    enum CodingKeys: String, CodingKey {
        case title
        case href
        case fragment
        case level
    }

    init(title: String, href: String, fragment: String = "", level: Int = 0) {
        self.title = title
        self.href = href
        self.fragment = fragment
        self.level = level
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        href = try c.decodeIfPresent(String.self, forKey: .href) ?? ""
        fragment = try c.decodeIfPresent(String.self, forKey: .fragment) ?? ""
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 0
    }
}

struct EpubMeta: Codable, Hashable {
    let title: String
    let author: String
    let spine: [EpubSpineItem]
    let toc: [EpubTOCItem]

    enum CodingKeys: String, CodingKey {
        case title
        case author
        case spine
        case toc
    }

    init(title: String, author: String = "", spine: [EpubSpineItem], toc: [EpubTOCItem]) {
        self.title = title
        self.author = author
        self.spine = spine
        self.toc = toc
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        spine = try c.decodeIfPresent([EpubSpineItem].self, forKey: .spine) ?? []
        toc = try c.decodeIfPresent([EpubTOCItem].self, forKey: .toc) ?? []
    }
}

struct EpubMetaResponse: Codable {
    let ok: Bool
    let meta: EpubMeta?
    let error: String?
}

struct EpubProgress: Codable, Equatable, Hashable {
    let bookKey: String
    let spineIndex: Int
    let chapterHref: String
    let chapterTitle: String
    let scrollRatio: Double
    let updatedAt: TimeInterval

    enum CodingKeys: String, CodingKey {
        case bookKey = "book_key"
        case spineIndex = "spine_index"
        case chapterHref = "chapter_href"
        case chapterTitle = "chapter_title"
        case scrollRatio = "scroll_ratio"
        case updatedAt = "updated_at"
    }

    init(
        bookKey: String,
        spineIndex: Int,
        chapterHref: String,
        chapterTitle: String,
        scrollRatio: Double,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.bookKey = bookKey
        self.spineIndex = max(0, spineIndex)
        self.chapterHref = chapterHref
        self.chapterTitle = chapterTitle
        self.scrollRatio = min(max(scrollRatio, 0), 1)
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookKey = try c.decodeIfPresent(String.self, forKey: .bookKey) ?? ""
        spineIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .spineIndex) ?? 0)
        chapterHref = try c.decodeIfPresent(String.self, forKey: .chapterHref) ?? ""
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        scrollRatio = min(max(try c.decodeIfPresent(Double.self, forKey: .scrollRatio) ?? 0, 0), 1)
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
    }
}

struct EpubProgressResponse: Codable {
    let ok: Bool
    let progress: EpubProgress?
}

struct EpubDisplayPrefs: Codable, Equatable {
    var convertToSimplified: Bool

    enum CodingKeys: String, CodingKey {
        case convertToSimplified = "convert_to_simplified"
    }

    init(convertToSimplified: Bool = false) {
        self.convertToSimplified = convertToSimplified
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        convertToSimplified = try c.decodeIfPresent(Bool.self, forKey: .convertToSimplified) ?? false
    }
}
