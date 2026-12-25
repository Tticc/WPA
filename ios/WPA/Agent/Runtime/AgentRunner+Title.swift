import Foundation

extension AgentRunner {
    func scheduleTitleGenerationIfNeeded(sessionStore: AgentSessionStore, configStore: AgentConfigStore) {
        let session = sessionStore.currentSession
        let sessionId = session.id
        guard !titleAttemptedSessionIDs.contains(sessionId),
              titleTasks[sessionId] == nil,
              configStore.hasValidConfiguration,
              let input = AgentTitleGenerator.buildConversationInput(from: session) else {
            return
        }

        titleAttemptedSessionIDs.insert(sessionId)
        let titleConfig = AgentTitleGenerator.makeConfig(from: configStore.config)
        let apiKey = configStore.currentAPIKey
        let client = llmClient

        titleTasks[sessionId] = Task { [weak self, weak sessionStore] in
            defer {
                self?.titleTasks.removeValue(forKey: sessionId)
            }
            do {
                let result = try await client.completeAuxiliary(
                    messages: [AgentMessage(role: .user, content: input)],
                    systemPrompt: AgentTitleGenerator.systemPrompt,
                    config: titleConfig,
                    apiKey: apiKey
                )
                try Task.checkCancellation()
                guard let title = AgentTitleGenerator.sanitize(result.content) else { return }
                sessionStore?.applyGeneratedTitle(title, for: sessionId)
            } catch {
                // 标题生成静默降级，保留 T0 本地截断标题，绝不污染主界面错误状态。
            }
        }
    }

    func cancelTitleGeneration(for sessionId: String?) {
        if let sessionId {
            titleTasks.removeValue(forKey: sessionId)?.cancel()
            titleAttemptedSessionIDs.remove(sessionId)
        } else {
            for task in titleTasks.values {
                task.cancel()
            }
            titleTasks.removeAll()
            titleAttemptedSessionIDs.removeAll()
        }
    }
}
