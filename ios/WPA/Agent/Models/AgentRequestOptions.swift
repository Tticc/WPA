import Foundation

enum AgentEffort: String, CaseIterable, Codable, Sendable {
    case low, medium, high

    var label: String {
        switch self {
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    static let knownLevels = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    func mapped(to levels: [String]) -> String? {
        let ordered = Self.knownLevels.filter(levels.contains)
        if ordered == ["low", "high", "max"] { return self == .low ? "low" : (self == .medium ? "high" : "max") }
        if ordered.contains(rawValue) { return rawValue }
        switch self {
        case .low: return ordered.first
        case .medium: return ordered.isEmpty ? nil : ordered[ordered.count / 2]
        case .high: return ordered.last
        }
    }
}

extension AgentConfig {
    func requestOptions(for model: String) -> AgentRequestOptions {
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let deepSeek = name.hasPrefix("deepseek-") || preset == .deepseek
        let levels = catalog.first { $0.id == model }?.levels
        let fixed = ["gpt-3", "gpt-4", "chatgpt-4", "deepseek-chat", "deepseek-coder", "gpt-5-chat"]
            .contains { name.hasPrefix($0) }
        let reasoningOnly = name.hasPrefix("deepseek-r1") || name == "deepseek-reasoner"
        let thinking = deepSeek && !reasoningOnly && (!fixed || levels != nil) && levels != []
        let value: String?
        if let levels {
            value = effort.mapped(to: levels)
        } else if fixed || reasoningOnly {
            value = nil
        } else if thinking {
            // DeepSeek 的原生三档是 low/high/max，medium 和 high 是同一档。
            value = effort.mapped(to: ["low", "high", "max"])
        } else {
            // CPA 和本地服务可以使用任意别名；明确拒绝此参数时再按模型降级。
            value = effort.rawValue
        }
        let noSampling = thinking || reasoningOnly || name.hasPrefix("gpt-5") ||
            ["o1", "o3", "o4"].contains { name.hasPrefix($0) }
        return AgentRequestOptions(effort: value, thinking: thinking, replayReasoning: thinking || reasoningOnly,
                                   temperature: noSampling ? nil : temperature, streamUsage: streamEnabled)
    }
}

struct AgentRequestOptions: Sendable {
    let effort: String?
    let thinking: Bool
    let replayReasoning: Bool
    let temperature: Double?
    let streamUsage: Bool
    var disabled = Set<String>()

    var fields: [String: Any] {
        var result: [String: Any] = [:]
        if streamUsage && !disabled.contains("stream_options") {
            result["stream_options"] = ["include_usage": true]
        }
        if let effort, !disabled.contains("reasoning_effort") { result["reasoning_effort"] = effort }
        if thinking, !disabled.contains("thinking") { result["thinking"] = ["type": "enabled"] }
        if let temperature, !disabled.contains("temperature") { result["temperature"] = temperature }
        return result
    }

    mutating func downgrade(status: Int, message: String) -> Bool {
        guard [400, 422].contains(status) else { return false }
        let text = message.lowercased()
        let rejection = ["unsupported", "not supported", "does not support", "not allowed", "unknown", "unrecognized",
                         "unexpected", "not permitted", "invalid", "only supports", "extra_forbidden", "不支持", "无效"]
        guard rejection.contains(where: text.contains) else { return false }
        if fields["stream_options"] != nil && (text.contains("stream_options") || text.contains("include_usage")) {
            return disabled.insert("stream_options").inserted
        }
        for field in ["reasoning_effort", "thinking", "temperature"] where fields[field] != nil && text.contains(field) {
            return disabled.insert(field).inserted
        }
        return false
    }
}
