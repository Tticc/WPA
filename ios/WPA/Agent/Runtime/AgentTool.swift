import Foundation

enum AgentToolEffect: String, Codable, Sendable {
    case readOnly
    case mutating
}

struct AgentExecutionContext: Sendable {
    let sessionId: String
    let turnIndex: Int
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
