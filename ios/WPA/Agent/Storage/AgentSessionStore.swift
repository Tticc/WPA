import Foundation

private extension AgentSession {
    var isEmptyPlaceholder: Bool {
        titleSource == .default && title == "新对话" && messages.isEmpty && queuedMessages.isEmpty &&
            compactedSummary?.isEmpty != false && compactedThroughID == nil && compactionCount == 0
    }
}

@MainActor
final class AgentSessionStore: ObservableObject {
    @Published private(set) var summaries: [AgentSessionSummary] = []
    @Published var currentSession: AgentSession

    private let fm = FileManager.default
    private let agentRootDir: URL
    private let sessionsDir: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private(set) var placeholderID: String?
    var onTitleInvalidated: (@MainActor (String?) -> Void)?

    var listedSessions: [AgentSessionSummary] {
        guard let id = placeholderID, let index = summaries.firstIndex(where: { $0.id == id }),
              index != 0 else { return summaries }
        var result = summaries
        let placeholder = result.remove(at: index)
        result.insert(placeholder, at: 0)
        return result
    }

    init(appSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!) {
        self.agentRootDir = appSupport
            .appendingPathComponent("WPA", isDirectory: true)
            .appendingPathComponent("agent", isDirectory: true)
        self.sessionsDir = agentRootDir.appendingPathComponent("sessions", isDirectory: true)

        try? fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let loadedSummaries = Self.loadIndex(from: sessionsDir.appendingPathComponent("index.json"), decoder: decoder)
            .sorted { $0.updatedAt > $1.updatedAt }
        self.currentSession = AgentSession()
        // 旧索引只统计可见消息，必须读原文件确认没有待发或隐藏消息。
        var obsolete = Set<String>()
        for item in loadedSummaries where item.messageCount == 0 && item.title == "新对话" {
            if UUID(uuidString: item.id) != nil,
               let session = Self.loadSession(id: item.id, from: sessionsDir, decoder: decoder),
               session.id == item.id, session.isEmptyPlaceholder {
                if placeholderID == nil {
                    placeholderID = item.id
                } else if placeholderID != item.id {
                    obsolete.insert(item.id)
                }
            }
        }
        summaries = loadedSummaries.filter { !obsolete.contains($0.id) }
        if !obsolete.isEmpty && persistIndex() {
            for id in obsolete { try? fm.removeItem(at: sessionFileURL(id: id)) }
        }
        if let first = summaries.first,
           let loaded = Self.loadSession(id: first.id, from: sessionsDir, decoder: decoder) {
            currentSession = loaded
        }
    }

    private var indexURL: URL {
        sessionsDir.appendingPathComponent("index.json")
    }

    private func sessionFileURL(id: String) -> URL {
        sessionsDir.appendingPathComponent("\(id).json")
    }

    func createNewSession(using template: AgentSystemPromptTemplate? = nil) {
        if let id = placeholderID {
            selectSession(id: id)
            if currentSession.id == id { return }
        }
        var fresh = AgentSession()
        if let template {
            fresh.applyPromptTemplate(template)
        }
        currentSession = fresh
        saveCurrentSession()
    }

    func applyPromptTemplateToCurrentEmptySession(_ template: AgentSystemPromptTemplate) {
        guard currentSession.messages.isEmpty else { return }
        currentSession.applyPromptTemplate(template)
        saveCurrentSession()
    }

    func selectSession(id: String) {
        guard id != currentSession.id else { return }
        if let loaded = Self.loadSession(id: id, from: sessionsDir, decoder: decoder) {
            currentSession = loaded
        }
    }

    func renameSession(id: String, title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if id == currentSession.id {
            currentSession.title = cleaned
            let isResetToDefaultEmpty = cleaned == "新对话" && currentSession.messages.isEmpty && currentSession.queuedMessages.isEmpty
            currentSession.titleSource = isResetToDefaultEmpty ? .default : .user
            currentSession.updatedAt = Date().timeIntervalSince1970
            saveCurrentSession()
            onTitleInvalidated?(id)
            return
        }

        if var target = Self.loadSession(id: id, from: sessionsDir, decoder: decoder) {
            target.title = cleaned
            let isResetToDefaultEmpty = cleaned == "新对话" && target.messages.isEmpty && target.queuedMessages.isEmpty
            target.titleSource = isResetToDefaultEmpty ? .default : .user
            target.updatedAt = Date().timeIntervalSince1970
            save(target)
            onTitleInvalidated?(id)
        }
    }

    func deleteSession(id: String) {
        onTitleInvalidated?(id)
        if placeholderID == id { placeholderID = nil }
        summaries.removeAll { $0.id == id }
        try? fm.removeItem(at: sessionFileURL(id: id))

        if currentSession.id == id {
            if let next = summaries.first,
               let loaded = Self.loadSession(id: next.id, from: sessionsDir, decoder: decoder) {
                currentSession = loaded
            } else {
                currentSession = AgentSession()
            }
        }
        persistIndex()
    }

    func clearAllSessions(using template: AgentSystemPromptTemplate? = nil) {
        onTitleInvalidated?(nil)
        try? fm.removeItem(at: sessionsDir)
        try? fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        var fresh = AgentSession()
        if let template {
            fresh.applyPromptTemplate(template)
        }
        currentSession = fresh
        placeholderID = nil
        summaries = []
        saveCurrentSession()
    }

    func saveCurrentSession() {
        currentSession.updatedAt = Date().timeIntervalSince1970
        save(currentSession)
    }

    private func save(_ session: AgentSession) {
        // 撤回最后一条待发消息或改回默认标题时，复用已有空会话。
        if session.isEmptyPlaceholder, let id = placeholderID, id != session.id,
           let existing = Self.loadSession(id: id, from: sessionsDir, decoder: decoder),
           existing.id == id, existing.isEmptyPlaceholder {
            if currentSession.id == session.id { currentSession = existing }
            summaries.removeAll { $0.id == session.id }
            if persistIndex() {
                try? fm.removeItem(at: sessionFileURL(id: session.id))
            }
            return
        }
        if session.isEmptyPlaceholder {
            placeholderID = session.id
        } else if placeholderID == session.id {
            placeholderID = nil
        }
        persistSession(session)
        upsertSummary(for: session)
        persistIndex()
    }

    /// 摘要不改变列表预览与排序。原子写入成功后再发布，失败时内存与磁盘仍使用旧边界。
    func commitCompression(_ candidate: AgentSession) throws {
        try encoder.encode(candidate).write(to: sessionFileURL(id: candidate.id), options: .atomic)
        currentSession = candidate
    }

    func deriveTitleIfNeeded(from userText: String) {
        guard currentSession.titleSource == .default && currentSession.title == "新对话" else { return }
        let singleLine = userText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return }
        if singleLine.count > 18 {
            currentSession.title = String(singleLine.prefix(18)) + "…"
        } else {
            currentSession.title = singleLine
        }
        currentSession.titleSource = .fallback
    }

    @discardableResult
    func applyGeneratedTitle(_ rawTitle: String, for sessionId: String) -> Bool {
        let cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != "新对话" else { return false }

        if sessionId == currentSession.id {
            guard currentSession.titleSource == .default || currentSession.titleSource == .fallback else {
                return false
            }
            currentSession.title = cleaned
            currentSession.titleSource = .generated
            save(currentSession)
            return true
        }

        guard summaries.contains(where: { $0.id == sessionId }),
              var target = Self.loadSession(id: sessionId, from: sessionsDir, decoder: decoder),
              target.id == sessionId,
              target.titleSource == .default || target.titleSource == .fallback else {
            return false
        }
        target.title = cleaned
        target.titleSource = .generated
        save(target)
        return true
    }

    func storageSizeText() -> String {
        var total: Int64 = 0
        if let enumerator = fm.enumerator(
            at: agentRootDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func upsertSummary(for session: AgentSession) {
        let summary = session.makeSummary()
        summaries.removeAll { $0.id == summary.id }
        summaries.insert(summary, at: 0)
        summaries.sort { $0.updatedAt > $1.updatedAt }
    }

    private func persistSession(_ session: AgentSession) {
        guard let data = try? encoder.encode(session) else { return }
        try? data.write(to: sessionFileURL(id: session.id), options: .atomic)
    }

    @discardableResult
    private func persistIndex() -> Bool {
        do {
            try encoder.encode(summaries).write(to: indexURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func loadIndex(from url: URL, decoder: JSONDecoder) -> [AgentSessionSummary] {
        guard let data = try? Data(contentsOf: url),
              let items = try? decoder.decode([AgentSessionSummary].self, from: data) else {
            return []
        }
        return items
    }

    private static func loadSession(id: String, from dir: URL, decoder: JSONDecoder) -> AgentSession? {
        let url = dir.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: url),
              let session = try? decoder.decode(AgentSession.self, from: data) else {
            return nil
        }
        return session
    }
}
