import Foundation

/// 只缓存本次运行中可核对的请求。重启后不复用旧版会话持久化的固定差值。
struct AgentPromptBaseline: Sendable {
    let model: String
    let config: AgentConfig
    let boundary: String?
    let prefix: [AgentMessage]
    let estimated: Int
    let measured: Int
    let tools: Data?
    let system: String

    func used(_ local: Int, messages: [AgentMessage], prompt: String, config: AgentConfig,
              boundary: String?, tools: Data?) -> Int {
        guard model == config.trimmedModel, self.config == config, self.boundary == boundary,
              self.tools == tools, self.system == prompt, messages.starts(with: prefix) else { return local }
        return max(0, measured + (local - estimated))
    }
}

/// 预算单位为 Token，界面与请求使用相同的消息范围、工具定义和推理回传规则。
struct AgentContextCompactor: Sendable {
    static let limit = 128 * 1024
    static let threshold = (limit * 8 + 9) / 10
    static let outputReserve = 8 * 1024
    static let inputLimit = limit - outputReserve
    static let automaticTarget = limit / 4

    static func summaryLimit(_ size: Int) -> Int {
        switch size {
        case ..<(10 * 1024): return 1024
        case ..<(30 * 1024): return 2048
        case ..<(60 * 1024): return 4096
        default: return 8192
        }
    }

    let config: AgentConfig
    let tools: Data?
    let overhead: Int
    let replayReasoning: Bool

    init(config: AgentConfig, snapshot: AgentToolRegistrySnapshot) {
        self.config = config
        replayReasoning = !snapshot.isEmpty && config.requestOptions(for: config.trimmedModel).replayReasoning
        tools = snapshot.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: snapshot.openAIToolsPayload(),
                                                                    options: [.sortedKeys])
        overhead = tools.map { AgentSession.estimateTokens(for: String(decoding: $0, as: UTF8.self)) } ?? 0
    }

    func cost(_ message: AgentMessage) -> Int {
        var tokens = 5 + AgentSession.estimateTokens(for: message.content)
        if replayReasoning && message.role == .assistant {
            tokens += AgentSession.estimateTokens(for: message.reasoning)
        }
        for call in message.toolCalls {
            tokens += 12 + AgentSession.estimateTokens(for: call.name + call.arguments + call.id)
        }
        if let id = message.toolCallId { tokens += AgentSession.estimateTokens(for: id) }
        return tokens
    }

    func estimate(_ messages: [AgentMessage], prompt: String) -> Int {
        messages.reduce(overhead + 5 + AgentSession.estimateTokens(for: prompt)) { $0 + cost($1) }
    }

    struct Plan {
        let cut: Int
        let summaryTokens: Int
        let target: Int
    }

    // 只在用户提问前切分。最近一轮即使超出目标，也不拆散提问、工具调用及结果。
    func plan(_ messages: [AgentMessage], total: Int, withoutSummary: Int, prior: String?,
              manual: Bool) throws -> Plan? {
        guard manual || total >= Self.threshold else { return nil }
        let target = manual ? total / 5 : Self.automaticTarget
        var remaining = withoutSummary
        var fixed = withoutSummary
        var source = AgentSession.estimateTokens(for: prior ?? "")
        var best: Plan?
        for (i, message) in messages.enumerated() {
            if i > 0 && message.role == .user {
                fixed = remaining
                let allowance = Self.summaryLimit(source)
                best = Plan(cut: i, summaryTokens: allowance, target: target)
                if remaining + allowance <= target { return best }
            }
            let size = cost(message)
            remaining -= size
            source += size
        }
        guard fixed <= Self.inputLimit else { throw AgentSummaryError.tooLarge }
        return best
    }

    static func isOverflow(_ error: Error) -> Bool {
        let failure = error as? AgentLLMHTTPFailure
        if let failure, failure.isQuotaExhausted || [401, 403, 429].contains(failure.statusCode) { return false }
        let text = [failure?.errorCode, failure?.rawMessage, error.localizedDescription]
            .compactMap { $0 }.joined(separator: " ").lowercased()
        return ["context_length_exceeded", "maximum context length", "context window exceeded",
                "context length exceeded", "prompt is too long", "input is too long",
                "上下文超限", "上下文长度超过", "超过最大上下文"].contains { text.contains($0) }
    }
}
