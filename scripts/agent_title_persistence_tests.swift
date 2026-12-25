@MainActor func checkTitleAuxiliaryAndPersistence() async throws {
    // 1. Auxiliary HTTP protocol checks
    let client = AgentLLMClient()
    var normalConfig = AgentConfig()
    normalConfig.preset = .openrouter
    normalConfig.baseURL = "http://127.0.0.1:TEST_PORT"
    normalConfig.model = "aux-normal"
    normalConfig.fallbackModel = ""
    let resNormal = try await client.completeAuxiliary(
        messages: [AgentMessage(role: .user, content: "<conversation>\nUser: hi\nAssistant: hello\n</conversation>")],
        systemPrompt: "title",
        config: normalConfig,
        apiKey: ""
    )
    precondition(resNormal.content == "ok-title")

    var reasonConfig = normalConfig
    reasonConfig.model = "deepseek-reasoner"
    reasonConfig.fallbackModel = "aux-chat"
    let routed = AgentTitleGenerator.makeConfig(from: reasonConfig)
    let resRouted = try await client.completeAuxiliary(
        messages: [AgentMessage(role: .user, content: "sum")],
        systemPrompt: "title",
        config: routed,
        apiKey: ""
    )
    precondition(resRouted.modelUsed == "aux-chat")

    var soloReason = normalConfig
    soloReason.model = "deepseek-reasoner"
    soloReason.fallbackModel = ""
    _ = try await client.completeAuxiliary(
        messages: [AgentMessage(role: .user, content: "sum")],
        systemPrompt: "title",
        config: soloReason,
        apiKey: ""
    )

    var downgradeConfig = normalConfig
    downgradeConfig.model = "aux-no-max-tokens"
    let resDowngraded = try await client.completeAuxiliary(
        messages: [AgentMessage(role: .user, content: "sum")],
        systemPrompt: "title",
        config: downgradeConfig,
        apiKey: ""
    )
    precondition(resDowngraded.content == "ok-after-downgrade")

    // 2. Disk persistence and legacy decoding checks
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let dir = root.appendingPathComponent("WPA/agent/sessions")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)

    let legacyDefaultJSON = #"{"id":"11111111-1111-1111-1111-111111111111","title":"新对话","createdAt":100,"updatedAt":100,"messages":[]}"#
    let legacyNamedJSON = #"{"id":"22222222-2222-2222-2222-222222222222","title":"已有旧标题","createdAt":200,"updatedAt":200,"messages":[{"id":"m1","role":"user","content":"hi","createdAt":200}]}"#
    let decoder = JSONDecoder()
    let decodedDefault = try decoder.decode(AgentSession.self, from: Data(legacyDefaultJSON.utf8))
    let decodedNamed = try decoder.decode(AgentSession.self, from: Data(legacyNamedJSON.utf8))
    precondition(decodedDefault.titleSource == .default)
    precondition(decodedNamed.titleSource == .user)

    let store = AgentSessionStore(appSupport: root)
    var invalidated: [String?] = []
    store.onTitleInvalidated = { invalidated.append($0) }

    // Background session applyGeneratedTitle preserves updatedAt and updates index.json
    let sessionA = store.currentSession.id
    precondition(store.currentSession.submit("第一句长问题", replacing: nil, consuming: []))
    store.deriveTitleIfNeeded(from: "第一句长问题")
    store.saveCurrentSession()
    let originalUpdatedA = store.currentSession.updatedAt

    store.createNewSession()
    let sessionB = store.currentSession.id
    precondition(sessionB != sessionA)
    precondition(store.applyGeneratedTitle("精炼后的 A 标题", for: sessionA))
    let reloadedA = try decoder.decode(AgentSession.self, from: Data(contentsOf: dir.appendingPathComponent("\(sessionA).json")))
    precondition(reloadedA.title == "精炼后的 A 标题" && reloadedA.titleSource == .generated)
    precondition(reloadedA.updatedAt == originalUpdatedA)
    let indexItems = try decoder.decode([AgentSessionSummary].self, from: Data(contentsOf: dir.appendingPathComponent("index.json")))
    precondition(indexItems.first(where: { $0.id == sessionA })?.title == "精炼后的 A 标题")

    // Deleted session must not resurrect
    store.deleteSession(id: sessionA)
    precondition(invalidated.last == sessionA)
    precondition(!store.applyGeneratedTitle("不应复活", for: sessionA))
    precondition(!fm.fileExists(atPath: dir.appendingPathComponent("\(sessionA).json").path))

    // Empty session renamed back to "新对话" returns to .default; non-empty stays .user
    store.renameSession(id: sessionB, title: "用户命名 B")
    precondition(store.currentSession.titleSource == .user)
    precondition(!store.applyGeneratedTitle("不应覆盖用户命名", for: sessionB))
    store.renameSession(id: sessionB, title: "新对话")
    precondition(store.currentSession.titleSource == .default)
    precondition(store.placeholderID == sessionB)

    precondition(store.currentSession.submit("非空内容", replacing: nil, consuming: []))
    store.saveCurrentSession()
    store.renameSession(id: sessionB, title: "新对话")
    precondition(store.currentSession.titleSource == .user)
    precondition(!store.applyGeneratedTitle("非空改名后也不覆盖", for: sessionB))

    store.clearAllSessions()
    precondition(invalidated.last == .some(nil))
    print("PASS auxiliary HTTP protocol and title persistence")
}

try await checkTitleAuxiliaryAndPersistence()
