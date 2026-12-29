import Foundation

enum AgentToolEffect: String, Codable, Sendable {
    case readOnly
    case mutating
}

struct AgentExecutionContext: Sendable {
    let sessionId: String
    let turnIndex: Int
}

/// 只比较本批和上一批。调用 ID 与 JSON 对象键顺序不影响实际执行参数。
struct AgentToolCallWindow {
    private struct Signature: Equatable {
        let name: String
        let arguments: AgentJSONValue
    }
    private var previous: [Signature] = []
    private var current: [Signature] = []
    private(set) var allRepeated = false

    func contains(_ name: String) -> Bool {
        current.contains { $0.name == name }
    }

    // 恢复本轮已经成功的调用，避免续跑第一批重复执行。取消的调用仍可重新审批。
    mutating func restoreSuccessfulCalls(from messages: [AgentMessage]) {
        for message in messages.reversed() {
            if message.role == .user { break }
            for trace in message.toolTraces where trace.status == .succeeded {
                current.append(Signature(name: trace.name, arguments: AgentJSONValue.parse(jsonString: trace.arguments)))
            }
        }
    }

    mutating func beginBatch() {
        previous = current
        current = []
        allRepeated = true
    }

    mutating func isDuplicate(_ name: String, arguments: AgentJSONValue) -> Bool {
        let call = Signature(name: name, arguments: arguments)
        if current.contains(call) { return true }
        current.append(call)
        if previous.contains(call) { return true }
        allRepeated = false
        return false
    }
}

struct AgentToolOutput: Sendable {
    let content: String
    let isError: Bool

    init(content: String, isError: Bool = false) {
        self.content = content
        self.isError = isError
    }
}

struct AgentToolDefinition: Sendable {
    let name: String
    let displayName: String
    let description: String
    let parametersSchema: AgentJSONValue
    let effect: AgentToolEffect
}

protocol AgentTool: Sendable {
    var definition: AgentToolDefinition { get }
    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput
}

/// 每轮请求使用的不可变工具快照（参考 learn-agent Registry Snapshot）。
struct AgentToolRegistrySnapshot: Sendable {
    let definitions: [AgentToolDefinition]
    private let toolsByName: [String: any AgentTool]

    init(definitions: [AgentToolDefinition], toolsByName: [String: any AgentTool]) {
        self.definitions = definitions
        self.toolsByName = toolsByName
    }

    var isEmpty: Bool {
        definitions.isEmpty
    }

    func tool(named name: String) -> (any AgentTool)? {
        toolsByName[name]
    }

    func openAIToolsPayload() -> [[String: Any]] {
        definitions.map { def in
            [
                "type": "function",
                "function": [
                    "name": def.name,
                    "description": def.description,
                    "parameters": def.parametersSchema.toFoundationObject()
                ] as [String: Any]
            ]
        }
    }
}

@MainActor
final class AgentToolRegistry: ObservableObject {
    @Published private(set) var registeredCount: Int = 0

    private var toolsByName: [String: any AgentTool] = [:]
    private var orderedNames: [String] = []

    init() {}

    func register(_ tool: any AgentTool) {
        let name = tool.definition.name
        if toolsByName[name] == nil {
            orderedNames.append(name)
        }
        toolsByName[name] = tool
        registeredCount = orderedNames.count
    }

    func unregister(name: String) {
        toolsByName.removeValue(forKey: name)
        orderedNames.removeAll { $0 == name }
        registeredCount = orderedNames.count
    }

    var allDefinitions: [AgentToolDefinition] {
        orderedNames.compactMap { toolsByName[$0]?.definition }
    }

    func makeSnapshot() -> AgentToolRegistrySnapshot {
        let defs = orderedNames.compactMap { toolsByName[$0]?.definition }
        return AgentToolRegistrySnapshot(definitions: defs, toolsByName: toolsByName)
    }
}
