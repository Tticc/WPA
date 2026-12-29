import Foundation

struct AgentSessionTokenStats: Equatable, Sendable {
    let promptTokens: Int
    let completionTokens: Int
    let isEstimated: Bool

    var formattedSummary: String {
        let prefix = isEstimated ? "~" : ""
        return "输入 \(prefix)\(Self.formatCount(promptTokens)) · 输出 \(prefix)\(Self.formatCount(completionTokens))"
    }

    static func formatCount(_ count: Int) -> String {
        let n = max(0, count)
        if n >= 1_000_000_000 {
            return String(format: "%.1fB", Double(n) / 1_000_000_000.0)
        }
        if n >= 1_000_000 {
            return String(format: "%.1fM", Double(n) / 1_000_000.0)
        }
        if n >= 1_000 {
            return String(format: "%.1fk", Double(n) / 1_000.0)
        }
        return "\(n)"
    }
}

struct AgentSessionSummary: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var title: String
    var updatedAt: TimeInterval
    var messageCount: Int
    var preview: String

    var relativeTimeText: String {
        guard updatedAt > 0 else { return "" }
        let diff = max(0, Int(Date().timeIntervalSince1970 - updatedAt))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86_400 { return "\(diff / 3600) 小时前" }
        if diff < 86_400 * 30 { return "\(diff / 86_400) 天前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd"
        return df.string(from: Date(timeIntervalSince1970: updatedAt))
    }
}

enum AgentSessionTitleSource: String, Codable, Equatable, Sendable {
    case `default`
    case fallback
    case generated
    case user
}

struct AgentSession: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var title: String
    var titleSource: AgentSessionTitleSource
    let createdAt: TimeInterval
    var updatedAt: TimeInterval
    var messages: [AgentMessage]
    var queuedMessages: [AgentQueuedMessage] = []
    // nil 表示没有手动停止的任务。空集合表示任务可继续，但没有随它自动发送的消息。
    var stoppedAutomaticIDs: Set<String>?
    var compactedSummary: String?
    var compactedThroughID: String?
    var compactionCount = 0

    // 旧版摘要没有边界，下一次请求从完整本地记录重新计算。
    var contextStart: Int {
        guard compactedSummary?.isEmpty == false, let compactedThroughID,
              let index = messages.firstIndex(where: { $0.id == compactedThroughID }) else { return 0 }
        return index + 1
    }

    var activeSummary: String? { contextStart > 0 ? compactedSummary : nil }
    var systemPromptId: String
    var systemPromptName: String
    var systemPromptText: String
    var includeRuntimeContext: Bool

    init(
        id: String = UUID().uuidString,
        title: String = "新对话",
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        messages: [AgentMessage] = [],
        compactedSummary: String? = nil,
        systemPromptId: String = AgentSystemPromptTemplate.generalId,
        systemPromptName: String = "通用助手",
        systemPromptText: String = AgentConfig.defaultSystemPrompt,
        includeRuntimeContext: Bool = true,
        titleSource: AgentSessionTitleSource? = nil
    ) {
        self.id = id
        self.title = title
        self.titleSource = titleSource ?? (title == "新对话" ? .default : .user)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.compactedSummary = compactedSummary
        self.systemPromptId = systemPromptId
        self.systemPromptName = systemPromptName
        self.systemPromptText = systemPromptText
        self.includeRuntimeContext = includeRuntimeContext
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "新对话"
        if let decodedSource = try c.decodeIfPresent(AgentSessionTitleSource.self, forKey: .titleSource) {
            titleSource = decodedSource
        } else {
            titleSource = (title == "新对话") ? .default : .user
        }
        createdAt = try c.decodeIfPresent(TimeInterval.self, forKey: .createdAt) ?? Date().timeIntervalSince1970
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? createdAt
        messages = try c.decodeIfPresent([AgentMessage].self, forKey: .messages) ?? []
        queuedMessages = try c.decodeIfPresent([AgentQueuedMessage].self, forKey: .queuedMessages) ?? []
        stoppedAutomaticIDs = try c.decodeIfPresent(Set<String>.self, forKey: .stoppedAutomaticIDs)
        compactedSummary = try c.decodeIfPresent(String.self, forKey: .compactedSummary)
        compactedThroughID = try c.decodeIfPresent(String.self, forKey: .compactedThroughID)
        compactionCount = try c.decodeIfPresent(Int.self, forKey: .compactionCount) ?? 0
        systemPromptId = try c.decodeIfPresent(String.self, forKey: .systemPromptId) ?? AgentSystemPromptTemplate.generalId
        systemPromptName = try c.decodeIfPresent(String.self, forKey: .systemPromptName) ?? "通用助手"
        systemPromptText = try c.decodeIfPresent(String.self, forKey: .systemPromptText) ?? AgentConfig.defaultSystemPrompt
        includeRuntimeContext = try c.decodeIfPresent(Bool.self, forKey: .includeRuntimeContext) ?? true
    }

    mutating func applyPromptTemplate(_ template: AgentSystemPromptTemplate) {
        guard messages.isEmpty else { return }
        systemPromptId = template.id
        systemPromptName = template.name
        systemPromptText = template.prompt
        includeRuntimeContext = template.includeRuntimeDateContext
    }

    var visibleMessages: [AgentMessage] {
        messages.filter { $0.role == .user || $0.role == .assistant }
    }

    var tokenStats: AgentSessionTokenStats {
        var recordedPrompt = 0
        var recordedCompletion = 0
        var hasRecordedUsage = false

        for msg in messages {
            if let usage = msg.usage {
                recordedPrompt += max(0, usage.promptTokens)
                recordedCompletion += max(0, usage.completionTokens)
                if usage.promptTokens > 0 || usage.completionTokens > 0 || usage.totalTokens > 0 {
                    hasRecordedUsage = true
                }
            }
        }

        if hasRecordedUsage {
            return AgentSessionTokenStats(
                promptTokens: recordedPrompt,
                completionTokens: recordedCompletion,
                isEstimated: false
            )
        }

        if messages.isEmpty {
            return AgentSessionTokenStats(promptTokens: 0, completionTokens: 0, isEstimated: false)
        }

        var estPrompt = Self.estimateTokens(for: systemPromptText)
        var estCompletion = 0
        for msg in messages {
            switch msg.role {
            case .user, .tool, .system:
                estPrompt += Self.estimateTokens(for: msg.content)
            case .assistant:
                estCompletion += Self.estimateTokens(for: msg.content)
                estCompletion += Self.estimateTokens(for: msg.reasoning)
                for call in msg.toolCalls {
                    estCompletion += Self.estimateTokens(for: call.name)
                    estCompletion += Self.estimateTokens(for: call.arguments)
                }
            }
        }
        return AgentSessionTokenStats(
            promptTokens: estPrompt,
            completionTokens: estCompletion,
            isEstimated: true
        )
    }

    static func estimateTokens(for text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        var weight = 0.0
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v)
                || (0xFF00...0xFFEF).contains(v) {
                weight += 0.75
            } else {
                weight += 0.25
            }
        }
        return max(1, Int(weight.rounded()))
    }

    func makeSummary() -> AgentSessionSummary {
        let lastPreview = visibleMessages.last?.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let snippet = lastPreview.count > 60 ? String(lastPreview.prefix(60)) + "…" : lastPreview
        return AgentSessionSummary(
            id: id,
            title: title,
            updatedAt: updatedAt,
            messageCount: visibleMessages.count,
            preview: snippet
        )
    }
}
