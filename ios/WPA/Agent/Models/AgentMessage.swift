import Foundation

enum AgentMessageRole: String, Codable, Sendable {
    case system
    case user
    case assistant
    case tool
}

struct AgentToolCall: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var name: String
    var arguments: String

    init(id: String = UUID().uuidString, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

enum AgentToolExecutionStatus: String, Codable, Equatable, Sendable {
    case running
    case succeeded
    case failed
    case denied
}

struct AgentToolCallTrace: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var name: String
    var displayName: String
    var arguments: String
    var resultPreview: String
    var status: AgentToolExecutionStatus
    var durationMs: Int?

    init(
        id: String = UUID().uuidString,
        name: String,
        displayName: String,
        arguments: String,
        resultPreview: String = "",
        status: AgentToolExecutionStatus = .running,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.arguments = arguments
        self.resultPreview = resultPreview
        self.status = status
        self.durationMs = durationMs
    }
}

struct AgentTokenUsage: Codable, Equatable, Sendable {
    let promptTokens: Int
    let completionTokens: Int
    let totalTokens: Int
}

struct AgentMessage: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let role: AgentMessageRole
    var content: String
    var reasoning: String
    var reasoningDurationSeconds: Double?
    var toolCalls: [AgentToolCall]
    var toolCallId: String?
    var toolTraces: [AgentToolCallTrace]
    var modelName: String?
    var usage: AgentTokenUsage?
    var errorMessage: String?
    var isIncomplete: Bool
    let createdAt: TimeInterval

    init(
        id: String = UUID().uuidString,
        role: AgentMessageRole,
        content: String,
        reasoning: String = "",
        reasoningDurationSeconds: Double? = nil,
        toolCalls: [AgentToolCall] = [],
        toolCallId: String? = nil,
        toolTraces: [AgentToolCallTrace] = [],
        modelName: String? = nil,
        usage: AgentTokenUsage? = nil,
        errorMessage: String? = nil,
        isIncomplete: Bool = false,
        createdAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.reasoningDurationSeconds = reasoningDurationSeconds
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.toolTraces = toolTraces
        self.modelName = modelName
        self.usage = usage
        self.errorMessage = errorMessage
        self.isIncomplete = isIncomplete
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        role = try c.decode(AgentMessageRole.self, forKey: .role)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning) ?? ""
        reasoningDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .reasoningDurationSeconds)
        toolCalls = try c.decodeIfPresent([AgentToolCall].self, forKey: .toolCalls) ?? []
        toolCallId = try c.decodeIfPresent(String.self, forKey: .toolCallId)
        toolTraces = try c.decodeIfPresent([AgentToolCallTrace].self, forKey: .toolTraces) ?? []
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName)
        usage = try c.decodeIfPresent(AgentTokenUsage.self, forKey: .usage)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        isIncomplete = try c.decodeIfPresent(Bool.self, forKey: .isIncomplete) ?? false
        createdAt = try c.decodeIfPresent(TimeInterval.self, forKey: .createdAt) ?? Date().timeIntervalSince1970
    }
}
