import Foundation

struct AgentQueuedMessage: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var content: String

    init(content: String) {
        self.id = UUID().uuidString
        self.content = content
    }
}

/// 只保存本次运行的发送意图。重启、换会话或手动停止后，草稿仍在，但不会自行发出。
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
            promptAdjustment = nil
            adjustmentModel = nil
        }
        queuedMessages.removeAll { ids.contains($0.id) }
        messages.append(AgentMessage(role: .user, content: text))
        return true
    }
}
