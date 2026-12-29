import Foundation

struct AgentQueuedMessage: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var content: String

    init(content: String) {
        self.id = UUID().uuidString
        self.content = content
    }
}

/// 只调度本次运行。手动停止的队列由会话保存，显式继续时才恢复调度。
struct AgentDelivery: Sendable {
    var automatic: Set<String> = []
    var inserting: Set<String> = []
    var editingID: String?

    func nextBatch(completed: Bool) -> Set<String> {
        if !inserting.isEmpty { return inserting }
        return completed && editingID == nil ? automatic : []
    }
}

extension AgentSession {
    var canResume: Bool {
        guard stoppedAutomaticIDs != nil, let last = messages.last else { return false }
        return last.role == .user || last.role == .tool || (last.role == .assistant && last.isIncomplete)
    }

    func queuedText(ids: Set<String>) -> String {
        queuedMessages.filter { ids.contains($0.id) }.map(\.content).joined(separator: "\n\n")
    }

    func hasLaterQuestion(after id: String) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        return messages[(index + 1)...].contains { $0.role == .user }
    }

    /// Hook 和配置检查通过后一次提交历史与队列，避免中间状态落盘。
    mutating func submit(_ text: String, replacing id: String?, consuming ids: Set<String>) -> Bool {
        if let id {
            guard let index = messages.firstIndex(where: { $0.id == id && $0.role == .user }) else { return false }
            messages.removeSubrange(index...)
            compactedSummary = nil
            compactedThroughID = nil
            compactionCount = 0
        }
        stoppedAutomaticIDs = nil
        queuedMessages.removeAll { ids.contains($0.id) }
        messages.append(AgentMessage(role: .user, content: text))
        return true
    }
}
