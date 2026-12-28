import Foundation

struct ZLibraryBookItem: Identifiable, Hashable, Codable {
    let bookId: String
    let title: String
    let author: String
    let publisher: String
    let year: String
    let language: String
    let fileExtension: String
    let fileSize: String
    let detailURL: String

    var id: String {
        bookId.isEmpty ? detailURL : bookId
    }

    var normalizedExtension: String {
        let raw = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if raw.isEmpty { return "" }
        return raw.split(whereSeparator: { $0 == "," || $0 == " " }).first.map(String.init) ?? raw
    }

    var isDirectlyImportable: Bool {
        let ext = normalizedExtension
        return ext.isEmpty || ext == "EPUB" || ext == "TXT"
    }

    var importPriority: Int {
        switch normalizedExtension {
        case "EPUB":
            return 0
        case "TXT":
            return 1
        case "":
            return 2
        default:
            return 3
        }
    }

    var expectedBookKey: String {
        let trimmed = bookId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let sanitized = trimmed
            .replacingOccurrences(of: "[^A-Za-z0-9_.-]+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        guard !sanitized.isEmpty else { return "" }
        return "zlib::\(sanitized)"
    }
}

enum ZLibraryDownloadPhase: Equatable {
    case idle
    case fetchingDetail
    case downloading(progress: Double)
    case uploading(progress: Double)
    case done
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .fetchingDetail, .downloading, .uploading:
            return true
        case .idle, .done, .failed:
            return false
        }
    }
}

struct EbookImportResponse: Codable {
    let ok: Bool
    let bookKey: String
    let bookTitle: String
    let cacheCount: Int
    let totalChars: Int
    let bookFormat: String
    let error: String

    enum CodingKeys: String, CodingKey {
        case ok
        case bookKey = "book_key"
        case bookTitle = "book_title"
        case cacheCount = "cache_count"
        case totalChars = "total_chars"
        case bookFormat = "book_format"
        case error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        bookKey = try c.decodeIfPresent(String.self, forKey: .bookKey) ?? ""
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle) ?? ""
        cacheCount = try c.decodeIfPresent(Int.self, forKey: .cacheCount) ?? 0
        totalChars = try c.decodeIfPresent(Int.self, forKey: .totalChars) ?? 0
        bookFormat = try c.decodeIfPresent(String.self, forKey: .bookFormat) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}
