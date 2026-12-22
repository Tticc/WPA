@MainActor func checkContextBudget() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    let long = String(repeating: "内容", count: 3000)
    let call = AgentToolCall(name: "test", arguments: "{}")
    let history = [
        AgentMessage(role: .user, content: "old-" + long),
        AgentMessage(role: .assistant, content: "", toolCalls: [call]),
        AgentMessage(role: .tool, content: "result", toolCallId: call.id),
        AgentMessage(role: .assistant, content: "answer"),
        AgentMessage(role: .user, content: "recent"),
        AgentMessage(role: .assistant, content: "recent answer")
    ]
    let empty = AgentToolRegistrySnapshot(definitions: [], toolsByName: [:])
    let budget = AgentContextCompactor(config: config.config, snapshot: empty, session: store.currentSession)
    precondition(AgentContextCompactor.limit == 131072 && AgentContextCompactor.threshold == 104858)
    precondition(budget.split(history, total: 104857, manual: false) == nil)
    precondition(budget.split(history, total: 104858, manual: false) == 4)
    precondition(budget.split(history, total: 5000, manual: true) == 4)
    precondition(budget.split(Array(history.suffix(2)), total: 5000, manual: true) == nil)
    precondition(!AgentContextCompactor.isOverflow(URLError(.timedOut)))
    store.currentSession.messages = history
    runner.compress(sessionStore: store, configStore: config)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages == history)
    precondition(store.currentSession.contextStart == 4 && store.currentSession.compactionCount == 1)
    let data = try JSONEncoder().encode(store.currentSession)
    store.currentSession = try JSONDecoder().decode(AgentSession.self, from: data)
    precondition(store.currentSession.activeSummary == "compact-result")
    precondition(runner.sendMessage("after-compact", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.submit("edited", replacing: history[0].id, consuming: []))
    precondition(store.currentSession.contextStart == 0 && store.currentSession.compactionCount == 0)

    store.currentSession = AgentSession(messages: history)
    store.currentSession.messages[0].content = "摘要失败" + long
    runner.compress(sessionStore: store, configStore: config)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.activeSummary?.contains("摘要失败") == true)
    precondition(runner.compressionNotice.contains("本地摘要"))

    store.currentSession = AgentSession(messages: history)
    store.currentSession.messages[0].content = "暂停摘要" + long
    runner.compress(sessionStore: store, configStore: config)
    try await Task.sleep(for: .milliseconds(20))
    runner.stop()
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.contextStart == 0 && !runner.isCompacting)

    store.currentSession = AgentSession(messages: history)
    precondition(runner.sendMessage("overflow", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(runner.contextOverflow)
    runner.compress(sessionStore: store, configStore: config, retry: true)
    try await waitUntil { !runner.isRunning }
    precondition(!runner.contextOverflow && runner.bannerError.isEmpty)
    precondition(store.currentSession.messages.count == history.count + 2)
    precondition(store.currentSession.messages.last?.content == "done")

    store.currentSession = AgentSession(messages: history)
    store.currentSession.messages[0].content = "old-" + String(repeating: "大", count: 145000)
    precondition(runner.sendMessage("after-compact", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.compactionCount == 1)
    precondition(store.currentSession.messages[0].content.count > 145000)
    store.currentSession = AgentSession()
    let oversized = String(repeating: "大", count: 180000)
    precondition(runner.sendMessage(oversized, sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(runner.contextOverflow && !runner.canCompact(store.currentSession))
    precondition(store.currentSession.messages.map(\.content) == [oversized])
    print("PASS context budget, atomic turns, restore, edit, fallback, cancellation, retry and auto compression")
}

try await checkContextBudget()
