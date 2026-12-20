// Use the real runner, tools and host bridge. Only the iOS and server boundaries are fakes.
@MainActor final class ReaderSettings {
    var normalizedZLibraryURL = "https://books.example"
    var normalizedBaseURL = "https://private.example"
}
struct Book { let bookKey: String }
@MainActor final class LocalStore {
    static let shared = LocalStore()
    func loadBooksSnapshot() -> [Book] { [Book(bookKey: "zlib::2")] }
}
@MainActor final class APIClient {
    static let shared = APIClient()
    var existing = false
    var offline = false
    func fetchBooks(baseURL: String) async throws -> [Book] {
        precondition(baseURL == "https://private.example")
        if offline { throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: baseURL]) }
        return existing ? [Book(bookKey: "zlib::2")] : []
    }
}

@MainActor final class ZLibraryWebService {
    var downloads = 0, uploads = 0, searches = 0
    var concurrentImport = false, cancelVerification = false
    func agentSearch(query: String, zLibraryBaseURL: String) async throws -> [ZLibraryBookItem] {
        searches += 1
        if cancelVerification { throw ZLibraryServiceError.verificationCancelled }
        return (1...25).map { index in
            let host = index == 4 ? "https://other.example" : zLibraryBaseURL
            return ZLibraryBookItem(bookId: String(index), title: "测试\(index)", author: "作者",
                                    publisher: "出版社", year: "2025", language: index == 2 ? "Chinese" : "English",
                                    fileExtension: index == 3 ? "PDF" : "EPUB", fileSize: "1 MB",
                                    detailURL: "\(host)/book/\(index)/secret")
        }
    }
    func agentDownload(item: ZLibraryBookItem, zLibraryBaseURL: String, serverBaseURL: String,
                       beforeUpload: @escaping @MainActor () async throws -> Void) async throws -> EbookImportResponse {
        downloads += 1
        precondition(item.bookId == "2")
        if concurrentImport { APIClient.shared.existing = true }
        try await beforeUpload()
        uploads += 1
        return try JSONDecoder().decode(EbookImportResponse.self, from: Data(
            #"{"ok":true,"book_key":"zlib::2","cache_count":9,"total_chars":1000}"#.utf8))
    }
}

@MainActor func checkBooks() async throws {
    let settings = ReaderSettings(), service = ZLibraryWebService()
    let source = URL(string: settings.normalizedZLibraryURL)!
    let links = ["links": [["href": "file:///dl/2", "ext": "EPUB"], ["href": "/dl/2", "ext": "TXT"]]]
    precondition(service.pickPreferredDownloadLink(from: links, baseURL: source, requiredFormat: "EPUB") == nil)
    let txt = service.pickPreferredDownloadLink(from: links, baseURL: source, requiredFormat: "TXT")
    precondition(txt?.url.absoluteString == "https://books.example/dl/2" && txt?.ext == "txt")
    let page = ["items": [["bookId": "2", "title": "测试", "detailURL": "/book/2/abc"],
                          ["bookId": "2", "title": "重复", "detailURL": "/book/2/abc"]]]
    let parsed = service.parseSearchItems(from: page, fallbackBase: source)
    precondition(parsed?.count == 1 && parsed?.first?.detailURL == "https://books.example/book/2/abc")
    // Verify three-state search classification distinguishes real vs. false empty results.
    let searchURL = URL(string: "https://books.example/s/%E4%B8%87%E5%8E%86")!
    let emptyBase: [String: Any] = [
        "readyState": "complete", "blocked": false, "isSearchPath": true, "hasSearchShell": true,
        "hasNoResultContainer": false, "noResults": false, "rawCardCount": 0, "rawBookLinkCount": 0,
        "bodyLength": 120, "items": [[String: Any]](),
    ]
    // Incomplete or non-empty states must keep waiting / return results.
    precondition(service.classifySearchState(nil, expectedURL: searchURL, statusCode: 200, emptyTicks: 20, noResultStreak: 5) == .waiting)
    let withResults = service.classifySearchState(page, expectedURL: searchURL, statusCode: 200, emptyTicks: 1, noResultStreak: 0)
    if case .results(let found) = withResults { precondition(found.count == 1) } else { fatalError("expected results") }
    // Blocked challenge takes precedence even on HTTP 403/503.
    var blockedState = emptyBase; blockedState["blocked"] = true
    precondition(service.classifySearchState(blockedState, expectedURL: searchURL, statusCode: 403, emptyTicks: 12, noResultStreak: 5) == .blocked)
    // Non-2xx non-blocked page becomes httpError instead of empty results.
    precondition(service.classifySearchState(emptyBase, expectedURL: searchURL, statusCode: 502, emptyTicks: 2, noResultStreak: 0) == .waiting)
    precondition(service.classifySearchState(emptyBase, expectedURL: searchURL, statusCode: 502, emptyTicks: 3, noResultStreak: 0) == .httpError)
    // Plain complete page without explicit noResults is unconfirmed (not confirmedEmpty).
    precondition(service.classifySearchState(emptyBase, expectedURL: searchURL, statusCode: 200, emptyTicks: 9, noResultStreak: 0) == .waiting)
    precondition(service.classifySearchState(emptyBase, expectedURL: searchURL, statusCode: 200, emptyTicks: 10, noResultStreak: 0) == .unconfirmed)
    // Confirmed empty requires search path, shell/container, no cards/links, body, and >=2 ticks.
    var noRes = emptyBase; noRes["noResults"] = true
    precondition(service.classifySearchState(noRes, expectedURL: searchURL, statusCode: 200, emptyTicks: 1, noResultStreak: 1) == .waiting)
    precondition(service.classifySearchState(noRes, expectedURL: searchURL, statusCode: 200, emptyTicks: 2, noResultStreak: 2) == .confirmedEmpty)
    // Dedicated no-result container also works even if search shell selector didn't match.
    var noResContainer = noRes; noResContainer["hasSearchShell"] = false; noResContainer["hasNoResultContainer"] = true
    precondition(service.classifySearchState(noResContainer, expectedURL: searchURL, statusCode: 200, emptyTicks: 2, noResultStreak: 2) == .confirmedEmpty)
    // Non-search path (e.g. redirect to home/login) must never confirm empty.
    var homeNoRes = noRes; homeNoRes["isSearchPath"] = false
    precondition(service.classifySearchState(homeNoRes, expectedURL: searchURL, statusCode: 200, emptyTicks: 5, noResultStreak: 5) == .waiting)
    precondition(service.classifySearchState(homeNoRes, expectedURL: searchURL, statusCode: 200, emptyTicks: 10, noResultStreak: 5) == .unconfirmed)
    // Presence of <z-bookcard> nodes blocks confirmedEmpty and extends waiting.
    var unhydrated = noRes; unhydrated["rawCardCount"] = 3
    precondition(service.classifySearchState(unhydrated, expectedURL: searchURL, statusCode: 200, emptyTicks: 11, noResultStreak: 5) == .waiting)
    precondition(service.classifySearchState(unhydrated, expectedURL: searchURL, statusCode: 200, emptyTicks: 12, noResultStreak: 5) == .unconfirmed)
    let bridge = ZLibraryAgentBridge(service: service, settings: settings)
    let runner = AgentRunner(bookProvider: bridge), config = AgentConfigStore(), store = AgentSessionStore()
    config.isTavilyReady = false
    config.config = try JSONDecoder().decode(AgentConfig.self, from: Data("{}".utf8))
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.registeredCount == 0)
    config.config.zLibrarySearchEnabled = true
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.map(\.name) == ["zlibrary_search"])
    config.config.zLibraryDownloadEnabled = true
    runner.syncTools(with: config)
    let context = AgentExecutionContext(sessionId: store.currentSession.id, turnIndex: 0)
    let search = AgentZLibrarySearchTool(provider: bridge), download = AgentZLibraryDownloadTool(provider: bridge)
    for text in [#"{"query":" "}"#, #"{"query":"a","limit":-1}"#, #"{"query":"a","url":"bad"}"#] {
        let invalid = try await search.execute(arguments: .parse(jsonString: text), context: context)
        precondition(invalid.isError && service.searches == 0)
    }
    func send(_ command: String) {
        precondition(runner.sendMessage("books:" + command, sessionStore: store, configStore: config))
    }
    send("search")
    try await waitUntil { !runner.isRunning }
    let text = store.currentSession.messages.last!.content
    precondition(!text.contains("secret") && !text.contains(".example"))
    guard case .array(let results) = AgentJSONValue.parse(jsonString: text)["results"] else { fatalError(text) }
    precondition(results.count == 10 && results[0]["title"] == .string("测试2"))
    precondition(results[0]["already_in_bookshelf"] == .bool(true))
    precondition(results.first { $0["title"] == .string("测试4") }?["importable"] == .bool(false))
    let id = results[0]["result_id"]!.stringValue!
    let args = AgentJSONValue.object(["result_id": .string(id)])
    let wrongSession = AgentExecutionContext(sessionId: "other", turnIndex: 1)
    let denied = try await download.execute(arguments: args, context: wrongSession)
    precondition(denied.isError && service.downloads == 0)
    let pdf = try await search.execute(arguments: .parse(jsonString: #"{"query":"a","format":"pdf","limit":1}"#), context: context)
    guard case .array(let rows) = AgentJSONValue.parse(jsonString: pdf.content)["results"] else { fatalError() }
    precondition(rows.count == 1 && rows[0]["importable"] == .bool(false))
    send(AgentJSONValue.object(["result_id": rows[0]["result_id"]!]).stringify())
    try await waitUntil { !runner.isRunning }
    send(AgentJSONValue.object(["result_id": .string(id), "url": .string("https://other.example")]).stringify())
    try await waitUntil { !runner.isRunning }
    precondition(service.downloads == 0)
    send(args.stringify())
    try await waitUntil { runner.pendingApproval != nil }
    let preview = runner.pendingApproval!.argumentsPreview
    precondition(preview.contains("测试2") && preview.contains("作者") && preview.contains("EPUB") && preview.contains("1 MB"))
    runner.resolveApproval(.deny)
    try await waitUntil { !runner.isRunning }
    precondition(service.downloads == 0)
    send(args.stringify())
    try await waitUntil { runner.pendingApproval != nil }
    runner.resolveApproval(.allowForSession)
    try await waitUntil { !runner.isRunning }
    let success = AgentJSONValue.parse(jsonString: store.currentSession.messages.last!.content)
    precondition(success["chapters"] == .int(9) && success["imported_to_bookshelf"] == .bool(true))
    service.concurrentImport = true
    send(args.stringify())
    try await waitUntil { !runner.isRunning }
    precondition(service.downloads == 2 && service.uploads == 1)
    send(args.stringify())
    try await waitUntil { !runner.isRunning }
    precondition(service.downloads == 2 && store.currentSession.messages.last!.content.contains("已在书架"))
    APIClient.shared.offline = true
    let failure = try await download.execute(arguments: args, context: context)
    precondition(failure.isError && !failure.content.contains("private.example") && service.downloads == 2)
    settings.normalizedBaseURL = "https://new.example"
    if case .success = download.preview(args, sessionID: context.sessionId) { fatalError("stale configuration") }
    settings.normalizedBaseURL = "https://private.example"
    let restarted = AgentZLibraryDownloadTool(provider: ZLibraryAgentBridge(service: service, settings: settings))
    if case .success = restarted.preview(args, sessionID: context.sessionId) { fatalError("persisted result ID") }
    for _ in 0..<5 {
        let full = try await search.execute(arguments: .parse(jsonString: #"{"query":"测试","limit":20}"#), context: context)
        precondition(AgentJSONValue.parse(jsonString: full.content)["count"] == .int(20))
    }
    if case .success = download.preview(args, sessionID: context.sessionId) { fatalError("evicted result ID") }
    service.cancelVerification = true
    let cancel = try await search.execute(arguments: .object(["query": .string("x")]), context: context)
    precondition(cancel.isError && cancel.content == ZLibraryServiceError.verificationCancelled.localizedDescription)
    config.config.zLibrarySearchEnabled = false
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.map(\.name) == ["zlibrary_download"])
    print("PASS book tools: settings, ranking, isolation, approvals, duplicate checks, safe errors")
}
try await checkBooks()
