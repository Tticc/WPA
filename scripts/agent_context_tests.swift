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
    let budget = AgentContextCompactor(config: config.config, snapshot: empty)
    precondition(AgentContextCompactor.limit == 131072 && AgentContextCompactor.threshold == 104858)
    let below = try budget.plan(history, total: 104857, withoutSummary: 5000, prior: nil, manual: false)
    let at = try budget.plan(history, total: 104858, withoutSummary: 5000, prior: nil, manual: false)
    let manual = try budget.plan(history, total: 81920, withoutSummary: 81920, prior: nil, manual: true)
    precondition(below == nil && at?.cut == 4 && at?.target == 32768)
    precondition(manual?.target == 16384 && manual?.cut == 4)
    precondition(AgentContextCompactor.inputLimit == 122880)
    precondition([9, 10, 29, 30, 59, 60].map { AgentContextCompactor.summaryLimit($0 * 1024) / 1024 } == [1, 2, 2, 4, 4, 8])
    precondition(!AgentContextCompactor.isOverflow(URLError(.timedOut)))
    store.currentSession.messages = history
    runner.compress(sessionStore: store, configStore: config)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.messages == history)
    precondition(store.currentSession.contextStart == 4 && store.currentSession.compactionCount == 1)
    let data = try JSONEncoder().encode(store.currentSession)
    store.currentSession = try JSONDecoder().decode(AgentSession.self, from: data)
    precondition(store.currentSession.activeSummary?.contains("compact-result") == true)
    precondition(runner.sendMessage("after-compact", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.submit("edited", replacing: history[0].id, consuming: []))
    precondition(store.currentSession.contextStart == 0 && store.currentSession.compactionCount == 0)

    store.currentSession = AgentSession(messages: history)
    store.currentSession.messages[0].content = "摘要失败" + long
    runner.compress(sessionStore: store, configStore: config)
    try await waitUntil { !runner.isRunning }
    precondition(store.currentSession.activeSummary == nil && store.currentSession.compactionCount == 0,
                 "Failed summary must not commit a local excerpt")
    precondition(runner.compressionNotice.contains("失败"))

    store.currentSession = AgentSession(messages: history)
    store.currentSession.messages[0].content = "暂停摘要" + long
    runner.compress(sessionStore: store, configStore: config)
    try await Task.sleep(for: .milliseconds(20))
    runner.stop(sessionStore: store)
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
    print("PASS context budget, atomic turns, restore, edit, failure preservation, cancellation, retry and auto compression")
}

try await checkContextBudget()

@MainActor func checkCompressionReliability() async throws {
    let runner = AgentRunner(), store = AgentSessionStore(), config = AgentConfigStore()
    let old = AgentMessage(role: .user, content: "earliest")
    let messages = [old] + (0..<5).map { i in
        AgentMessage(role: .user, content: "turn-\(i)" + String(repeating: "字", count: 19500))
    } + [AgentMessage(role: .user, content: "recent" + String(repeating: "尾", count: 9000))]
    var session = AgentSession(messages: messages, compactedSummary: "legacy-summary")
    session.compactedThroughID = old.id
    session.compactionCount = 1
    func runCompression() async throws {
        AgentLLMClient.summaryInputs = []
        runner.compress(sessionStore: store, configStore: config)
        try await waitUntil { !runner.isRunning }
    }
    AgentLLMClient.window = 32768
    store.currentSession = session
    try await runCompression()
    let calls = AgentLLMClient.summaryInputs
    precondition(calls.count == 7 && calls.last?.contains("legacy-summary") == true)
    precondition(!calls.dropFirst().dropLast().contains { $0.contains("legacy-summary") })
    precondition(calls.allSatisfy { !$0.contains("recent") && !$0.contains("earliest") })
    precondition(store.currentSession.messages == messages && store.currentSession.contextStart == 6)
    precondition(store.currentSession.compactionCount == 2)
    for step in [3, 7] {
        store.currentSession = session
        AgentLLMClient.failAt = step
        try await runCompression()
        precondition(store.currentSession == session && runner.compressionFailed)
        precondition(AgentLLMClient.summaryInputs.count == step)
    }
    AgentLLMClient.failAt = nil
    AgentLLMClient.window = 3000
    try await runCompression()
    precondition(AgentLLMClient.summaryInputs.count == 12 && store.currentSession == session)
    AgentLLMClient.window = Int.max
    store.saveFails = true
    try await runCompression()
    precondition(store.currentSession == session && runner.compressionNotice.contains("保存"))
    store.saveFails = false

    var invalid = session
    invalid.messages[1].content = "拒答测试"
    store.currentSession = invalid
    try await runCompression()
    precondition(store.currentSession == invalid && runner.compressionFailed)
    invalid.messages[1].content = "暂停摘要"
    store.currentSession = invalid
    runner.compress(sessionStore: store, configStore: config)
    try await Task.sleep(for: .milliseconds(30))
    runner.bindSession("another")
    runner.bindSession(invalid.id)
    try await Task.sleep(for: .milliseconds(30))
    precondition(!runner.isRunning && store.currentSession == invalid && runner.compressionNotice.isEmpty)

    let prior = AgentLLMClient.digest.replacingOccurrences(of: #""constraints":[]"#, with: #""constraints":["保留 /opt/wpa/"]"#)
    let kept = try AgentHistorySummary.validated(AgentLLMClient.digest, budget: 1024, prior: prior, userMessages: [])
    precondition(kept.contains("保留 /opt/wpa/") && kept.contains("待确认"))
    let merged = try AgentHistorySummary.validated(AgentLLMClient.digest, budget: 1024, prior: nil,
                                                  userMessages: [], partRules: ["不能删除旧数据"])
    precondition(merged.contains("不能删除旧数据"))
    let revoked = try AgentHistorySummary.validated(kept, budget: 1024, prior: kept,
                                                   userMessages: ["取消约束：保留 /opt/wpa/"])
    precondition(!revoked.contains("保留 /opt/wpa/"))
    // 自动摘要无效时，预算内沿用原上下文，越过 120K 必须停止。
    for chars in [145000, 170000] {
        let question = AgentMessage(role: .user, content: "拒答测试" + String(repeating: "问", count: chars))
        store.currentSession = AgentSession(messages: [question])
        AgentLLMClient.summaryInputs = []
        precondition(runner.sendMessage("next", sessionStore: store, configStore: config))
        try await waitUntil { !runner.isRunning }
        precondition(runner.compressionFailed && AgentLLMClient.summaryInputs.count == 1)
        precondition(store.currentSession.contextStart == 0 && store.currentSession.messages.first == question)
        precondition(runner.contextOverflow == (chars == 170000))
        precondition(store.currentSession.messages.last?.content == (chars == 145000 ? "done" : "next"))
    }
    for raw in ["{}", "[]", "抱歉", String(AgentLLMClient.digest.dropLast()),
                AgentLLMClient.digest.replacingOccurrences(of: "compact-result", with: "我无法处理")] {
        do {
            _ = try AgentHistorySummary.validated(raw, budget: 1024, prior: nil, userMessages: [])
            fatalError("accepted invalid summary")
        } catch AgentSummaryError.invalid {}
    }
    let base = AgentPromptBaseline(model: config.config.trimmedModel, config: config.config, boundary: old.id,
                                   prefix: [messages[1]], estimated: 60000, measured: 80000, tools: nil, system: "sys")
    func usage(_ profile: AgentConfig, _ prefix: [AgentMessage]) -> Int {
        base.used(62000, messages: prefix, prompt: "sys", config: profile, boundary: old.id, tools: nil)
    }
    precondition(usage(config.config, [messages[1], messages[2]]) == 82000)
    var other = config.config
    other.baseURL = "https://other.test"
    precondition(usage(other, [messages[1]]) == 62000 && usage(config.config, [messages[2]]) == 62000)
    // 连续归档和重启只使用边界后的原文，不向下一轮重复发送前一批。
    store.currentSession = AgentSession()
    for round in 1...3 {
        let marker = "archive-round-\(round)"
        store.currentSession.messages.append(AgentMessage(role: .user,
            content: marker + String(repeating: "字", count: 5000)))
        store.currentSession.messages.append(AgentMessage(role: .user, content: "next"))
        store.currentSession.queuedMessages = [AgentQueuedMessage(content: "private-draft")]
        try await runCompression()
        let encoded = try JSONEncoder().encode(store.currentSession)
        store.currentSession = try JSONDecoder().decode(AgentSession.self, from: encoded)
        precondition(store.currentSession.compactionCount == round)
        precondition(store.currentSession.messages.count == round * 2 && store.currentSession.contextStart == round * 2 - 1)
        precondition(AgentLLMClient.summaryInputs.count == 1 && AgentLLMClient.summaryInputs[0].contains(marker))
        precondition(!AgentLLMClient.summaryInputs[0].contains("archive-round-\(round - 1)"))
        precondition(!AgentLLMClient.summaryInputs[0].contains("private-draft"))
        precondition(store.currentSession.queuedMessages.count == 1)
    }
    // 通过固定 ASCII 长度构造恰好抵达输入上限的单轮请求。
    runner.syncTools(with: config)
    for delta in 0...1 {
        store.currentSession = AgentSession()
        let remaining = AgentContextCompactor.inputLimit + delta - runner.contextUsage(store.currentSession, config: config.config) - 5
        let one = String(repeating: "x", count: remaining * 4)
        precondition(runner.sendMessage(one, sessionStore: store, configStore: config))
        try await waitUntil { !runner.isRunning }
        precondition(runner.contextOverflow == (delta == 1))
        precondition(store.currentSession.messages.count == (delta == 0 ? 2 : 1))
    }
    print("PASS chunking, merge, request ceiling, invalid responses, save failure, session isolation and calibration")
}

try await checkCompressionReliability()
