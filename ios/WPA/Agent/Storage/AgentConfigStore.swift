import Foundation
import SwiftUI

@MainActor
final class AgentConfigStore: ObservableObject {
    private static let configDefaultsKey = "wpa_agent_config_v1"

    @Published var config: AgentConfig {
        didSet {
            if !isSwitchingPreset {
                let key = config.preset.rawValue
                let activeProfile = AgentProviderProfile(
                    baseURL: config.baseURL,
                    model: config.model,
                    fallbackModel: config.fallbackModel
                )
                if config.profiles[key] != activeProfile {
                    config.profiles[key] = activeProfile
                }
            }
            persistConfig()
        }
    }

    @Published private(set) var currentAPIKey: String = ""
    @Published private(set) var tavilyAPIKey: String = ""
    private var isSwitchingPreset: Bool = false

    private static let tavilyKeyAccount = "apikey.tavily"

    init() {
        let loaded = Self.loadConfig()
        self.config = loaded
        self.currentAPIKey = AgentKeychainStore.read(account: Self.keyAccount(for: loaded.preset))
        self.tavilyAPIKey = AgentKeychainStore.read(account: Self.tavilyKeyAccount)
    }

    var hasValidConfiguration: Bool {
        !config.trimmedBaseURL.isEmpty
            && !config.trimmedModel.isEmpty
            && !currentAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isTavilyReady: Bool {
        config.tavilyEnabled
            && !tavilyAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func selectPreset(_ preset: AgentProviderPreset) {
        guard preset != config.preset else { return }
        isSwitchingPreset = true
        let oldKey = config.preset.rawValue
        config.profiles[oldKey] = AgentProviderProfile(
            baseURL: config.baseURL,
            model: config.model,
            fallbackModel: config.fallbackModel
        )
        config.preset = preset
        let saved = config.profiles[preset.rawValue]
        config.baseURL = saved?.baseURL ?? preset.defaultBaseURL
        config.model = saved?.model ?? preset.defaultModel
        config.fallbackModel = saved?.fallbackModel ?? preset.defaultFallbackModel
        isSwitchingPreset = false
        persistConfig()
        currentAPIKey = AgentKeychainStore.read(account: Self.keyAccount(for: preset))
    }

    func updateAPIKey(_ newKey: String) {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        currentAPIKey = trimmed
        AgentKeychainStore.save(trimmed, account: Self.keyAccount(for: config.preset))
    }

    func updateTavilyAPIKey(_ newKey: String) {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        tavilyAPIKey = trimmed
        AgentKeychainStore.save(trimmed, account: Self.tavilyKeyAccount)
    }

    func resetSystemPrompt() {
        config.systemPrompt = AgentConfig.defaultSystemPrompt
    }

    var allPromptTemplates: [AgentSystemPromptTemplate] {
        var list = AgentSystemPromptTemplate.builtInNonCustomTemplates
        list.append(
            AgentSystemPromptTemplate(
                id: AgentSystemPromptTemplate.customId,
                name: "自定义",
                subtitle: "使用设置页编写的专属系统提示词",
                prompt: config.systemPrompt,
                includeRuntimeDateContext: config.includeRuntimeDateContext
            )
        )
        return list
    }

    func promptTemplate(for id: String) -> AgentSystemPromptTemplate {
        allPromptTemplates.first(where: { $0.id == id })
            ?? allPromptTemplates.first!
    }

    func resolvedDefaultPromptTemplate() -> AgentSystemPromptTemplate {
        promptTemplate(for: config.defaultPromptTemplateId)
    }

    private static func keyAccount(for preset: AgentProviderPreset) -> String {
        "apikey.\(preset.rawValue)"
    }

    private func persistConfig() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
    }

    private static let legacyDefaultSystemPrompt = """
    你是一个运行在 iOS 个人端侧的通用 AI 助手。

    工作原则：
    1. 默认使用简体中文交流，除非用户明确要求使用其他语言。
    2. 回答直接、准确、结构清晰；遇到不确定的事实或超出当前信息范围的问题时，如实说明，不要编造。
    3. 尊重用户的意图与隐私，不进行说教；复杂问题先给结论，再分点展开。
    4. 当需要执行外部操作或调用工具时，严格依据已提供的工具能力行事；若当前未挂载对应工具，直接说明限制并给出可行替代建议。
    """

    private static func loadConfig() -> AgentConfig {
        guard let data = UserDefaults.standard.data(forKey: configDefaultsKey),
              var decoded = try? JSONDecoder().decode(AgentConfig.self, from: data) else {
            return AgentConfig()
        }
        if decoded.systemPrompt == legacyDefaultSystemPrompt {
            decoded.systemPrompt = AgentConfig.defaultSystemPrompt
        }
        return decoded
    }
}
