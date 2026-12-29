import Foundation
import SwiftUI
import UIKit

/// 参考 learn-agent Ch1 / Ch20：统一 AgentRunner 状态机（默认空工具集纯对话，完整预留 Tool/Policy/Hook 循环）。
@MainActor
final class AgentRunner: ObservableObject {
    @Published private(set) var activeRunID: UUID?
    var isRunning: Bool { activeRunID != nil }
    @Published private(set) var streamingContent: String = ""
    @Published private(set) var streamingReasoning: String = ""
    @Published private(set) var streamingModelName: String = ""
    @Published private(set) var continuingMessageId: String?
    @Published private(set) var activeToolTraces: [AgentToolCallTrace] = []
    @Published private(set) var pendingApproval: AgentPendingApproval?
    @Published var delivery = AgentDelivery()
    @Published var bannerError: String = ""

    let toolRegistry: AgentToolRegistry
    let promptBuilder: AgentPromptBuilder

    let llmClient = AgentLLMClient()
    @Published var isCompacting = false
    @Published var compressionNotice = ""
    @Published var compressionFailed = false
    @Published private(set) var pageExpired = false
    var baseline: AgentPromptBaseline?
    @Published private(set) var contextOverflow = false
    private enum CompressionAction { case only, retry }
    private let permissionPolicy: any AgentPermissionEvaluating = DefaultAgentPermissionPolicy()
    private var hookPipeline = AgentHookPipeline()

    private var activeTask: Task<Void, Never>?
    private var stoppedIDs: Set<String>?
    private var runningTurn = false
    var isStopping: Bool { stoppedIDs != nil }
    var titleTasks: [String: Task<Void, Never>] = [:]
    var titleAttemptedSessionIDs: Set<String> = []
    private var boundSessionID: String?
    private var requestingModel = false
    private var sessionAllowedToolsBySession: [String: Set<String>] = [:]
    private var approvalContinuation: CheckedContinuation<AgentUserApprovalChoice, Never>?
    private var currentReasoningStart: Date?
    private var currentReasoningEnd: Date?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid

    private let bookProvider: (any AgentBookProvider)?

    init(
        bookProvider: (any AgentBookProvider)? = nil,
        toolRegistry: AgentToolRegistry? = nil,
        promptBuilder: AgentPromptBuilder = AgentPromptBuilder()
    ) {
        self.bookProvider = bookProvider
        self.toolRegistry = toolRegistry ?? AgentToolRegistry()
        self.promptBuilder = promptBuilder
    }

    func syncTools(with configStore: AgentConfigStore) {
        toolRegistry.syncBookTools(configStore.config, provider: bookProvider)
        if configStore.isTavilyReady {
            toolRegistry.register(AgentWebSearchTool(apiKey: configStore.tavilyAPIKey))
        } else {
            toolRegistry.unregister(name: AgentWebSearchTool.toolName)
        }
        if configStore.config.webFetchEnabled {
            toolRegistry.register(AgentWebFetchTool())
        } else {
            toolRegistry.unregister(name: AgentWebFetchTool.toolName)
        }
        if configStore.config.alarmEnabled {
            toolRegistry.register(AgentListAlarmsTool())
            toolRegistry.register(AgentSetAlarmTool())
            toolRegistry.register(AgentCancelAlarmTool())
        } else {
            toolRegistry.unregister(name: AgentListAlarmsTool.toolName)
            toolRegistry.unregister(name: AgentSetAlarmTool.toolName)
            toolRegistry.unregister(name: AgentCancelAlarmTool.toolName)
        }
    }

    // 发送可能早于 SwiftUI 的 onChange。两个入口都同步会话，迟到的通知不能取消新请求。
    func bindSession(_ id: String) {
        guard boundSessionID != id else { return }
        boundSessionID = id
        activeTask?.cancel()
        clearRun()
        delivery = AgentDelivery()
        baseline = nil
        compressionFailed = false
        compressionNotice = ""
        clearError()
    }

    private func clearRun() {
        activeRunID = nil
        isCompacting = false
        activeTask = nil
        stoppedIDs = nil
        runningTurn = false
        resolveApproval(.deny)
        continuingMessageId = nil
        streamingContent = ""
        streamingReasoning = ""
        streamingModelName = ""
        activeToolTraces = []
        requestingModel = false
        endBackgroundTaskIfNeeded()
    }

    private func validate(_ configStore: AgentConfigStore) -> Bool {
        guard configStore.hasValidConfiguration else {
            bannerError = "请先在 Agent 设置中填写 Base URL、模型名称与 API Key（本地模型可免密）"
            return false
        }
        return true
    }

    func sendMessage(
        _ rawText: String,
        replacing id: String? = nil,
        sessionStore: AgentSessionStore,
        configStore: AgentConfigStore
    ) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        bindSession(sessionStore.currentSession.id)
        if isRunning {
            guard id == nil else { return false }
            let item = AgentQueuedMessage(content: text)
            sessionStore.currentSession.queuedMessages.append(item)
            if isStopping {
                // 等正在取消的工具写完配对结果，只提交停止后新发的消息。
                delivery.inserting.insert(item.id)
            } else {
                delivery.automatic.insert(item.id)
            }
            sessionStore.saveCurrentSession()
        } else {
            guard validate(configStore) else { return false }
            start(sessionStore, configStore, prompt: text, replacing: id)
        }
        return true
    }

    func sendQueued(_ ids: Set<String>, sessionStore: AgentSessionStore, configStore: AgentConfigStore) {
        bindSession(sessionStore.currentSession.id)
        guard !ids.isEmpty, delivery.inserting.isEmpty, delivery.editingID == nil,
              validate(configStore) else { return }
        if isRunning {
            guard activeTask?.isCancelled == false else { return }
            delivery.inserting = ids
            // 只有模型请求可以被插入打断。审批与整批工具必须走到结果写入点。
            if requestingModel { activeTask?.cancel() }
        } else {
            let text = sessionStore.currentSession.queuedText(ids: ids)
            guard !text.isEmpty else { return }
            start(sessionStore, configStore, prompt: text, consuming: ids)
        }
    }

    func retryLastTurn(sessionStore: AgentSessionStore, configStore: AgentConfigStore) {
        bindSession(sessionStore.currentSession.id)
        guard !isRunning, validate(configStore),
              let index = sessionStore.currentSession.messages.lastIndex(where: { $0.role == .user }) else { return }
        sessionStore.currentSession.messages.removeSubrange((index + 1)...)
        sessionStore.currentSession.stoppedAutomaticIDs = nil
        baseline = nil
        sessionStore.saveCurrentSession()
        start(sessionStore, configStore)
    }

    func continueLastTurn(sessionStore: AgentSessionStore, configStore: AgentConfigStore) {
        bindSession(sessionStore.currentSession.id)
        guard !isRunning, validate(configStore) else { return }
        let messages = sessionStore.currentSession.messages
        guard let last = messages.last else { return }
        let partial = last.role == .assistant && last.isIncomplete
        if sessionStore.currentSession.canResume, let ids = sessionStore.currentSession.stoppedAutomaticIDs {
            delivery.automatic = ids.intersection(sessionStore.currentSession.queuedMessages.map(\.id))
            sessionStore.currentSession.stoppedAutomaticIDs = nil
            sessionStore.saveCurrentSession()
        } else if !partial {
            return
        }
        continuingMessageId = partial ? last.id : nil
        start(sessionStore, configStore, continuingIndex: partial ? messages.count - 1 : nil, resuming: true)
    }

    func compress(sessionStore: AgentSessionStore, configStore: AgentConfigStore, retry: Bool = false) {
        bindSession(sessionStore.currentSession.id)
        guard !isRunning, canCompact(sessionStore.currentSession), validate(configStore) else { return }
        guard !retry || !pageExpired else { return }
        let messages = sessionStore.currentSession.messages
        let partial = retry && messages.last?.isIncomplete == true ? messages.count - 1 : nil
        continuingMessageId = partial.map { messages[$0].id }
        start(sessionStore, configStore, continuingIndex: partial, compression: retry ? .retry : .only)
    }

    private func start(
        _ sessionStore: AgentSessionStore, _ configStore: AgentConfigStore,
        prompt: String? = nil, replacing id: String? = nil,
        consuming ids: Set<String> = [], continuingIndex: Int? = nil,
        compression: CompressionAction? = nil, resuming: Bool = false
    ) {
        syncTools(with: configStore)
        if compression != .only { clearError() }
        compressionNotice = ""
        compressionFailed = false
        isCompacting = compression != nil
        let runID = UUID()
        activeRunID = runID
        runningTurn = compression != .only && prompt == nil
        let sessionId = sessionStore.currentSession.id
        delivery.inserting = ids
        activeTask = Task { [weak self] in
            guard let self, self.activeRunID == runID else { return }
            var completed = false
            defer {
                // 只有当前任务可以清理运行状态和调度下一批，包括 A → B → A 的快速切换。
                if self.activeRunID == runID {
                    self.clearRun()
                    let next = self.delivery.nextBatch(completed: completed && !Task.isCancelled)
                    self.delivery.inserting = []
                    if sessionStore.currentSession.id == sessionId && !next.isEmpty {
                        self.sendQueued(next, sessionStore: sessionStore, configStore: configStore)
                    }
                    if !self.isRunning { self.delivery.automatic = [] }
                }
            }

            if let compression {
                let snapshot = self.toolRegistry.makeSnapshot()
                do {
                    try await self.compactContext(store: sessionStore, config: configStore.config,
                                                  key: configStore.currentAPIKey, snapshot: snapshot, manual: true)
                } catch {
                    guard self.activeRunID == runID, sessionStore.currentSession.id == sessionId,
                          !Task.isCancelled, !(error is CancellationError) else { return }
                    self.compressionFailure(error)
                    if compression == .retry {
                        self.contextOverflow = true
                        self.bannerError = self.compressionNotice
                    }
                    return
                }
                guard self.activeRunID == runID, sessionStore.currentSession.id == sessionId,
                      !Task.isCancelled else { return }
                if compression == .only {
                    completed = true
                    return
                }
            }
            if let prompt {
                let processed = await self.hookPipeline.runBeforeUserPrompt(prompt, sessionId: sessionId)
                guard self.activeRunID == runID, sessionStore.currentSession.id == sessionId,
                      !Task.isCancelled || (ids.isEmpty && id == nil),
                      sessionStore.currentSession.submit(processed, replacing: id, consuming: ids) else { return }
                if id != nil { self.baseline = nil }
                self.runningTurn = true
                if let stoppedIDs = self.stoppedIDs { sessionStore.currentSession.stoppedAutomaticIDs = stoppedIDs }
                self.delivery.automatic.subtract(ids)
                if !ids.isEmpty { self.delivery.inserting = [] }
                sessionStore.deriveTitleIfNeeded(from: processed)
                sessionStore.saveCurrentSession()
            }
            guard sessionStore.currentSession.id == sessionId else { return }
            completed = await self.runLoop(runID: runID, sessionStore: sessionStore, configStore: configStore,
                                           continuingIndex: continuingIndex, compressedRetry: compression == .retry,
                                           resuming: resuming)
            if completed && !Task.isCancelled && self.activeRunID == runID && sessionStore.currentSession.id == sessionId {
                self.scheduleTitleGenerationIfNeeded(sessionStore: sessionStore, configStore: configStore)
            }
        }
    }

    func stop(sessionStore: AgentSessionStore) {
        guard isRunning, !isStopping, boundSessionID == sessionStore.currentSession.id else { return }
        stoppedIDs = delivery.automatic
        if runningTurn {
            sessionStore.currentSession.stoppedAutomaticIDs = stoppedIDs
            sessionStore.saveCurrentSession()
        }
        delivery.inserting = []
        delivery.automatic = []
        resolveApproval(.deny)
        if isCompacting { compressionNotice = "已取消压缩，原上下文未改变" }
        activeTask?.cancel()
    }

    func resolveApproval(_ choice: AgentUserApprovalChoice) {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingApproval = nil
        continuation.resume(returning: choice)
    }

    func clearError() {
        contextOverflow = false
        pageExpired = false
        bannerError = ""
    }

    // MARK: - 核心循环

    private func runLoop(
        runID: UUID,
        sessionStore: AgentSessionStore,
        configStore: AgentConfigStore,
        continuingIndex: Int? = nil, compressedRetry: Bool, resuming: Bool
    ) async -> Bool {
        let sessionId = sessionStore.currentSession.id
        let config = configStore.config
        let apiKey = configStore.currentAPIKey
        let maxTurns = max(1, min(config.maxLoopTurns, 20))

        var turnsExecuted = 0
        var stopError: String?
        var completed = false
        var activeContinueIdx = continuingIndex
        var callWindow = AgentToolCallWindow()
        if resuming { callWindow.restoreSuccessfulCalls(from: sessionStore.currentSession.messages) }
        let resumedAfterFetch = resuming && callWindow.contains(AgentWebFetchTool.toolName)
        // 仅在本次生成中将网页原文交给无工具权限的回答请求。
        var fetchedPages: [String: String] = [:]

        // 向 iOS 申请约 30 秒后台保活时间，避免短时间切出 App 立即断开流式连接
        endBackgroundTaskIfNeeded()
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "AgentLLMRun") { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.activeRunID == runID else { return }
                self?.endBackgroundTaskIfNeeded()
            }
        }

        turns: for turnIndex in 0..<maxTurns {
            if Task.isCancelled || !delivery.inserting.isEmpty { break }
            turnsExecuted = turnIndex + 1

            streamingContent = ""
            streamingReasoning = ""
            activeToolTraces = []
            streamingModelName = config.trimmedModel

            let finishing = callWindow.allRepeated || turnsExecuted == maxTurns
            let page = !fetchedPages.isEmpty || resumedAfterFetch
            let snapshot = !page && !finishing ? toolRegistry.makeSnapshot()
                : AgentToolRegistrySnapshot(definitions: [], toolsByName: [:])

            let sourceMessages = requestHistory(sessionStore.currentSession.messages, continuingIndex: activeContinueIdx)
            let start = sessionStore.currentSession.contextStart
            let input = sourceMessages.dropFirst(start).map { message in
                guard let content = fetchedPages[message.id] else { return message }
                var copy = message
                copy.content = content
                return copy
            }
            if !compressionFailed && !compressedRetry {
                do {
                    try await compactContext(store: sessionStore, config: config, key: apiKey,
                                             snapshot: snapshot, manual: false, request: input, page: page, finishing: finishing)
                } catch {
                    guard activeRunID == runID, sessionStore.currentSession.id == sessionId,
                          !Task.isCancelled, !(error is CancellationError) else {
                        stopError = "已停止生成"
                        break
                    }
                    compressionFailure(error)
                    if error is URLError || (error as? AgentLLMHTTPFailure).map({ [401, 402, 403, 429].contains($0.statusCode) }) == true {
                        bannerError = compressionNotice
                        stopError = bannerError
                        break
                    }
                }
            }
            guard activeRunID == runID, sessionStore.currentSession.id == sessionId,
                  !Task.isCancelled, delivery.inserting.isEmpty else { break }
            let current = sessionStore.currentSession
            guard current.contextStart >= start else { break }
            let requestMessages = Array(input.dropFirst(current.contextStart - start))
            var systemPrompt = contextPrompt(current, snapshot: snapshot, summary: current.activeSummary,
                                             page: page, finishing: finishing)
            if resumedAfterFetch {
                systemPrompt += "\n网页正文已失效。仅依据已有信息回答，缺少正文时提示用户重新提问并审批读取。"
            }
            let budget = AgentContextCompactor(config: config, snapshot: snapshot)
            if usage(requestMessages, prompt: systemPrompt, budget: budget, session: current) > AgentContextCompactor.inputLimit {
                contextOverflow = true
                bannerError = (compressionFailed ? compressionNotice + "\n" : "") + "输入超过 120K，已为输出预留 8K。请压缩历史或缩短最近的问题。"
                stopError = bannerError
                break
            }
            currentReasoningStart = nil
            currentReasoningEnd = nil

            do {
                requestingModel = true
                let result = try await llmClient.complete(
                    messages: requestMessages,
                    systemPrompt: systemPrompt,
                    config: config,
                    apiKey: apiKey,
                    toolsSnapshot: snapshot,
                    onDelta: { [weak self] delta in
                        guard let self, self.activeRunID == runID, !Task.isCancelled,
                              sessionStore.currentSession.id == sessionId else { return }
                        if !delta.reasoningDelta.isEmpty {
                            if self.currentReasoningStart == nil {
                                self.currentReasoningStart = Date()
                            }
                            self.streamingReasoning += delta.reasoningDelta
                            self.currentReasoningEnd = Date()
                        }
                        if !delta.contentDelta.isEmpty {
                            if self.currentReasoningStart != nil && self.currentReasoningEnd == nil {
                                self.currentReasoningEnd = Date()
                            }
                            self.streamingContent += delta.contentDelta
                        }
                    }
                )

                guard activeRunID == runID, sessionStore.currentSession.id == sessionId else { break }
                requestingModel = false
                try Task.checkCancellation()
                if (page || finishing) && !result.toolCalls.isEmpty {
                    bannerError = page ? "已阻止读取网页后的额外工具调用。" : "已阻止收尾轮的工具调用，请重新提问。"
                    stopError = bannerError
                    break
                }
                let reasoningDuration: Double?
                if let start = currentReasoningStart {
                    let end = currentReasoningEnd ?? Date()
                    reasoningDuration = max(0.1, end.timeIntervalSince(start))
                } else {
                    reasoningDuration = nil
                }

                var assistantMessage = AgentMessage(
                    role: .assistant,
                    content: result.content,
                    reasoning: result.reasoning,
                    reasoningDurationSeconds: reasoningDuration,
                    toolCalls: result.toolCalls,
                    modelName: result.modelUsed,
                    usage: result.usage
                )
                if let cIdx = activeContinueIdx,
                   cIdx < sessionStore.currentSession.messages.count {
                    var merged = sessionStore.currentSession.messages[cIdx]
                    if !result.reasoning.isEmpty {
                        if merged.reasoning.isEmpty {
                            merged.reasoning = result.reasoning
                        } else {
                            merged.reasoning += "\n" + result.reasoning
                        }
                    }
                    if let addDur = reasoningDuration {
                        merged.reasoningDurationSeconds = (merged.reasoningDurationSeconds ?? 0) + addDur
                    }
                    merged.content += result.content
                    merged.toolCalls = result.toolCalls
                    merged.modelName = result.modelUsed
                    merged.usage = result.usage ?? merged.usage
                    merged.isIncomplete = false
                    assistantMessage = merged
                }

                // 工具执行分支。暂存整批调用和结果，续写时也不提前写入未配对的调用。
                var traces = result.toolCalls.map { call in
                    let displayName = snapshot.tool(named: call.name)?.definition.displayName ?? call.name
                    return AgentToolCallTrace(
                        id: call.id,
                        name: call.name,
                        displayName: displayName,
                        arguments: call.arguments,
                        status: .running
                    )
                }
                activeToolTraces = traces

                var toolResultMessages: [AgentMessage] = []
                callWindow.beginBatch()
                for idx in result.toolCalls.indices {
                    let call = result.toolCalls[idx]
                    if Task.isCancelled {
                        // 手动停止时不再执行剩余工具，但每个已声明的调用都要有结果。
                        traces[idx].status = .failed
                        traces[idx].resultPreview = "已取消"
                        toolResultMessages.append(AgentMessage(role: .tool, content: "已取消", toolCallId: call.id))
                        continue
                    }
                    let parsedArgs = AgentJSONValue.parse(jsonString: call.arguments)
                    if callWindow.isDuplicate(call.name, arguments: parsedArgs) {
                        let reason = "已跳过重复调用，请参考此前的工具结果。"
                        traces[idx].status = .failed
                        traces[idx].resultPreview = reason
                        toolResultMessages.append(AgentMessage(role: .tool, content: reason, toolCallId: call.id))
                        continue
                    }
                    let toolStart = Date()

                    await hookPipeline.runBeforeToolUse(
                        toolName: call.name,
                        arguments: parsedArgs,
                        sessionId: sessionId
                    )

                    guard activeRunID == runID, sessionStore.currentSession.id == sessionId else { break turns }
                    let output = await executeSingleTool(
                        call: call,
                        arguments: parsedArgs,
                        snapshot: snapshot,
                        configStore: configStore,
                        sessionId: sessionId,
                        turnIndex: turnIndex
                    )
                    let durationMs = max(1, Int(Date().timeIntervalSince(toolStart) * 1000))
                    let processedOutput = await hookPipeline.runAfterToolUse(
                        toolName: call.name,
                        output: output,
                        durationMs: durationMs,
                        sessionId: sessionId
                    )

                    guard activeRunID == runID, sessionStore.currentSession.id == sessionId else { break turns }
                    traces[idx].durationMs = durationMs
                    var message = AgentMessage(role: .tool, content: processedOutput.content, toolCallId: call.id)
                    if call.name == AgentWebFetchTool.toolName {
                        fetchedPages[message.id] = message.content
                        if !processedOutput.isError { message.content = "网页已读取，正文仅用于本次回答。" }
                    }
                    traces[idx].resultPreview = String(message.content.prefix(400))
                    if processedOutput.isError {
                        traces[idx].status = processedOutput.content.contains("拒绝") ? .denied : .failed
                    } else {
                        traces[idx].status = .succeeded
                    }
                    activeToolTraces = traces

                    toolResultMessages.append(message)
                }

                guard sessionStore.currentSession.id == sessionId else { break }
                assistantMessage.toolTraces = traces
                if let index = activeContinueIdx {
                    sessionStore.currentSession.messages[index] = assistantMessage
                    activeContinueIdx = nil
                    continuingMessageId = nil
                } else {
                    sessionStore.currentSession.messages.append(assistantMessage)
                }
                if let measured = result.usage?.promptTokens, measured > 0, measured < 10_000_000,
                   !page, continuingIndex == nil, result.modelUsed == config.trimmedModel {
                    baseline = AgentPromptBaseline(model: result.modelUsed, config: config,
                        boundary: current.compactedThroughID, prefix: requestMessages,
                        estimated: budget.estimate(requestMessages, prompt: systemPrompt),
                        measured: measured, tools: budget.tools, system: systemPrompt)
                } else {
                    baseline = nil
                }
                sessionStore.currentSession.messages.append(contentsOf: toolResultMessages)
                sessionStore.saveCurrentSession()

                completed = result.toolCalls.isEmpty
                if completed || Task.isCancelled || !delivery.inserting.isEmpty { break }
            } catch {
                guard activeRunID == runID, sessionStore.currentSession.id == sessionId else { break }
                requestingModel = false
                persistPartialStreamIfAny(
                    sessionStore: sessionStore,
                    modelName: config.trimmedModel,
                    reasoningStart: currentReasoningStart,
                    reasoningEnd: currentReasoningEnd,
                    continuingIndex: activeContinueIdx
                )
                if error is CancellationError || Task.isCancelled {
                    stopError = "已停止生成"
                    break
                }
                let msg = error.localizedDescription
                contextOverflow = AgentContextCompactor.isOverflow(error)
                bannerError = msg
                stopError = msg
                break
            }
        }

        if !completed && stopError == nil {
            if Task.isCancelled || activeRunID != runID || !delivery.inserting.isEmpty {
                stopError = "已停止生成"
            } else if sessionStore.currentSession.id == sessionId {
                bannerError = "已达到工具调用轮数上限"
                stopError = bannerError
            }
        }
        if !completed && !fetchedPages.isEmpty && !Task.isCancelled && activeRunID == runID && !bannerError.isEmpty {
            pageExpired = true
            bannerError += " 网页正文已失效，请重新提问并再次审批读取。"
        }
        await hookPipeline.runOnStop(sessionId: sessionId, turns: turnsExecuted, error: stopError)
        return completed
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskId != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskId)
        backgroundTaskId = .invalid
    }

    private func executeSingleTool(
        call: AgentToolCall,
        arguments: AgentJSONValue,
        snapshot: AgentToolRegistrySnapshot,
        configStore: AgentConfigStore,
        sessionId: String,
        turnIndex: Int
    ) async -> AgentToolOutput {
        guard !Task.isCancelled else { return AgentToolOutput(content: "已取消", isError: true) }
        guard let tool = snapshot.tool(named: call.name) else {
            return AgentToolOutput(content: "工具 \(call.name) 未注册或不可用。", isError: true)
        }

        var bookPreview: String?
        if let download = tool as? AgentZLibraryDownloadTool {
            switch download.preview(arguments, sessionID: sessionId) {
            case .success(let preview): bookPreview = preview
            case .failure(let error): return error.output
            }
        }
        let allowedSet = sessionAllowedToolsBySession[sessionId] ?? []
        let alwaysAllowedSet = Set(configStore.config.alwaysAllowedTools)
        let decision = permissionPolicy.evaluate(
            tool: tool.definition,
            arguments: arguments,
            sessionAllowedTools: allowedSet,
            alwaysAllowedTools: alwaysAllowedSet
        )

        switch decision {
        case .allow, .sessionAllow:
            break
        case .deny(let reason):
            return AgentToolOutput(content: "策略拒绝执行 \(call.name)：\(reason)", isError: true)
        case .ask:
            let choice = await requestUserApproval(
                tool: tool.definition,
                arguments: arguments,
                callId: call.id, bookPreview: bookPreview
            )
            guard !Task.isCancelled else { return AgentToolOutput(content: "已取消", isError: true) }
            switch choice {
            case .allowOnce:
                break
            case .allowForSession:
                if call.name == AgentWebFetchTool.toolName { break }
                var current = sessionAllowedToolsBySession[sessionId] ?? []
                current.insert(tool.definition.name)
                sessionAllowedToolsBySession[sessionId] = current
            case .allowAlways:
                if call.name == AgentWebFetchTool.toolName { break }
                if !configStore.config.alwaysAllowedTools.contains(tool.definition.name) {
                    configStore.config.alwaysAllowedTools.append(tool.definition.name)
                }
            case .deny:
                return AgentToolOutput(content: "用户已拒绝执行工具 \(tool.definition.displayName)。", isError: true)
            }
        }

        do {
            guard !Task.isCancelled else { return AgentToolOutput(content: "已取消", isError: true) }
            let ctx = AgentExecutionContext(sessionId: sessionId, turnIndex: turnIndex)
            return try await tool.execute(arguments: arguments, context: ctx)
        } catch {
            return AgentToolOutput(content: "工具执行异常：\(error.localizedDescription)", isError: true)
        }
    }

    private func requestUserApproval(
        tool: AgentToolDefinition,
        arguments: AgentJSONValue,
        callId: String, bookPreview: String?
    ) async -> AgentUserApprovalChoice {
        if Task.isCancelled { return .deny }
        pendingApproval = AgentPendingApproval(
            id: callId,
            toolName: tool.name,
            displayName: tool.displayName,
            argumentsPreview: tool.approvalPreview(arguments, bookPreview: bookPreview)
        )
        return await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
        }
    }
}
