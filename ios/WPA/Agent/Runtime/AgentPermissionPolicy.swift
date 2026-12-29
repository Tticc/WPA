import Foundation

/// 参考 learn-agent Ch3：四态权限决策。
enum AgentPermissionDecision: Equatable, Sendable {
    case allow
    case ask
    case deny(reason: String)
    case sessionAllow
}

enum AgentUserApprovalChoice: Sendable {
    case allowOnce
    case allowForSession
    case allowAlways
    case deny
}

struct AgentPendingApproval: Identifiable, Equatable, Sendable {
    let id: String
    let toolName: String
    let displayName: String
    let argumentsPreview: String
}

protocol AgentPermissionEvaluating: Sendable {
    func evaluate(
        tool: AgentToolDefinition,
        arguments: AgentJSONValue,
        sessionAllowedTools: Set<String>,
        alwaysAllowedTools: Set<String>
    ) -> AgentPermissionDecision
}

struct DefaultAgentPermissionPolicy: AgentPermissionEvaluating {
    func evaluate(
        tool: AgentToolDefinition,
        arguments: AgentJSONValue,
        sessionAllowedTools: Set<String>,
        alwaysAllowedTools: Set<String> = []
    ) -> AgentPermissionDecision {
        if tool.name == AgentWebFetchTool.toolName {
            guard AgentWebFetchTool.validatedURL(arguments) != nil else {
                return .deny(reason: "仅允许使用标准端口且不带凭据的公开 HTTP(S) 域名网址。")
            }
            return .ask
        }
        switch tool.effect {
        case .readOnly:
            return .allow
        case .mutating:
            if alwaysAllowedTools.contains(tool.name) {
                return .allow
            }
            if sessionAllowedTools.contains(tool.name) {
                return .sessionAllow
            }
            return .ask
        }
    }
}

extension AgentToolDefinition {
    @MainActor func approvalPreview(_ arguments: AgentJSONValue, bookPreview: String?) -> String {
        switch name {
        case AgentZLibraryDownloadTool.toolName:
            return bookPreview ?? ""
        case AgentWebFetchTool.toolName:
            return AgentWebFetchTool.validatedURL(arguments)?.absoluteString ?? ""
        case AgentSetAlarmTool.toolName:
            return AgentSetAlarmTool.approvalPreview(arguments: arguments)
        case AgentCancelAlarmTool.toolName:
            return AgentCancelAlarmTool.approvalPreview(arguments: arguments)
        default:
            return arguments.stringify(prettyPrinted: false)
        }
    }
}
