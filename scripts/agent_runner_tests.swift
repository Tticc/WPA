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
    func deriveTitleIfNeeded(from text: String) {}
    func saveCurrentSession() {}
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

    @MainActor func complete(messages: [AgentMessage], systemPrompt: String, config: AgentConfig,
        apiKey: String, toolsSnapshot: AgentToolRegistrySnapshot,
        onDelta: @MainActor @Sendable (Delta) -> Void) async throws -> Reply {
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
        precondition(!messages.contains { $0.content.contains("untrusted-page") })
        switch messages.last?.content {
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
                AgentToolCall(id: $0, name: AgentWebSearchTool.toolName, arguments: "{}")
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
    runner.stop()
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages.compactMap(\.toolCallId) == ["1", "2"],
                 "Stopping during approval must close both tool calls")
    print("PASS stop during tool approval")
}

try await checkStop()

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
                        sessionAllowedTools: ["web_fetch"])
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
    runner.stop()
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
    runner.stop()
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
    precondition(legacy.queuedMessages.isEmpty)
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
    runner.stop()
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
    runner.stop()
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
    try await waitUntil { runner.pendingApproval != nil }
    runner.resolveApproval(.allowForSession)
    try await idle()
    precondition(!runner.bannerError.isEmpty && queue.map(\.content) == ["draft", "later"])
    precondition(store.currentSession.messages.suffix(2).compactMap(\.toolCallId) == ["1", "2"])
    print("PASS no automatic delivery at tool limit")
}

try await checkQueue()
