// Title generator pure-logic and AgentRunner integration tests. Run via test_agent_runner.py.
@MainActor func checkTitleGeneratorPureLogic() {
    // sanitize edge cases
    precondition(AgentTitleGenerator.sanitize("<think>先分析一下</think>\n## 标题：《Swift 并发调试指南》！") == "Swift 并发调试指南")
    precondition(AgentTitleGenerator.sanitize("<think>未闭合思考块") == nil)
    precondition(AgentTitleGenerator.sanitize("> **Title: \"Fix Race Condition.\"**") == "Fix Race Condition")
    precondition(AgentTitleGenerator.sanitize("- 「排查网络超时原因」；") == "排查网络超时原因")
    precondition(AgentTitleGenerator.sanitize("新对话") == nil)
    precondition(AgentTitleGenerator.sanitize("Untitled") == nil)
    precondition(AgentTitleGenerator.sanitize("A") == nil)
    precondition(AgentTitleGenerator.sanitize("   \n  ") == nil)
    let longTitle = String(repeating: "测", count: 30)
    precondition(AgentTitleGenerator.sanitize(longTitle) == String(repeating: "测", count: 24) + "…")

    // model routing (option A)
    var reasoningCfg = AgentConfig()
    reasoningCfg.model = "deepseek-reasoner"
    reasoningCfg.fallbackModel = "deepseek-chat"
    reasoningCfg.streamEnabled = true
    let routed = AgentTitleGenerator.makeConfig(from: reasoningCfg)
    precondition(routed.model == "deepseek-chat" && routed.fallbackModel == "deepseek-reasoner")
    precondition(!routed.streamEnabled && routed.temperature == 0.2)

    var normalCfg = AgentConfig()
    normalCfg.model = "gpt-4o-mini"
    normalCfg.fallbackModel = "o3-mini"
    let routedNormal = AgentTitleGenerator.makeConfig(from: normalCfg)
    precondition(routedNormal.model == "gpt-4o-mini" && routedNormal.fallbackModel == "o3-mini")

    var noFallbackCfg = AgentConfig()
    noFallbackCfg.model = "deepseek-reasoner"
    noFallbackCfg.fallbackModel = ""
    let routedSolo = AgentTitleGenerator.makeConfig(from: noFallbackCfg)
    precondition(routedSolo.model == "deepseek-reasoner" && routedSolo.fallbackModel == "")

    // buildConversationInput: skips tool noise, clips user/assistant, checks titleSource
    var session = AgentSession(title: "帮我查个东西", titleSource: .fallback)
    let longUser = String(repeating: "用", count: 600)
    let longAssistant = String(repeating: "答", count: 400)
    session.messages = [
        AgentMessage(role: .user, content: longUser),
        AgentMessage(role: .assistant, content: "", toolCalls: [AgentToolCall(id: "t1", name: "web_search", arguments: "{\"secret\":\"tool-json\"}")]),
        AgentMessage(role: .tool, content: "huge tool payload", toolCallId: "t1"),
        AgentMessage(role: .assistant, content: longAssistant),
        AgentMessage(role: .user, content: "second turn question"),
        AgentMessage(role: .assistant, content: "second turn answer"),
    ]
    let input = AgentTitleGenerator.buildConversationInput(from: session)!
    precondition(input.contains("<conversation>") && input.contains("</conversation>"))
    precondition(!input.contains("tool-json") && !input.contains("huge tool payload"))
    precondition(!input.contains("second turn"))
    precondition(input.contains("User: " + String(repeating: "用", count: 500) + "…"))
    precondition(input.contains("Assistant: " + String(repeating: "答", count: 300) + "…"))

    var userNamed = session
    userNamed.titleSource = .user
    precondition(AgentTitleGenerator.buildConversationInput(from: userNamed) == nil)
    print("PASS TitleGenerator sanitize, routing and input clipping")
}

@MainActor func checkTitleRunnerIntegration() async throws {
    defer { AgentLLMClient.titleHandler = nil }

    // 1. First turn completes -> async title applied, second turn does not re-request
    var calls: [(String, String)] = []
    AgentLLMClient.titleHandler = { messages, system, config in
        precondition(!config.streamEnabled)
        precondition(system.contains("<conversation>"))
        calls.append((messages.first?.content ?? "", config.model))
        return "<think>ignore</think>\n\"排查 Swift 并发崩溃\""
    }
    let store = AgentSessionStore(), config = AgentConfigStore(), runner = AgentRunner()
    config.config.model = "deepseek-reasoner"
    config.config.fallbackModel = "deepseek-chat"
    store.onTitleInvalidated = { [weak runner] id in runner?.cancelTitleGeneration(for: id) }

    precondition(runner.sendMessage("请帮我分析一个非常长的 Swift Task 并发问题并给出修改方案", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning && runner.titleTasks.isEmpty }
    precondition(calls.count == 1 && calls[0].1 == "deepseek-chat")
    precondition(store.currentSession.title == "排查 Swift 并发崩溃")
    precondition(store.currentSession.titleSource == .generated)

    precondition(runner.sendMessage("第二轮继续追问", sessionStore: store, configStore: config))
    try await waitUntil { !runner.isRunning && runner.titleTasks.isEmpty }
    precondition(calls.count == 1)

    // 2. First turn with tool call -> only triggers after final assistant reply, no tool JSON in prompt
    calls = []
    let storeTool = AgentSessionStore(), runnerTool = AgentRunner()
    config.config.model = "gpt-4o-mini"
    config.config.fallbackModel = ""
    config.config.alarmEnabled = true
    defer { config.config.alarmEnabled = false }
    precondition(runnerTool.sendMessage("alarm-list", sessionStore: storeTool, configStore: config))
    try await waitUntil { !runnerTool.isRunning && runnerTool.titleTasks.isEmpty }
    precondition(calls.count == 1 && !calls[0].0.contains("list_alarms"))
    precondition(storeTool.currentSession.titleSource == .generated)

    // 3. First turn fails (overflow) -> no title request; retry after success triggers once
    calls = []
    let storeFail = AgentSessionStore(), runnerFail = AgentRunner()
    precondition(runnerFail.sendMessage("overflow", sessionStore: storeFail, configStore: config))
    try await waitUntil { !runnerFail.isRunning && runnerFail.titleTasks.isEmpty }
    precondition(calls.isEmpty && storeFail.currentSession.titleSource == .fallback)
    precondition(runnerFail.sendMessage("normal follow up", sessionStore: storeFail, configStore: config))
    try await waitUntil { !runnerFail.isRunning && runnerFail.titleTasks.isEmpty }
    precondition(calls.count == 1 && storeFail.currentSession.titleSource == .generated)

    // 4. User renames while title request is in flight -> generated title never overwrites user name
    var releaseTitle: CheckedContinuation<Void, Never>?
    AgentLLMClient.titleHandler = { _, _, _ in
        await withCheckedContinuation { releaseTitle = $0 }
        return "AI 迟到标题"
    }
    let storeRename = AgentSessionStore(), runnerRename = AgentRunner()
    storeRename.onTitleInvalidated = { [weak runnerRename] id in runnerRename?.cancelTitleGeneration(for: id) }
    precondition(runnerRename.sendMessage("测试重命名竞态", sessionStore: storeRename, configStore: config))
    try await waitUntil { releaseTitle != nil }
    storeRename.renameSession(id: storeRename.currentSession.id, title: "我的自定义名称")
    releaseTitle?.resume()
    releaseTitle = nil
    try await waitUntil { runnerRename.titleTasks.isEmpty }
    precondition(storeRename.currentSession.title == "我的自定义名称")
    precondition(storeRename.currentSession.titleSource == .user)

    // 5. Switch session while title request is in flight -> updates original session, not new current session
    var releaseSwitch: CheckedContinuation<Void, Never>?
    AgentLLMClient.titleHandler = { _, _, _ in
        await withCheckedContinuation { releaseSwitch = $0 }
        return "后台更新标题"
    }
    let storeSwitch = AgentSessionStore(), runnerSwitch = AgentRunner()
    let sessionAId = storeSwitch.currentSession.id
    precondition(runnerSwitch.sendMessage("会话 A 的第一句话", sessionStore: storeSwitch, configStore: config))
    try await waitUntil { releaseSwitch != nil }
    let sessionB = AgentSession(title: "新对话")
    storeSwitch.currentSession = sessionB
    storeSwitch.savedSessions[sessionB.id] = sessionB
    releaseSwitch?.resume()
    releaseSwitch = nil
    try await waitUntil { runnerSwitch.titleTasks.isEmpty }
    precondition(storeSwitch.savedSessions[sessionAId]?.title == "后台更新标题")
    precondition(storeSwitch.savedSessions[sessionAId]?.titleSource == .generated)
    precondition(storeSwitch.currentSession.title == "新对话" && storeSwitch.currentSession.titleSource == .default)

    // 6. Title generation throws -> silent fallback, no bannerError, no retry on next turn
    var failCalls = 0
    AgentLLMClient.titleHandler = { _, _, _ in
        failCalls += 1
        throw URLError(.timedOut)
    }
    let storeErr = AgentSessionStore(), runnerErr = AgentRunner()
    precondition(runnerErr.sendMessage("这是一个很长很长的超时降级测试问题超过十八个字符", sessionStore: storeErr, configStore: config))
    try await waitUntil { !runnerErr.isRunning && runnerErr.titleTasks.isEmpty }
    precondition(failCalls == 1 && runnerErr.bannerError.isEmpty)
    precondition(storeErr.currentSession.titleSource == .fallback)
    precondition(storeErr.currentSession.title.hasSuffix("…"))
    precondition(runnerErr.sendMessage("第二轮不应再请求标题", sessionStore: storeErr, configStore: config))
    try await waitUntil { !runnerErr.isRunning && runnerErr.titleTasks.isEmpty }
    precondition(failCalls == 1)
    print("PASS AgentRunner title lifecycle, races and silent fallback")
}

checkTitleGeneratorPureLogic()
try await checkTitleRunnerIntegration()
