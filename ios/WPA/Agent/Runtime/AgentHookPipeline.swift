import Foundation

/// 参考 learn-agent Ch4：四生命周期钩子解耦。
protocol AgentHook: Sendable {
    func beforeUserPrompt(_ prompt: String, sessionId: String) async -> String
    func beforeToolUse(toolName: String, arguments: AgentJSONValue, sessionId: String) async
    func afterToolUse(
        toolName: String,
        output: AgentToolOutput,
        durationMs: Int,
        sessionId: String
    ) async -> AgentToolOutput
    func onRunStop(sessionId: String, turns: Int, error: String?) async
}

extension AgentHook {
    func beforeUserPrompt(_ prompt: String, sessionId: String) async -> String {
        prompt
    }

    func beforeToolUse(toolName: String, arguments: AgentJSONValue, sessionId: String) async {}

    func afterToolUse(
        toolName: String,
        output: AgentToolOutput,
        durationMs: Int,
        sessionId: String
    ) async -> AgentToolOutput {
        output
    }

    func onRunStop(sessionId: String, turns: Int, error: String?) async {}
}

struct AgentOutputTruncationHook: AgentHook {
    let maxChars: Int

    init(maxChars: Int = 12_000) {
        self.maxChars = maxChars
    }

    func afterToolUse(
        toolName: String,
        output: AgentToolOutput,
        durationMs: Int,
        sessionId: String
    ) async -> AgentToolOutput {
        guard output.content.count > maxChars else { return output }
        let head = String(output.content.prefix(maxChars))
        let notice = "\n\n[工具输出已截断：原始长度 \(output.content.count) 字符，保留前 \(maxChars) 字符]"
        return AgentToolOutput(content: head + notice, isError: output.isError)
    }
}

struct AgentHookPipeline: Sendable {
    private var hooks: [any AgentHook]

    init(hooks: [any AgentHook] = [AgentOutputTruncationHook()]) {
        self.hooks = hooks
    }

    mutating func add(_ hook: any AgentHook) {
        hooks.append(hook)
    }

    func runBeforeUserPrompt(_ prompt: String, sessionId: String) async -> String {
        var current = prompt
        for hook in hooks {
            current = await hook.beforeUserPrompt(current, sessionId: sessionId)
        }
        return current
    }

    func runBeforeToolUse(toolName: String, arguments: AgentJSONValue, sessionId: String) async {
        for hook in hooks {
            await hook.beforeToolUse(toolName: toolName, arguments: arguments, sessionId: sessionId)
        }
    }

    func runAfterToolUse(
        toolName: String,
        output: AgentToolOutput,
        durationMs: Int,
        sessionId: String
    ) async -> AgentToolOutput {
        var current = output
        for hook in hooks {
            current = await hook.afterToolUse(
                toolName: toolName,
                output: current,
                durationMs: durationMs,
                sessionId: sessionId
            )
        }
        return current
    }

    func runOnStop(sessionId: String, turns: Int, error: String?) async {
        for hook in hooks {
            await hook.onRunStop(sessionId: sessionId, turns: turns, error: error)
        }
    }
}
