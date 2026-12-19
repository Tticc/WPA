import Foundation

/// Owned by the runner, not a transient SwiftUI view. IDs are random, immutable and memory-only.
@MainActor final class ZLibraryAgentBridge: AgentBookProvider {
    private let service: ZLibraryWebService
    private let settings: ReaderSettings
    private struct Entry {
        let sessionID, source, server: String
        let item: ZLibraryBookItem
        let result: AgentBookResult
    }
    private var entries: [Entry] = []

    init(service: ZLibraryWebService, settings: ReaderSettings) {
        self.service = service
        self.settings = settings
    }

    func search(_ request: AgentBookQuery, sessionID: String) async throws -> [AgentBookResult] {
        let source = settings.normalizedZLibraryURL, server = settings.normalizedBaseURL
        let items: [ZLibraryBookItem]
        do {
            try Task.checkCancellation()
            items = try await service.agentSearch(query: request.query, zLibraryBaseURL: source)
        } catch let error as ZLibraryServiceError { throw AgentBookError(error.localizedDescription) }
        try Task.checkCancellation()
        let known = Set(LocalStore.shared.loadBooksSnapshot().map(\.bookKey))
        let sorted = items.sorted { rank($0, request) < rank($1, request) }
        let page = sorted.prefix(request.limit).map { item in
            let result = AgentBookResult(
                resultId: UUID().uuidString, title: clean(item.title, 120), author: clean(item.author, 80),
                publisher: clean(item.publisher, 64), year: clean(item.year, 12), language: clean(item.language, 32),
                format: clean(item.normalizedExtension, 16), size: clean(item.fileSize, 24),
                importable: item.isDirectlyImportable && validDetail(item, source: source),
                alreadyInBookshelf: known.contains(item.expectedBookKey)
            )
            return Entry(sessionID: sessionID, source: source, server: server, item: item, result: result)
        }
        entries = Array((entries + page).suffix(100))
        return page.map(\.result)
    }

    func preview(id: String, sessionID: String) throws -> String {
        let r = try resolve(id, sessionID).result
        let edition = [r.author, r.publisher, r.year, r.language].filter { !$0.isEmpty }.joined(separator: " · ")
        return "《\(r.title)》\n\(edition)\n格式：\(r.format.isEmpty ? "未知（仅限 EPUB/TXT）" : r.format)　大小：\(r.size.isEmpty ? "未知" : r.size)"
    }

    func download(id: String, sessionID: String) async throws -> AgentBookImportResult {
        let entry = try resolve(id, sessionID)
        try await checkShelf(entry)
        do {
            let response = try await service.agentDownload(
                item: entry.item, zLibraryBaseURL: entry.source, serverBaseURL: entry.server
            ) { [self] in
                // The user may have imported this edition while solving a web challenge.
                try await checkShelf(entry)
            }
            guard response.ok, response.bookKey == entry.item.expectedBookKey else {
                throw AgentBookError("无法确认入库结果，请先刷新书架检查。")
            }
            return AgentBookImportResult(title: entry.result.title, format: entry.result.format,
                                         chapters: response.cacheCount, totalChars: response.totalChars)
        } catch let error as ZLibraryServiceError { throw AgentBookError(error.localizedDescription) }
    }

    private func resolve(_ id: String, _ sessionID: String) throws -> Entry {
        guard let entry = entries.first(where: { $0.sessionID == sessionID && $0.result.resultId == id }),
              entry.source == settings.normalizedZLibraryURL, entry.server == settings.normalizedBaseURL else {
            throw AgentBookError.expired
        }
        guard entry.result.importable else { throw AgentBookError("此版本的书籍链接无效或格式不支持，仅限 EPUB/TXT。") }
        return entry
    }

    private func checkShelf(_ entry: Entry) async throws {
        try Task.checkCancellation()
        let books: [Book]
        do { books = try await APIClient.shared.fetchBooks(baseURL: entry.server) }
        catch {
            try Task.checkCancellation()
            throw AgentBookError("无法查询私人书架，为防止覆盖已停止导入。请检查 VPS 连接。")
        }
        try Task.checkCancellation()
        _ = try resolve(entry.result.resultId, entry.sessionID)
        if books.contains(where: { $0.bookKey == entry.item.expectedBookKey }) {
            throw AgentBookError("《\(entry.result.title)》已在书架中，未重复导入。")
        }
    }

    private func validDetail(_ item: ZLibraryBookItem, source: String) -> Bool {
        guard !item.expectedBookKey.isEmpty, item.bookId.count <= 128,
              let base = URL(string: source), let detail = URL(string: item.detailURL),
              let scheme = detail.scheme?.lowercased(), ["http", "https"].contains(scheme),
              scheme == base.scheme?.lowercased(), let host = detail.host?.lowercased(),
              host == base.host?.lowercased(), detail.port == base.port,
              detail.user == nil, detail.password == nil else { return false }
        let path = detail.standardized.pathComponents
        return path.count >= 3 && path[1] == "book" && path[2] == item.bookId
    }

    private func rank(_ item: ZLibraryBookItem, _ request: AgentBookQuery) -> (Int, Int, Int) {
        func language(_ value: String) -> String {
            switch value.lowercased() {
            case "zh", "zh-cn", "中文", "汉语", "chinese": return "中文"
            case "en", "英文", "英语", "english": return "英文"
            default: return value.lowercased()
            }
        }
        let languageMatch = request.language.isEmpty || language(item.language).contains(language(request.language))
        let formatMatch = request.format.isEmpty || item.normalizedExtension == request.format
        return (formatMatch ? 0 : 1, languageMatch ? 0 : 1, item.importPriority)
    }

    private func clean(_ text: String, _ limit: Int) -> String {
        let line = text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
        return String(line.trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}
