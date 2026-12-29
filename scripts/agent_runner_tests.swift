// Test doubles for the UI, storage and network boundaries. Run via test_agent_runner.py.
protocol ObservableObject {}
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
enum UIBackgroundTaskIdentifier { case invalid }
struct UIApplication {
    static let shared = UIApplication()
    func beginBackgroundTask(withName: String, expirationHandler: () -> Void) -> UIBackgroundTaskIdentifier { .invalid }
    func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) {}
}

@MainActor final class AgentSessionStore {
    var currentSession = AgentSession()
    var savedSessions: [String: AgentSession] = [:]
    var onTitleInvalidated: (@MainActor (String?) -> Void)?
    var saveFails = false
    func commitCompression(_ candidate: AgentSession) throws {
        if saveFails { throw URLError(.cannotWriteToFile) }
        currentSession = candidate
        savedSessions[candidate.id] = candidate
    }
    func deriveTitleIfNeeded(from text: String) {
        guard currentSession.titleSource == .default && currentSession.title == "新对话" else { return }
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return }
        currentSession.title = singleLine.count > 18 ? String(singleLine.prefix(18)) + "…" : singleLine
        currentSession.titleSource = .fallback
    }
    func renameSession(id: String, title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if id == currentSession.id {
            currentSession.title = cleaned
            currentSession.titleSource = .user
            savedSessions[id] = currentSession
        } else if var target = savedSessions[id] {
            target.title = cleaned
            target.titleSource = .user
            savedSessions[id] = target
        }
        onTitleInvalidated?(id)
    }
    @discardableResult
    func applyGeneratedTitle(_ rawTitle: String, for sessionId: String) -> Bool {
        let cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != "新对话" else { return false }
        if sessionId == currentSession.id {
            guard currentSession.titleSource == .default || currentSession.titleSource == .fallback else { return false }
            currentSession.title = cleaned
            currentSession.titleSource = .generated
            savedSessions[sessionId] = currentSession
            return true
        }
        guard var target = savedSessions[sessionId],
              target.titleSource == .default || target.titleSource == .fallback else { return false }
        target.title = cleaned
        target.titleSource = .generated
        savedSessions[sessionId] = target
        return true
    }
    func saveCurrentSession() {
        savedSessions[currentSession.id] = currentSession
    }
}

@MainActor final class AgentConfigStore {
    var config = AgentConfig()
    var hasValidConfiguration = true
    let currentAPIKey = ""
    var isTavilyReady = true
    let tavilyAPIKey = ""
}

struct AgentWebSearchTool: AgentTool {
    static let toolName = "test"
    let apiKey: String
    let definition = AgentToolDefinition(name: toolName, displayName: toolName, description: "",
                                         parametersSchema: .object([:]), effect: .mutating)
    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        AgentToolOutput(content: "ok")
    }
}

enum AgentFetchHTTP {
    @MainActor static var requests = 0
    @MainActor static func get(_ url: URL) async throws -> (Data, String) {
        requests += 1
        precondition(url.absoluteString == "https://example.org/read")
        return (Data("untrusted-page".utf8), "text/plain")
    }
}

enum AgentWebContent {
    static func extract(_ data: Data, mime: String) -> String? { String(data: data, encoding: .utf8) }
}

final class SystemAgentAlarmBackend: AgentAlarmBackend, @unchecked Sendable {
    static let shared = SystemAgentAlarmBackend()
    private let lock = NSLock()
    private var records: [AgentAlarmRecord] = []

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        records = []
    }

    func listAlarms() async throws -> [AgentAlarmRecord] {
        listSync()
    }

    func scheduleAlarm(_ request: AgentAlarmCreateRequest, now: Date) async throws -> AgentAlarmRecord {
        scheduleSync(request, now: now)
    }

    func cancelAlarm(id: UUID) async throws -> AgentAlarmRecord? {
        try cancelSync(id: id)
    }

    private func listSync() -> [AgentAlarmRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    private func scheduleSync(_ request: AgentAlarmCreateRequest, now: Date) -> AgentAlarmRecord {
        lock.lock()
        defer { lock.unlock() }
        let rec = AgentAlarmRecord(
            id: UUID(),
            label: request.label,
            schedule: request.schedule,
            stateText: "已调度",
            createdAt: now
        )
        records.append(rec)
        return rec
    }

    private func cancelSync(id: UUID) throws -> AgentAlarmRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = records.firstIndex(where: { $0.id == id }) else {
            throw AgentAlarmError.alarmNotFound(id)
        }
        return records.remove(at: idx)
    }
}

struct Delta { let contentDelta: String; let reasoningDelta = "" }
struct Reply {
    let content: String
    let toolCalls: [AgentToolCall]
    let reasoning = ""
    let modelUsed = "test"
    let usage: AgentTokenUsage? = nil
}

struct AgentLLMClient {
    @MainActor static var suspended: CheckedContinuation<Void, Never>?
    @MainActor static var summaryInputs: [String] = []
    @MainActor static var window = Int.max
    @MainActor static var failAt: Int?
    @MainActor static var titleHandler: (@MainActor ([AgentMessage], String, AgentConfig) async throws -> String)?
    static let digest = #"{"goal":["compact-result"],"constraints":[],"facts":["iOS 17.0"],"decisions":[],"completed":[],"pending":[]}"#

    @MainActor func completeAuxiliary(
        messages: [AgentMessage],
        systemPrompt: String,
        config: AgentConfig,
        apiKey: String,
        timeout: TimeInterval = 12,
        maxAttempts: Int = 1
    ) async throws -> Reply {
        guard let handler = Self.titleHandler else {
            return Reply(content: "", toolCalls: [])
        }
        let text = try await handler(messages, systemPrompt, config)
        return Reply(content: text, toolCalls: [])
    }

    @MainActor func complete(messages: [AgentMessage], systemPrompt: String, config: AgentConfig,
        apiKey: String, toolsSnapshot: AgentToolRegistrySnapshot,
        summaryBudget: AgentSummaryBudget? = nil,
        onDelta: @MainActor @Sendable (Delta) -> Void) async throws -> Reply {
        if systemPrompt.hasPrefix("仅总结历史") {
            guard let summaryBudget else { fatalError("missing summary budget") }
            try await summaryBudget.claim()
            precondition(!config.streamEnabled && toolsSnapshot.isEmpty && messages.count == 1)
            let history = messages[0].content
            Self.summaryInputs.append(history)
            if history.contains("摘要失败") || Self.summaryInputs.count == Self.failAt { throw URLError(.timedOut) }
            if AgentSession.estimateTokens(for: history) > Self.window {
                throw NSError(domain: "test", code: 400, userInfo: [NSLocalizedDescriptionKey: "maximum context length"])
            }
            if history.contains("拒答测试") { return Reply(content: "抱歉，我无法处理", toolCalls: []) }
            if history.contains("暂停摘要") { try await Task.sleep(for: .seconds(10)) }
            return Reply(content: Self.digest, toolCalls: [])
        }
        if let task = messages.last(where: { $0.role == .user })?.content, ["repeat", "limit"].contains(task) {
            let count = messages.filter { $0.role == .tool }.count
            if toolsSnapshot.isEmpty {
                precondition(systemPrompt.contains("禁止调用工具"))
                return Reply(content: "finished \(count)", toolCalls: [])
            }
            let args = task == "limit" ? "{\"step\":\(count)}"
                : (count == 0 ? #"{"a":1,"b":2}"# : #"{ "b":2, "a":1 }"#)
            var calls = [AgentToolCall(id: "call-\(count)", name: "test", arguments: args)]
            if task == "repeat" && count == 0 {
                calls.append(AgentToolCall(id: "same", name: "test", arguments: args))
                calls.append(AgentToolCall(id: "other", name: "test", arguments: #"{"a":2}"#))
            }
            return Reply(content: "", toolCalls: calls)
        }
        if messages.last?.content == "overflow" && !systemPrompt.contains("compact-result") {
            throw NSError(domain: "test", code: 400, userInfo: [NSLocalizedDescriptionKey: "maximum context length"])
        }
        if messages.last?.content == "after-compact" {
            precondition(systemPrompt.contains("compact-result"))
            precondition(!messages.contains { $0.content.hasPrefix("old-") })
        }
        if let last = messages.last, last.role == .tool, last.toolCallId == "books" {
            return Reply(content: last.content, toolCalls: [])
        }
        if let text = messages.last?.content, text.hasPrefix("books:") {
            let search = text == "books:search"
            let args = search ? #"{"query":"测试","language":"中文","format":"EPUB"}"# : String(text.dropFirst(6))
            return Reply(content: "", toolCalls: [AgentToolCall(id: "books", name: search ? "zlibrary_search" : "zlibrary_download", arguments: args)])
        }
        if messages.last?.role == .tool, messages.last?.toolCallId == "fetch" {
            precondition(toolsSnapshot.isEmpty && systemPrompt.contains("禁止调用工具"))
            if messages.last?.content.contains("untrusted-page") == true {
                if messages.first?.content == "block" {
                    return Reply(content: "", toolCalls: [AgentToolCall(name: "test", arguments: "{}")])
                }
                return Reply(content: "read", toolCalls: [])
            }
            return Reply(content: "denied", toolCalls: [])
        }
        if messages.last?.role == .tool, messages.last?.toolCallId == "alarm-list" {
            return Reply(content: messages.last?.content ?? "", toolCalls: [])
        }
        if messages.last?.role == .tool, messages.last?.toolCallId == "alarm-set" {
            return Reply(content: messages.last?.content ?? "", toolCalls: [])
        }
        if messages.last?.role == .tool, messages.last?.toolCallId == "alarm-cancel" {
            return Reply(content: messages.last?.content ?? "", toolCalls: [])
        }
        precondition(!messages.contains { $0.content.contains("untrusted-page") })
        if let content = messages.last?.content, content.hasPrefix("alarm-cancel:") {
            let id = String(content.dropFirst("alarm-cancel:".count))
            return Reply(content: "", toolCalls: [
                AgentToolCall(id: "alarm-cancel", name: "cancel_alarm", arguments: #"{"alarm_id":"\#(id)"}"#)
            ])
        }
        switch messages.last?.content {
        case "alarm-list":
            precondition(systemPrompt.contains("list_alarms") && systemPrompt.contains("after_minutes"))
            return Reply(content: "", toolCalls: [
                AgentToolCall(id: "alarm-list", name: "list_alarms", arguments: "{}")
            ])
        case "alarm-set":
            return Reply(content: "", toolCalls: [
                AgentToolCall(id: "alarm-set", name: "set_alarm", arguments: #"{"label":"喝水提醒","after_minutes":10}"#)
            ])
        case "fetch", "block":
            precondition(systemPrompt.contains("web_fetch(url)"))
            return Reply(content: "", toolCalls: [
                AgentToolCall(id: "fetch", name: "web_fetch", arguments: #"{"url":"https://example.org/read#top"}"#)
            ])
        case "delayed":
            onDelta(Delta(contentDelta: "old"))
            await withCheckedContinuation { Self.suspended = $0 }
            onDelta(Delta(contentDelta: "stale"))
            throw URLError(.cancelled)
        case "tools":
            return Reply(content: "", toolCalls: ["1", "2"].map {
                AgentToolCall(id: $0, name: AgentWebSearchTool.toolName, arguments: "{\"id\":\($0)}")
            })
        case "stream":
            onDelta(Delta(contentDelta: "partial"))
            try await Task.sleep(for: .seconds(10))
        case "error":
            throw URLError(.notConnectedToInternet)
        default: break
        }
        return Reply(content: "done", toolCalls: [])
    }
}

@MainActor func waitUntil(_ ready: () -> Bool) async throws {
    for _ in 0..<1000 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    fatalError("Runner timed out")
}

@MainActor func checkStop() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    _ = runner.sendMessage("tools", sessionStore: store, configStore: config)
    try await waitUntil { runner.pendingApproval?.id == "1" }
    _ = runner.sendMessage("later", sessionStore: store, configStore: config)
    runner.resolveApproval(.allowOnce)
    try await waitUntil { runner.pendingApproval?.id == "2" }
    runner.stop(sessionStore: store)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.compactMap(\.toolCallId) == ["1", "2"],
                 "Stopping during approval must close both tool calls")
    var window = AgentToolCallWindow()
    window.restoreSuccessfulCalls(from: store.currentSession.messages)
    window.beginBatch()
    precondition(window.isDuplicate("test", arguments: .parse(jsonString: #"{"id":1}"#)))
    precondition(!window.isDuplicate("test", arguments: .parse(jsonString: #"{"id":2}"#)))
    let saved = try JSONEncoder().encode(store.currentSession)
    store.currentSession = AgentSession()
    runner.bindSession(store.currentSession.id)
    precondition(!store.currentSession.canResume)
    let fresh = AgentRunner()
    store.currentSession = try JSONDecoder().decode(AgentSession.self, from: saved)
    precondition(store.currentSession.canResume && store.currentSession.queuedMessages.count == 1)
    store.currentSession.queuedMessages[0].content = "updated"
    fresh.continueLastTurn(sessionStore: store, configStore: config)
    precondition(store.currentSession.queuedMessages.count == 1)
    try await waitUntil { !fresh.isRunning }
    precondition(store.currentSession.messages.map(\.content) == ["tools", "", "ok", "已取消", "done", "updated", "done"])
    precondition(!store.currentSession.canResume && store.currentSession.queuedMessages.isEmpty)
    store.currentSession = try JSONDecoder().decode(AgentSession.self, from: saved)
    fresh.retryLastTurn(sessionStore: store, configStore: config)
    try await waitUntil { fresh.pendingApproval?.id == "1" }
    precondition(!store.currentSession.canResume && store.currentSession.messages.count == 1)
    fresh.stop(sessionStore: store)
    try await waitUntil { !fresh.isRunning }
    print("PASS stop during tool approval, resume after reload and separate retry")
}

try await checkStop()

@MainActor func checkResume() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    func send(_ text: String) {
        precondition(runner.sendMessage(text, sessionStore: store, configStore: config))
    }
    func stopStream() async throws {
        send("stream")
        try await waitUntil { runner.streamingContent == "partial" }
        send("B")
        runner.stop(sessionStore: store)
        try await waitUntil { !runner.isRunning }
        precondition(store.currentSession.canResume)
    }
    store.currentSession.queuedMessages = [AgentQueuedMessage(content: "manual")]
    try await stopStream()
    let original = store.currentSession
    runner.bindSession(AgentSession().id)
    store.currentSession = original
    runner.continueLastTurn(sessionStore: store, configStore: config)
    send("C")
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.map(\.content) == ["stream", "partialdone", "B\n\nC", "done"])
    precondition(store.currentSession.queuedMessages.map(\.content) == ["manual"])
    try await stopStream()
    send("new")
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.suffix(2).map(\.content) == ["new", "done"])
    precondition(!store.currentSession.canResume && store.currentSession.queuedMessages.count == 2)

    store.currentSession = AgentSession()
    send("delayed")
    try await waitUntil { AgentLLMClient.suspended != nil }
    send("waiting")
    runner.stop(sessionStore: store)
    send("direct")
    AgentLLMClient.suspended?.resume()
    AgentLLMClient.suspended = nil
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.map(\.content) == ["delayed", "old", "direct", "done"])
    precondition(store.currentSession.queuedMessages.map(\.content) == ["waiting"])
    store.currentSession = AgentSession()
    send("first")
    runner.stop(sessionStore: store)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.canResume)
    runner.continueLastTurn(sessionStore: store, configStore: config)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.map(\.content) == ["first", "done"])
    print("PASS resume partial and pre-output turns, queue ordering and direct send during stop")
}

try await checkResume()

@MainActor func checkLoopLimits() async throws {
    precondition(AgentConfig().maxLoopTurns == 8)
    for (task, limit, count) in [("limit", 1, 0), ("limit", 2, 1), ("limit", 8, 7), ("repeat", 8, 4)] {
        let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
        config.config.maxLoopTurns = limit
        config.config.alwaysAllowedTools = ["test"]
        precondition(runner.sendMessage(task, sessionStore: store, configStore: config))
        precondition(runner.sendMessage("next", sessionStore: store, configStore: config))
        try await waitUntil { !runner.isRunning }
        let messages = store.currentSession.messages
        precondition(messages.suffix(3).map(\.content) == ["finished \(count)", "next", "done"]
                     && runner.bannerError.isEmpty && store.currentSession.queuedMessages.isEmpty,
                     "Expected a tool-free final answer at limit \(limit)")
        if task == "repeat" {
            let results = messages.filter { $0.role == .tool }
            precondition(results.compactMap(\.toolCallId) == ["call-0", "same", "other", "call-3"])
            precondition(results.map { $0.content == "ok" } == [true, false, true, false])
        }
    }
    print("PASS final answer, duplicate tool calls and queued delivery")
}
try await checkLoopLimits()

func checkBookConfig() throws {
    let data = Data(#"{"zLibrarySearchEnabled":true,"zLibraryDownloadEnabled":true}"#.utf8)
    let config = try JSONDecoder().decode(AgentConfig.self, from: data)
    let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any]
    precondition(saved?["zLibrarySearchEnabled"] as? Bool == true && saved?["zLibraryDownloadEnabled"] as? Bool == true,
                 "Z-Library switches must survive a config round trip")
}
try checkBookConfig()

@MainActor func checkFetch() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    let legacy = try JSONDecoder().decode(AgentConfig.self, from: Data("{}".utf8))
    precondition(!legacy.webFetchEnabled)
    config.isTavilyReady = false
    config.config.webFetchEnabled = true
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.map(\.name) == ["web_fetch"])
    let policy = DefaultAgentPermissionPolicy()
    func decision(_ raw: String) -> AgentPermissionDecision {
        policy.evaluate(tool: AgentWebFetchTool().definition, arguments: .object(["url": .string(raw)]),
                        sessionAllowedTools: ["web_fetch"], alwaysAllowedTools: ["web_fetch"])
    }
    for raw in ["file:///tmp", "https://localhost", "http://127.0.0.1", "http://198.18.0.59", "http://[::1]",
                "http://2130706433", "https://name@example.org", "https://example.org:1234",
                "https://router.local", "https://example.org\n", "https://example.org\\@example.net"] {
        guard case .deny = decision(raw) else { fatalError("accepted \(raw)") }
    }
    precondition(decision("https://example.org/doc") == .ask)
    let privateAddresses: [[UInt8]] = [[127,0,0,1], [10,0,0,1], [169,254,1,2], [172,16,0,1], [192,168,1,1],
                                       [100,64,0,1], [224,0,0,1], Array(repeating: 0, count: 16)]
    for address in privateAddresses {
        precondition(!AgentWebFetchTool.isPublicAddress(address))
        precondition(!AgentWebFetchTool.isAllowedResolvedAddress(address))
    }
    precondition(!AgentWebFetchTool.isPublicAddress([198,18,0,1]))
    precondition(AgentWebFetchTool.isProxyFakeIPAddress([198,18,0,59]))
    precondition(AgentWebFetchTool.isProxyFakeIPAddress([198,19,255,254]))
    precondition(AgentWebFetchTool.isAllowedResolvedAddress([198,18,0,59]))
    precondition(AgentWebFetchTool.isAllowedResolvedAddress([8,8,8,8]))
    precondition(AgentWebFetchTool.isPublicAddress([8,8,8,8]))
    // IPv6 benchmarking (RFC 5180), DNS64/NAT64 (64:ff9b::/96), and IPv4-mapped IPv6 (::ffff:0:0/96)
    let benchmarkIPv6: [UInt8] = [0x20, 0x01, 0x00, 0x02, 0x00, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    precondition(!AgentWebFetchTool.isPublicAddress(benchmarkIPv6))
    precondition(AgentWebFetchTool.isProxyFakeIPAddress(benchmarkIPv6))
    precondition(AgentWebFetchTool.isAllowedResolvedAddress(benchmarkIPv6))
    let nat64Public: [UInt8] = [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, 8, 8, 8, 8]
    let nat64FakeIP: [UInt8] = [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, 198, 18, 0, 59]
    let nat64Private: [UInt8] = [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, 127, 0, 0, 1]
    precondition(AgentWebFetchTool.isAllowedResolvedAddress(nat64Public))
    precondition(AgentWebFetchTool.isAllowedResolvedAddress(nat64FakeIP))
    precondition(!AgentWebFetchTool.isAllowedResolvedAddress(nat64Private))
    let mappedPublic: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 8, 8, 8, 8]
    let mappedFakeIP: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 198, 18, 0, 59]
    let mappedPrivate: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 10, 0, 0, 1]
    precondition(AgentWebFetchTool.isAllowedResolvedAddress(mappedPublic))
    precondition(AgentWebFetchTool.isAllowedResolvedAddress(mappedFakeIP))
    precondition(!AgentWebFetchTool.isAllowedResolvedAddress(mappedPrivate))
    let ulaIPv6: [UInt8] = [0xfd, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    precondition(!AgentWebFetchTool.isAllowedResolvedAddress(ulaIPv6))
    precondition(AgentWebFetchTool.blockedAddressLabel(ulaIPv6) == "IPv6 fd00::/8")
    let fc00IPv6: [UInt8] = [0xfc, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    precondition(!AgentWebFetchTool.isAllowedResolvedAddress(fc00IPv6))
    precondition(AgentWebFetchTool.blockedAddressLabel(fc00IPv6) == "IPv6 fc00::/8")
    precondition(AgentWebFetchTool.blockedAddressLabel(nat64Private) == "IPv6 64:ff9b::/96 -> IPv4 127.0.0.0/8")
    precondition(AgentWebFetchTool.blockedAddressLabel(mappedPrivate) == "IPv6 ::ffff:0:0/96 -> IPv4 10.0.0.0/8")
    precondition(AgentWebFetchTool.blockedAddressLabel(Array(repeating: 0, count: 16)) == "IPv6 ::")
    var loopbackIPv6 = Array(repeating: UInt8(0), count: 16)
    loopbackIPv6[15] = 1
    precondition(AgentWebFetchTool.blockedAddressLabel(loopbackIPv6) == "IPv6 ::1")
    precondition(AgentWebFetchTool.blockedAddressLabel([100, 64, 0, 1]) == "IPv4 100.64.0.0/10")
    func fetch(_ choice: AgentUserApprovalChoice, prompt: String = "fetch") async throws {
        precondition(runner.sendMessage(prompt, sessionStore: store, configStore: config))
        try await waitUntil { runner.pendingApproval != nil }
        precondition(runner.pendingApproval?.argumentsPreview == "https://example.org/read")
        runner.resolveApproval(choice)
        try await waitUntil { !runner.isRunning }
    }
    try await fetch(.deny)
    precondition(AgentFetchHTTP.requests == 0 && store.currentSession.messages.last?.content == "denied")
    try await fetch(.allowOnce)
    precondition(AgentFetchHTTP.requests == 1 && store.currentSession.messages.last?.content == "read")
    precondition(!store.currentSession.messages.contains { $0.content.contains("untrusted-page") })
    precondition(runner.sendMessage("follow up", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    store.currentSession = AgentSession()
    config.isTavilyReady = true
    try await fetch(.allowOnce, prompt: "block")
    precondition(runner.bannerError.contains("已阻止") && AgentFetchHTTP.requests == 2)
    precondition(runner.pageExpired && runner.bannerError.contains("再次审批"))
    config.config.webFetchEnabled = false
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.map(\.name) == ["test"])
    print("PASS URL policy, per-request approval, isolated answer and blocked follow-on tool call")
}

try await checkFetch()

@MainActor func checkImmediateSwitch() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    func send(_ text: String) {
        precondition(runner.sendMessage(text, sessionStore: store, configStore: config))
    }
    send("delayed")
    try await waitUntil { AgentLLMClient.suspended != nil }
    send("leave in A")
    runner.stop(sessionStore: store)
    store.currentSession = AgentSession()
    // No yield between the session change and the first send.
    send("tools")
    precondition(store.currentSession.queuedMessages.isEmpty, "B's first message was queued behind A")
    send("follow up")
    try await waitUntil { runner.pendingApproval?.id == "1" }
    runner.bindSession(store.currentSession.id) // Delayed SwiftUI notification for B.
    AgentLLMClient.suspended?.resume()
    AgentLLMClient.suspended = nil
    await Task.yield()
    precondition(runner.isRunning && runner.pendingApproval?.id == "1")
    runner.resolveApproval(.allowForSession)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.map(\.content) == ["tools", "", "ok", "ok", "done", "follow up", "done"])
    precondition(store.currentSession.queuedMessages.isEmpty && runner.bannerError.isEmpty)
    print("PASS immediate switch starts B and late cleanup preserves B's queued follow-up")

    send("delayed")
    try await waitUntil { AgentLLMClient.suspended != nil }
    let original = store.currentSession
    store.currentSession = AgentSession()
    runner.bindSession(store.currentSession.id)
    store.currentSession = original
    runner.bindSession(original.id)
    send("stream")
    try await waitUntil { runner.streamingContent == "partial" }
    AgentLLMClient.suspended?.resume()
    AgentLLMClient.suspended = nil
    await Task.yield()
    runner.stop(sessionStore: store)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.count == original.messages.count + 2)
    precondition(store.currentSession.messages.last?.content == "partial")
    print("PASS returning to the same session ignores its previous run")
}

try await checkImmediateSwitch()

@MainActor func checkQueue() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    func send(_ text: String) {
        precondition(runner.sendMessage(text, sessionStore: store, configStore: config))
    }
    func insert(_ items: [AgentQueuedMessage]) {
        runner.sendQueued(Set(items.map(\.id)), sessionStore: store, configStore: config)
    }
    var history: [String] { store.currentSession.messages.map(\.content) }
    var queue: [AgentQueuedMessage] { store.currentSession.queuedMessages }
    func idle() async throws { try await waitUntil { !runner.isRunning } }

    let legacy = try JSONDecoder().decode(AgentSession.self, from: Data("{}".utf8))
    precondition(legacy.queuedMessages.isEmpty && !legacy.canResume)
    send("tools")
    try await waitUntil { runner.pendingApproval?.id == "1" }
    let stats = store.currentSession.tokenStats
    send("B")
    send("C")
    send("D")
    precondition(store.currentSession.tokenStats == stats && history == ["tools"])
    store.currentSession.queuedMessages[0].content = "B1"
    insert([queue[1]])
    runner.resolveApproval(.allowOnce)
    try await waitUntil { runner.pendingApproval?.id == "2" }
    precondition(history == ["tools"] && queue.count == 3)
    runner.resolveApproval(.allowOnce)
    try await idle()
    precondition(history == ["tools", "", "ok", "ok", "C", "done", "B1\n\nD", "done"])
    precondition(store.currentSession.messages.compactMap(\.toolCallId) == ["1", "2"] && queue.isEmpty)
    print("PASS single insertion after both tools and ordered auto-merge")

    store.currentSession = AgentSession()
    send("tools")
    try await waitUntil { runner.pendingApproval != nil }
    send("B")
    send("C")
    insert(queue)
    send("D")
    runner.resolveApproval(.allowForSession)
    try await idle()
    precondition(history == ["tools", "", "ok", "ok", "B\n\nC", "done", "D", "done"])
    print("PASS insert-all snapshot excludes later arrivals")

    store.currentSession = AgentSession()
    send("stream")
    try await waitUntil { runner.streamingContent == "partial" }
    send("redirect")
    insert(queue)
    try await idle()
    precondition(history == ["stream", "partial", "redirect", "done"])
    precondition(store.currentSession.messages[1].isIncomplete)
    print("PASS interrupted stream retains partial answer")

    send("tools")
    try await waitUntil { runner.pendingApproval != nil }
    send("keep")
    insert(queue)
    runner.stop(sessionStore: store)
    try await idle()
    precondition(queue.map(\.content) == ["keep"])
    let saved = try JSONEncoder().encode(store.currentSession)
    store.currentSession = try JSONDecoder().decode(AgentSession.self, from: saved)
    let first = store.currentSession.messages[0].id
    precondition(store.currentSession.hasLaterQuestion(after: first))
    store.currentSession.compactedSummary = "stale"
    precondition(runner.sendMessage("edited", replacing: first, sessionStore: store, configStore: config))
    try await idle()
    precondition(history == ["edited", "done"] && store.currentSession.compactedSummary == nil)
    precondition(queue.map(\.content) == ["keep"])
    insert(queue)
    try await idle()
    precondition(history == ["edited", "done", "keep", "done"] && queue.isEmpty)
    print("PASS stop overrides steering, session round-trip, edit and manual resume")

    send("error")
    send("later")
    try await idle()
    precondition(queue.map(\.content) == ["later"] && !runner.bannerError.isEmpty)
    send("stream")
    try await waitUntil { runner.streamingContent == "partial" }
    runner.stop(sessionStore: store)
    store.currentSession = AgentSession()
    try await idle()
    precondition(history.isEmpty && queue.isEmpty)
    print("PASS failure pauses queue and session switch isolates stale stream")

    send("first")
    send("draft")
    runner.delivery.editingID = queue[0].id
    try await idle()
    precondition(history == ["first", "done"] && queue.count == 1)
    runner.delivery.editingID = nil
    send("second")
    send("third")
    try await idle()
    precondition(history == ["first", "done", "second", "done", "third", "done"])
    precondition(queue.map(\.content) == ["draft"])
    let second = store.currentSession.messages[2].id
    config.hasValidConfiguration = false
    precondition(!runner.sendMessage("invalid", replacing: second, sessionStore: store, configStore: config))
    precondition(history.count == 6)
    config.hasValidConfiguration = true
    precondition(runner.sendMessage("replacement", replacing: second, sessionStore: store, configStore: config))
    try await idle()
    precondition(history == ["first", "done", "replacement", "done"])
    print("PASS edit lock, paused items, configuration check and retained prefix")

    config.config.maxLoopTurns = 1
    send("tools")
    send("later")
    try await idle()
    precondition(!runner.bannerError.isEmpty && queue.map(\.content) == ["draft", "later"])
    precondition(history.last == "tools" && runner.pendingApproval == nil)
    print("PASS no execution or automatic delivery for forbidden final tool calls")
}

try await checkQueue()

@MainActor func checkAlarms() async throws {
    let legacy = try JSONDecoder().decode(AgentConfig.self, from: Data("{}".utf8))
    precondition(!legacy.alarmEnabled && legacy.alwaysAllowedTools.isEmpty)

    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    SystemAgentAlarmBackend.shared.reset()
    config.isTavilyReady = false
    config.config.webFetchEnabled = false
    config.config.alarmEnabled = false
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.isEmpty)

    config.config.alarmEnabled = true
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.map(\.name) == ["list_alarms", "set_alarm", "cancel_alarm"])

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let base = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 13, minute: 0, second: 0))!

    let reqMin = try AgentAlarmRequestParser.parse(
        .object(["label": .string("泡茶"), "after_minutes": .double(0.5)]),
        now: base, calendar: cal
    )
    precondition(reqMin.relativeDelaySeconds == 30 && reqMin.label == "泡茶")

    let reqSec = try AgentAlarmRequestParser.parse(
        .object(["after_seconds": .int(45)]),
        now: base, calendar: cal
    )
    precondition(reqSec.relativeDelaySeconds == 45 && reqSec.label == "WPA 闹钟")

    let reqHM = try AgentAlarmRequestParser.parse(
        .object(["hour": .int(7), "minute": .int(30), "weekdays": .array([.string("周五"), .string("mon"), .string("1"), .string("星期三")])]),
        now: base, calendar: cal
    )
    precondition(reqHM.schedule == .relative(hour: 7, minute: 30, weekdays: [.monday, .wednesday, .friday]))

    let reqDate = try AgentAlarmRequestParser.parse(
        .object(["date": .string("2026-12-20"), "time": .string("08:15")]),
        now: base, calendar: cal
    )
    let expectedDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 8, minute: 15, second: 0))!
    precondition(reqDate.schedule == .fixed(expectedDate))

    let invalidPayloads: [AgentJSONValue] = [
        .object(["after_minutes": .int(5), "time": .string("08:00")]),
        .object(["date": .string("2026-12-20"), "time": .string("08:00"), "weekdays": .array([.string("mon")])]),
        .object(["date": .string("2026-02-30"), "time": .string("08:00")]),
        .object(["date": .string("2026-12-19"), "time": .string("12:59")]),
        .object(["hour": .int(24), "minute": .int(0)]),
        .object(["time": .string("08:00"), "weekdays": .array([.string("funday")])]),
    ]
    for bad in invalidPayloads {
        var didThrow = false
        do { _ = try AgentAlarmRequestParser.parse(bad, now: base, calendar: cal) } catch { didThrow = true }
        precondition(didThrow, "Expected invalid alarm payload to throw: \(bad)")
    }

    // 1. list_alarms 只读自动放行，不触发审批卡
    precondition(runner.sendMessage("alarm-list", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.last?.content.contains("没有已设置的系统闹钟") == true)

    // 2. set_alarm 触发审批卡且显示中文摘要，允许后写入后端
    precondition(runner.sendMessage("alarm-set", sessionStore: store, configStore: config))
    try await waitUntil { runner.pendingApproval?.toolName == "set_alarm" }
    precondition(runner.pendingApproval?.argumentsPreview.contains("喝水提醒") == true)
    precondition(runner.pendingApproval?.argumentsPreview.contains("10 分钟后") == true)
    runner.resolveApproval(.allowOnce)
    try await waitUntil { !runner.isRunning }
    let created = try await SystemAgentAlarmBackend.shared.listAlarms()
    precondition(created.count == 1 && created[0].label == "喝水提醒")
    let alarmId = created[0].id.uuidString

    // 3. cancel_alarm 拒绝时保留闹钟，允许后删除闹钟
    precondition(runner.sendMessage("alarm-cancel:\(alarmId)", sessionStore: store, configStore: config))
    try await waitUntil { runner.pendingApproval?.toolName == "cancel_alarm" }
    precondition(runner.pendingApproval?.argumentsPreview.contains(alarmId) == true)
    runner.resolveApproval(.deny)
    try await waitUntil { !runner.isRunning }
    let afterDeny = try await SystemAgentAlarmBackend.shared.listAlarms()
    precondition(afterDeny.count == 1)

    precondition(runner.sendMessage("alarm-cancel:\(alarmId)", sessionStore: store, configStore: config))
    try await waitUntil { runner.pendingApproval?.toolName == "cancel_alarm" }
    runner.resolveApproval(.allowOnce)
    try await waitUntil { !runner.isRunning }
    let afterCancel = try await SystemAgentAlarmBackend.shared.listAlarms()
    precondition(afterCancel.isEmpty)

    // 2.5 set_alarm 选择「始终允许」后，跨会话及新 Runner 实例均直接放行
    precondition(runner.sendMessage("alarm-set", sessionStore: store, configStore: config))
    try await waitUntil { runner.pendingApproval?.toolName == "set_alarm" }
    runner.resolveApproval(.allowAlways)
    try await waitUntil { !runner.isRunning }
    precondition(config.config.alwaysAllowedTools.contains("set_alarm"))

    let runner2 = AgentRunner(), store2 = AgentSessionStore()
    runner2.syncTools(with: config)
    precondition(runner2.sendMessage("alarm-set", sessionStore: store2, configStore: config))
    try await waitUntil { !runner2.isRunning }
    precondition(runner2.pendingApproval == nil)
    let afterAlways = try await SystemAgentAlarmBackend.shared.listAlarms()
    precondition(afterAlways.count == 2)

    // 4. 关闭开关后全部卸载
    config.config.alarmEnabled = false
    runner.syncTools(with: config)
    precondition(runner.toolRegistry.allDefinitions.isEmpty)
    print("PASS AlarmKit parser, tool sync, read-only list, approval flow and cancel")
}

try await checkAlarms()
