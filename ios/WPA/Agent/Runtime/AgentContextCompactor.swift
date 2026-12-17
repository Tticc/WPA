import Foundation

struct AgentCompactionResult: Sendable {
    let messagesForRequest: [AgentMessage]
    let updatedSummary: String?
    let didCompact: Bool
}

/// 参考 learn-agent Ch8：控制上下文窗口预算，确保 tool_calls 与 tool 结果配对不被拆散。
struct AgentContextCompactor: Sendable {
    private static let maxSummaryChars = 2_000

    func compactIfNeeded(
        messages: [AgentMessage],
        existingSummary: String?,
        maxChars: Int
    ) -> AgentCompactionResult {
        let budget = max(4_000, maxChars)
        let units = groupIntoAtomicUnits(messages)
        guard !units.isEmpty else {
            return AgentCompactionResult(messagesForRequest: [], updatedSummary: existingSummary, didCompact: false)
        }

        var keptUnits: [[AgentMessage]] = []
        var usedChars = 0

        for unit in units.reversed() {
            let cost = unitCharCount(unit)
            if !keptUnits.isEmpty && usedChars + cost > budget {
                break
            }
            keptUnits.append(unit)
            usedChars += cost
        }

        keptUnits.reverse()
        let keptFlat = keptUnits.flatMap { $0 }
        let droppedCount = messages.count - keptFlat.count

        guard droppedCount > 0 else {
            return AgentCompactionResult(
                messagesForRequest: keptFlat,
                updatedSummary: existingSummary,
                didCompact: false
            )
        }

        let droppedMessages = Array(messages.prefix(droppedCount))
        let digest = buildDigest(existingSummary: existingSummary, droppedMessages: droppedMessages)
        return AgentCompactionResult(
            messagesForRequest: keptFlat,
            updatedSummary: digest,
            didCompact: true
        )
    }

    private func groupIntoAtomicUnits(_ messages: [AgentMessage]) -> [[AgentMessage]] {
        var units: [[AgentMessage]] = []
        var idx = 0
        while idx < messages.count {
            let msg = messages[idx]
            if msg.role == .assistant && !msg.toolCalls.isEmpty {
                var group = [msg]
                var next = idx + 1
                while next < messages.count && messages[next].role == .tool {
                    group.append(messages[next])
                    next += 1
                }
                units.append(group)
                idx = next
            } else {
                units.append([msg])
                idx += 1
            }
        }
        return units
    }

    private func unitCharCount(_ unit: [AgentMessage]) -> Int {
        unit.reduce(0) { sum, msg in
            let toolArgsChars = msg.toolCalls.reduce(0) { $0 + $1.name.count + $1.arguments.count }
            return sum + msg.content.count + toolArgsChars + 24
        }
    }

    private func buildDigest(existingSummary: String?, droppedMessages: [AgentMessage]) -> String {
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
