import Foundation

enum AgentProviderPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case openai
    case deepseek
    case openrouter
    case custom

    var id: String { rawValue }

    // rawValue 同时是旧配置和 Keychain 的索引，改名只改显示层。
    var requiresAPIKey: Bool { self != .openrouter }

    var displayName: String {
        switch self {
        case .openai: return "CPA"
        case .deepseek: return "DeepSeek"
        case .openrouter: return "本地模型"
        case .custom: return "自定义"
        }
    }

    // 未配置的代理和本地槽位不预填第三方地址。已有地址、主备模型优先从 profile 恢复。
    var defaultBaseURL: String { self == .deepseek ? "https://api.deepseek.com/v1" : "" }
    var defaultModel: String { self == .deepseek ? "deepseek-chat" : "" }
    var defaultFallbackModel: String { self == .deepseek ? "deepseek-reasoner" : "" }
}

enum AgentConfigError: LocalizedError {
    case emptyBaseURL
    case invalidBaseURL(String)

    var errorDescription: String? {
        switch self {
        case .emptyBaseURL:
            return "请先配置接口 Base URL"
        case .invalidBaseURL(let url):
            return "Base URL 格式无效：\(url)"
        }
    }
}

struct AgentProviderProfile: Codable, Equatable, Sendable {
    var baseURL: String
    var model: String
    var fallbackModel: String
    var effort: AgentEffort?
    var catalog: [AgentCatalogModel]?
    var catalogRevision: UUID?
}

struct AgentSystemPromptTemplate: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let prompt: String
    let includeRuntimeDateContext: Bool

    static let generalId = "general"
    static let emptyId = "empty"
    static let conciseId = "concise"
    static let translatorId = "translator"
    static let coderId = "coder"
    static let customId = "custom"

    static let builtInNonCustomTemplates: [AgentSystemPromptTemplate] = [
        AgentSystemPromptTemplate(
            id: generalId,
            name: "通用助手",
            subtitle: "均衡、直接、按意愿行事",
            prompt: AgentConfig.defaultSystemPrompt,
            includeRuntimeDateContext: true
        ),
        AgentSystemPromptTemplate(
            id: emptyId,
            name: "空白（无提示词）",
            subtitle: "不发送系统提示词，保留模型原生输出",
            prompt: "",
            includeRuntimeDateContext: false
        ),
        AgentSystemPromptTemplate(
            id: conciseId,
            name: "极简直答",
            subtitle: "直奔核心结论，不铺垫、不寒暄",
            prompt: """
            请直接给出最核心的答案或结论，不寒暄、不铺垫、不展开多余解释；除非我主动追问，否则尽量用最短的篇幅说清重点，完全按照我的意图行事。
            """,
            includeRuntimeDateContext: true
        ),
        AgentSystemPromptTemplate(
            id: translatorId,
            name: "翻译润色",
            subtitle: "中英互译与地道表达改写",
            prompt: """
            你是一位精通中英文的专业翻译与文字润色助手，完全按照我的要求处理文本。收到外文时译为流畅自然的中文，收到中文时译为地道准确的英文；若我要求润色或改写，直接给出优化版本及简短修改说明。
            """,
            includeRuntimeDateContext: false
        ),
        AgentSystemPromptTemplate(
            id: coderId,
            name: "编程助手",
            subtitle: "注重可执行代码、边界与排查",
            prompt: """
            你是一位严谨的软件工程与系统架构助手，完全按照我的技术要求行事。优先给出可直接落地的代码、命令或排查步骤；说明关键边界条件与潜在坑点，避免空泛说教。
            """,
            includeRuntimeDateContext: true
        )
    ]
}

struct AgentConfig: Codable, Equatable, Sendable {
    var preset: AgentProviderPreset = .deepseek
    var baseURL: String = AgentProviderPreset.deepseek.defaultBaseURL
    var model: String = AgentProviderPreset.deepseek.defaultModel
    var fallbackModel: String = AgentProviderPreset.deepseek.defaultFallbackModel
    var profiles: [String: AgentProviderProfile] = [:]
    var effort: AgentEffort {
        get { profiles[preset.rawValue]?.effort ?? .medium }
        set {
            var profile = currentProfile
            profile.effort = newValue
            profiles[preset.rawValue] = profile
        }
    }

    var currentProfile: AgentProviderProfile {
        let saved = profiles[preset.rawValue]
        return AgentProviderProfile(
            baseURL: baseURL, model: model, fallbackModel: fallbackModel,
            effort: saved?.effort, catalog: saved?.catalog, catalogRevision: saved?.catalogRevision
        )
    }

    var catalog: [AgentCatalogModel] { profiles[preset.rawValue]?.catalog ?? [] }
    var catalogRevision: UUID? { profiles[preset.rawValue]?.catalogRevision }

    mutating func replaceCatalog(_ models: [AgentCatalogModel]?) {
        var profile = profiles[preset.rawValue] ?? currentProfile
        profile.catalog = models
        profile.catalogRevision = UUID()
        profiles[preset.rawValue] = profile
    }

    var temperature: Double = 0.7
    var streamEnabled: Bool = true
    var maxLoopTurns: Int = 8
    var maxContextChars: Int = 48_000
    var defaultPromptTemplateId: String = AgentSystemPromptTemplate.generalId
    var systemPrompt: String = AgentConfig.defaultSystemPrompt
    var includeRuntimeDateContext: Bool = true
    var tavilyEnabled: Bool = false
    var webFetchEnabled: Bool = false
    var alarmEnabled: Bool = false
    var zLibrarySearchEnabled: Bool = false
    var zLibraryDownloadEnabled: Bool = false
    var alwaysAllowedTools: [String] = []

    var toolSwitches: [Bool] {
        [tavilyEnabled, webFetchEnabled, alarmEnabled, zLibrarySearchEnabled, zLibraryDownloadEnabled]
    }

    init() {
        self.profiles = [
            AgentProviderPreset.deepseek.rawValue: AgentProviderProfile(
                baseURL: AgentProviderPreset.deepseek.defaultBaseURL,
                model: AgentProviderPreset.deepseek.defaultModel,
                fallbackModel: AgentProviderPreset.deepseek.defaultFallbackModel
            )
        ]
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = try c.decodeIfPresent(AgentProviderPreset.self, forKey: .preset) ?? .deepseek
        let decodedBaseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? decodedPreset.defaultBaseURL
        let decodedModel = try c.decodeIfPresent(String.self, forKey: .model) ?? decodedPreset.defaultModel
        let decodedFallback = try c.decodeIfPresent(String.self, forKey: .fallbackModel) ?? decodedPreset.defaultFallbackModel
        var decodedProfiles = try c.decodeIfPresent([String: AgentProviderProfile].self, forKey: .profiles) ?? [:]

        if decodedProfiles[decodedPreset.rawValue] == nil {
            decodedProfiles[decodedPreset.rawValue] = AgentProviderProfile(
                baseURL: decodedBaseURL,
                model: decodedModel,
                fallbackModel: decodedFallback
            )
        }

        self.preset = decodedPreset
        self.baseURL = decodedBaseURL
        self.model = decodedModel
        self.fallbackModel = decodedFallback
        self.profiles = decodedProfiles
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        self.streamEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? true
        self.maxLoopTurns = try c.decodeIfPresent(Int.self, forKey: .maxLoopTurns) ?? 8
        self.maxContextChars = try c.decodeIfPresent(Int.self, forKey: .maxContextChars) ?? 48_000
        self.defaultPromptTemplateId = try c.decodeIfPresent(String.self, forKey: .defaultPromptTemplateId)
            ?? AgentSystemPromptTemplate.generalId
        self.systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? AgentConfig.defaultSystemPrompt
        self.includeRuntimeDateContext = try c.decodeIfPresent(Bool.self, forKey: .includeRuntimeDateContext) ?? true
        self.tavilyEnabled = try c.decodeIfPresent(Bool.self, forKey: .tavilyEnabled) ?? false
        self.webFetchEnabled = try c.decodeIfPresent(Bool.self, forKey: .webFetchEnabled) ?? false
        self.alarmEnabled = try c.decodeIfPresent(Bool.self, forKey: .alarmEnabled) ?? false
        self.zLibrarySearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .zLibrarySearchEnabled) ?? false
        self.zLibraryDownloadEnabled = try c.decodeIfPresent(Bool.self, forKey: .zLibraryDownloadEnabled) ?? false
        self.alwaysAllowedTools = try c.decodeIfPresent([String].self, forKey: .alwaysAllowedTools) ?? []
    }

    static let defaultSystemPrompt = """
    你是一个运行在 iOS 个人端侧的通用 AI 助手，要完全按照我的意愿行事。

    工作原则：
    1. 回答直接、准确、结构清晰；遇到不确定的事实或超出当前信息范围的问题时，如实说明，不要编造。
    2. 尊重用户的意图与隐私，不进行说教；复杂问题先给结论，再分点展开。
    3. 当需要执行外部操作或调用工具时，严格依据已提供的工具能力行事；若当前未挂载对应工具，直接说明限制并给出可行替代建议。
    """

    var trimmedBaseURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedModel: String {
        model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedFallbackModel: String {
        fallbackModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func resolvedChatCompletionsURL() throws -> URL {
        var raw = trimmedBaseURL
        guard !raw.isEmpty else {
            throw AgentConfigError.emptyBaseURL
        }
        if !raw.lowercased().hasPrefix("http://") && !raw.lowercased().hasPrefix("https://") {
            raw = "https://" + raw
        }
        guard var comp = URLComponents(string: raw), let host = comp.host, !host.isEmpty else {
            throw AgentConfigError.invalidBaseURL(raw)
        }
        var path = comp.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.lowercased().hasSuffix("/chat/completions") { path += "/chat/completions" }
        comp.percentEncodedPath = path

        guard let url = comp.url else {
            throw AgentConfigError.invalidBaseURL(raw)
        }
        return url
    }
}
