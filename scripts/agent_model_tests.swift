@MainActor enum AgentKeychainStore {
    static var keys: [String: String] = [:]
    static func read(account: String) -> String { keys[account] ?? "" }
    static func save(_ value: String, account: String) { keys[account] = value }
}

@MainActor func checkProfiles() throws {
    let legacy = Data(#"{"preset":"openai","baseURL":"https://proxy.test/v1","model":"old","fallbackModel":"backup","profiles":{"openrouter":{"baseURL":"http://host.local:11434","model":"local","fallbackModel":""}}}"#.utf8)
    let defaults = UserDefaults.standard
    let key = "wpa_agent_config_v1"
    let original = defaults.data(forKey: key)
    defer { defaults.set(original, forKey: key) }
    defaults.set(legacy, forKey: key)
    AgentKeychainStore.keys["apikey.openai"] = "existing"
    let store = AgentConfigStore()
    precondition(store.currentAPIKey == "existing" && store.config.model == "old")
    store.selectPreset(.openrouter)
    precondition(store.config.model == "local" && store.currentAPIKey.isEmpty)
    precondition(store.hasValidConfiguration, "Local servers must not require a key")
    precondition(store.config.effort == .medium)
    store.config.effort = .low
    store.config.replaceCatalog([AgentCatalogModel(id: "local", levels: nil)])
    store.selectPreset(.openai)
    precondition(store.config.effort == .medium && store.config.catalog.isEmpty)
    precondition(store.currentAPIKey == "existing" && store.config.fallbackModel == "backup")
    store.config.effort = .high
    store.config.temperature = 0.2
    let reloaded = AgentConfigStore()
    precondition(reloaded.config.effort == .high && reloaded.config.model == "old")
    reloaded.selectPreset(.openrouter)
    precondition(reloaded.config.effort == .low && reloaded.config.catalog.first?.id == "local")
    reloaded.config.baseURL = "https://example.org/api/v1/chat/completions/?ver=2"
    let url = try reloaded.config.modelsURL()
    precondition(url.absoluteString == "https://example.org/api/v1/models?ver=2")
    precondition(reloaded.config.catalog.isEmpty)
    let list = try AgentCatalogModel.parse(Data(#"{"data":[{"id":"alias","effort":{"supported_levels":["low","high","max"]}}]}"#.utf8))
    reloaded.config.replaceCatalog(list)
    reloaded.config.effort = .medium
    precondition(reloaded.config.requestOptions(for: "alias").effort == "high")
    reloaded.updateAPIKey("new")
    precondition(reloaded.config.catalog.isEmpty)
    reloaded.selectPreset(.custom)
    reloaded.config.baseURL = "proxy.test"
    reloaded.config.model = "gpt-5"
    precondition(!reloaded.hasValidConfiguration)
    precondition(reloaded.config.requestOptions(for: "gpt-5").temperature == nil)
    precondition(reloaded.config.requestOptions(for: "gpt-4o-mini").effort == nil)
    var options = reloaded.config.requestOptions(for: "gpt-5")
    precondition((options.fields["stream_options"] as? [String: Bool])?["include_usage"] == true)
    precondition(options.downgrade(status: 422, message: "unsupported stream_options.include_usage"))
    precondition(options.fields["stream_options"] == nil)
    reloaded.config.streamEnabled = false
    precondition(reloaded.config.requestOptions(for: "gpt-5").fields["stream_options"] == nil)
    precondition(!options.downgrade(status: 429, message: "unsupported reasoning_effort"))
    precondition(!options.downgrade(status: 400, message: "invalid model"))
    let failure = AgentLLMErrorParser.parseEmbeddedError(errorObject: ["status_code": "422", "message": "unknown reasoning_effort"])
    precondition(options.downgrade(status: failure.statusCode, message: failure.parameterError))
    precondition(!options.downgrade(status: failure.statusCode, message: failure.parameterError))
}

func checkNetwork() async throws {
    var config = AgentConfig()
    config.preset = .openrouter
    config.model = "local"
    config.baseURL = "http://127.0.0.1:TEST_PORT"
    config.streamEnabled = false
    let models = try await config.loadModels(key: "")
    precondition(models.map(\.id) == ["local"])
    let client = AgentLLMClient()
    for _ in 0..<2 { _ = try await client.testConnection(config: config, apiKey: "") }
    config.model = "missing"
    config.fallbackModel = "deepseek-flash"
    config.effort = .high
    let tool = AgentToolDefinition(name: "lookup", displayName: "lookup", description: "lookup",
                                   parametersSchema: .object([:]), effect: .readOnly)
    let call = AgentToolCall(id: "call", name: "lookup", arguments: "{}")
    let messages = [AgentMessage(role: .assistant, content: "", reasoning: "history", toolCalls: [call]),
                    AgentMessage(role: .tool, content: "ok", toolCallId: "call")]
    let result = try await client.complete(messages: messages, systemPrompt: "", config: config, apiKey: "test",
                                           toolsSnapshot: AgentToolRegistrySnapshot(definitions: [tool], toolsByName: [:]),
                                           onDelta: { _ in })
    precondition(result.modelUsed == "deepseek-flash")
    let budget = AgentSummaryBudget()
    config.model = "summary-cut"
    config.fallbackModel = ""
    let empty = AgentToolRegistrySnapshot(definitions: [], toolsByName: [:])
    do {
        _ = try await client.complete(messages: messages, systemPrompt: "", config: config, apiKey: "",
                                      toolsSnapshot: empty, summaryBudget: budget, onDelta: { _ in })
        fatalError("accepted length-truncated summary")
    } catch AgentSummaryError.invalid {}
    config.model = "summary-retry"
    config.fallbackModel = "missing"
    for _ in 0..<6 {
        do {
            _ = try await client.complete(messages: messages, systemPrompt: "", config: config, apiKey: "",
                                          toolsSnapshot: empty, summaryBudget: budget, onDelta: { _ in })
            fatalError("unexpected summary success")
        } catch AgentSummaryError.exhausted { break }
        catch is AgentLLMHTTPFailure { continue }
    }
    let count = await budget.count
    precondition(count == 12)
}
@MainActor func checkSessionHistory() throws {
    precondition(AgentSystemPromptTemplate.builtInNonCustomTemplates.map(\.id) == [
        AgentSystemPromptTemplate.emptyId,
        AgentSystemPromptTemplate.conciseId,
        AgentSystemPromptTemplate.generalId,
        AgentSystemPromptTemplate.translatorId,
        AgentSystemPromptTemplate.coderId
    ])
    precondition(AgentConfig().defaultPromptTemplateId == AgentSystemPromptTemplate.emptyId)
    let legacyConfig = try JSONDecoder().decode(AgentConfig.self, from: Data("{}".utf8))
    precondition(legacyConfig.defaultPromptTemplateId == AgentSystemPromptTemplate.emptyId)
    let defaultSession = AgentSession()
    precondition(defaultSession.systemPromptId == AgentSystemPromptTemplate.emptyId
        && defaultSession.systemPromptName == "空白（无提示词）"
        && defaultSession.systemPromptText.isEmpty
        && !defaultSession.includeRuntimeContext)
    let legacySession = try JSONDecoder().decode(AgentSession.self, from: Data("{}".utf8))
    precondition(legacySession.systemPromptId == AgentSystemPromptTemplate.generalId
        && legacySession.systemPromptName == "通用助手"
        && legacySession.includeRuntimeContext)
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let dir = root.appendingPathComponent("WPA/agent/sessions")
    let store = AgentSessionStore(appSupport: root)
    let first = store.currentSession.id
    store.applyPromptTemplateToCurrentEmptySession(AgentSystemPromptTemplate.builtInNonCustomTemplates[0])
    store.createNewSession()
    precondition(store.placeholderID == first && store.summaries.map(\.id) == [first])
    precondition(AgentSessionStore(appSupport: root).placeholderID == first)
    precondition(store.currentSession.submit("你好", replacing: nil, consuming: []))
    store.deriveTitleIfNeeded(from: "你好")
    store.saveCurrentSession()
    precondition(store.summaries.map(\.id) == [first] && store.placeholderID == nil)
    let template = AgentSystemPromptTemplate.builtInNonCustomTemplates[1]
    store.createNewSession(using: template)
    let id = store.currentSession.id
    for _ in 0..<3 {
        store.selectSession(id: first)
        store.saveCurrentSession()
        precondition(store.listedSessions.map(\.id) == [id, first])
        store.createNewSession(using: AgentSystemPromptTemplate.builtInNonCustomTemplates[0])
        precondition(store.currentSession.id == id && store.currentSession.systemPromptId == template.id)
    }
    let reopened = AgentSessionStore(appSupport: root)
    reopened.createNewSession()
    precondition(reopened.currentSession.id == id && reopened.summaries.count == 2)
    store.renameSession(id: id, title: "命名")
    precondition(store.placeholderID == nil)
    store.deleteSession(id: id)
    let old = [AgentSession(updatedAt: 1), AgentSession(updatedAt: 2)]
    var queued = AgentSession()
    queued.queuedMessages = [AgentQueuedMessage(content: "待发")]
    let named = AgentSession(title: "保留")
    let legacy = old + [queued, named, store.currentSession]
    let encoder = JSONEncoder()
    for session in legacy {
        try encoder.encode(session).write(to: dir.appendingPathComponent("\(session.id).json"))
    }
    try encoder.encode(legacy.map { $0.makeSummary() }).write(to: dir.appendingPathComponent("index.json"))
    let restored = AgentSessionStore(appSupport: root)
    precondition(Set(restored.summaries.map(\.id)) == Set([first, queued.id, named.id, old[1].id]))
    precondition(restored.listedSessions.first?.id == old[1].id)
    precondition(!fm.fileExists(atPath: dir.appendingPathComponent("\(old[0].id).json").path))
    restored.selectSession(id: queued.id)
    precondition(restored.currentSession.queuedMessages == queued.queuedMessages)
    restored.currentSession.queuedMessages = []
    restored.saveCurrentSession()
    precondition(restored.currentSession.id == old[1].id && restored.summaries.count == 3)
    restored.selectSession(id: first)
    restored.deleteSession(id: old[1].id)
    precondition(restored.placeholderID == nil)
    restored.createNewSession()
    precondition(restored.placeholderID != nil && restored.placeholderID != old[1].id)
    restored.deleteSession(id: named.id)
    restored.deleteSession(id: first)
    precondition(restored.summaries.count == 1)
    restored.clearAllSessions()
    precondition(restored.placeholderID == restored.currentSession.id && restored.summaries.count == 1)
    precondition(AgentSessionStore(appSupport: root).placeholderID == restored.placeholderID)
}
try await checkSessionHistory()
try await checkProfiles()
try await checkNetwork()
