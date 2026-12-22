import Foundation

/// 预算单位为 Token，界面与请求使用相同的消息范围、工具定义和推理回传规则。
struct AgentContextCompactor: Sendable {
    static let limit = 128 * 1024
    static let threshold = (limit * 8 + 9) / 10
    static let maxSummaryChars = 2_000

    let replayReasoning: Bool
    let overhead: Int
    let adjustment: Int

    init(config: AgentConfig, snapshot: AgentToolRegistrySnapshot, session: AgentSession) {
        replayReasoning = !snapshot.isEmpty && config.requestOptions(for: config.trimmedModel).replayReasoning
        adjustment = session.adjustmentModel == config.trimmedModel ? session.promptAdjustment ?? 0 : 0
        if !snapshot.isEmpty, let data = try? JSONSerialization.data(withJSONObject: snapshot.openAIToolsPayload()) {
            overhead = AgentSession.estimateTokens(for: String(decoding: data, as: UTF8.self))
        } else {
            overhead = 0
        }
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

    func used(_ estimate: Int) -> Int { max(0, estimate + adjustment) }

    // 只在用户提问前切分。最近一轮即使超出目标，也不拆散提问、工具调用及结果。
    func split(_ messages: [AgentMessage], total: Int, manual: Bool) -> Int? {
        guard manual || total >= Self.threshold else { return nil }
        let target = manual ? total * 3 / 10 : Self.limit / 2
        var remaining = total
        var cut: Int?
        for (i, message) in messages.enumerated() {
            if i > 0 && message.role == .user {
                cut = i
                if remaining + Self.maxSummaryChars <= target { break }
            }
            remaining -= cost(message)
        }
        return cut
    }

    static func isOverflow(_ error: Error) -> Bool {
        let failure = error as? AgentLLMHTTPFailure
        let text = [failure?.errorCode, failure?.rawMessage, error.localizedDescription]
            .compactMap { $0 }.joined(separator: " ").lowercased()
        return ["context_length_exceeded", "maximum context length", "context window exceeded",
                "context length exceeded", "prompt is too long", "input is too long",
                "上下文超限", "上下文长度超过", "超过最大上下文"].contains { text.contains($0) }
    }

    func buildDigest(existingSummary: String?, droppedMessages: [AgentMessage]) -> String {
        var lines: [String] = []
        if let existing = existingSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            lines.append(existing)
        }

        for msg in droppedMessages {
            switch msg.role {
            case .user:
                let snippet = singleLineSnippet(msg.content, limit: 120)
                if !snippet.isEmpty {
                    lines.append("- 用户：\(snippet)")
                }
            case .assistant:
                let snippet = singleLineSnippet(msg.content, limit: 140)
                if !snippet.isEmpty {
                    lines.append("- 助手：\(snippet)")
                } else if !msg.toolCalls.isEmpty {
                    let names = msg.toolCalls.map(\.name).joined(separator: ", ")
                    lines.append("- 助手调用工具：\(names)")
                }
            case .tool, .system:
                break
            }
        }

        let combined = lines.joined(separator: "\n")
        if combined.count <= Self.maxSummaryChars {
            return combined
        }
        return "…" + String(combined.suffix(Self.maxSummaryChars))
    }

    private func singleLineSnippet(_ text: String, limit: Int) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }
}
