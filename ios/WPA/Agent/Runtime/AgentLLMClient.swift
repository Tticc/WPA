import Foundation
import UIKit

enum AgentLLMError: LocalizedError {
    case missingAPIKey
    case missingModel
    case invalidBaseURL(String)
    case httpError(Int, String)
    case emptyResponse
    case malformedResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先配置 API Key"
        case .missingModel:
            return "请先配置模型名称"
        case .invalidBaseURL(let msg):
            return msg
        case .httpError(let code, let msg):
            return msg.isEmpty ? "模型服务返回错误 (HTTP \(code))" : "模型服务错误 (HTTP \(code))：\(msg)"
        case .emptyResponse:
            return "模型未返回任何内容"
        case .malformedResponse(let msg):
            return "响应格式解析失败：\(msg)"
        }
    }
}

struct AgentLLMStreamDelta: Sendable {
    var contentDelta: String = ""
    var reasoningDelta: String = ""
}

struct AgentLLMCompletionResult: Sendable {
    let content: String
    let reasoning: String
    let toolCalls: [AgentToolCall]
    let modelUsed: String
    let usage: AgentTokenUsage?
}

/// 参考 learn-agent Ch11：OpenAI Chat Completions 兼容客户端（SSE 流式 + 非流式 + 重试 + Fallback + 任务取消）。
final class AgentLLMClient: @unchecked Sendable {
    private let session: URLSession
    private var foregroundObserver: NSObjectProtocol?
    private let activeLock = NSLock()
    private var activeRequestsCount: Int = 0

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)

        self.foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.hasActiveRequests() else { return }
            let session = self.session
            Task {
                await session.reset()
            }
        }
    }

    private func beginActiveRequest() {
        activeLock.lock()
        activeRequestsCount += 1
        activeLock.unlock()
    }

    private func endActiveRequest() {
        activeLock.lock()
        activeRequestsCount = max(0, activeRequestsCount - 1)
        activeLock.unlock()
    }

    private func hasActiveRequests() -> Bool {
        activeLock.lock()
        let count = activeRequestsCount
        activeLock.unlock()
        return count > 0
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
        session.invalidateAndCancel()
    }

    // 设置页和对话使用不同的 client；只在内存中共享被拒绝的参数名，不保留 API Key 或报错正文。
    private struct OptionCacheKey: Hashable {
        let endpoint: URL
        let model: String
        let preset: AgentProviderPreset
        let revision: UUID?
        let effort: AgentEffort
        let isAuxiliary: Bool
    }

    private actor OptionCache {
        private var entries: [OptionCacheKey: Set<String>] = [:]

        func disabled(for key: OptionCacheKey) -> Set<String> { entries[key] ?? [] }

        func record(_ disabled: Set<String>, for key: OptionCacheKey) {
            if entries.count >= 64, entries[key] == nil, let old = entries.keys.first {
                entries.removeValue(forKey: old)
            }
            entries[key, default: []].formUnion(disabled)
        }
    }

    private static let optionCache = OptionCache()

    func testConnection(config: AgentConfig, apiKey: String) async throws -> (model: String, latencyMs: Int) {
        var probe = config
        probe.fallbackModel = ""
        probe.streamEnabled = false
        let start = Date()
        let result = try await request(
            messages: [AgentMessage(role: .user, content: "Reply with OK.")],
            systemPrompt: "", config: probe, apiKey: apiKey,
            toolsSnapshot: AgentToolRegistrySnapshot(definitions: [], toolsByName: [:]),
            timeout: 20, maxAttempts: 1, onDelta: { _ in }
        )
        return (result.modelUsed, max(1, Int(Date().timeIntervalSince(start) * 1000)))
    }

    func complete(
        messages: [AgentMessage],
        systemPrompt: String,
        config: AgentConfig,
        apiKey: String,
        toolsSnapshot: AgentToolRegistrySnapshot,
        summaryBudget: AgentSummaryBudget? = nil,
        onDelta: @MainActor @Sendable (AgentLLMStreamDelta) -> Void
    ) async throws -> AgentLLMCompletionResult {
        try await request(
            messages: messages, systemPrompt: systemPrompt, config: config, apiKey: apiKey,
            toolsSnapshot: toolsSnapshot, timeout: 60, maxAttempts: 3, summaryBudget: summaryBudget, onDelta: onDelta
        )
    }

    func completeAuxiliary(
        messages: [AgentMessage],
        systemPrompt: String,
        config: AgentConfig,
        apiKey: String,
        timeout: TimeInterval = 12,
        maxAttempts: Int = 1
    ) async throws -> AgentLLMCompletionResult {
        var auxConfig = config
        auxConfig.streamEnabled = false
        let finalConfig = auxConfig
        return try await request(
            messages: messages,
            systemPrompt: systemPrompt,
            config: finalConfig,
            apiKey: apiKey,
            toolsSnapshot: AgentToolRegistrySnapshot(definitions: [], toolsByName: [:]),
            timeout: timeout,
            maxAttempts: maxAttempts,
            optionsBuilder: { modelName in
                finalConfig.titleRequestOptions(for: modelName)
            },
            isAuxiliary: true,
            onDelta: { _ in }
        )
    }

    /// 供外部功能按已保存的模型配置做一次性纯文本 JSON 推理（不暴露密钥，不耦合业务类型）。
    @MainActor
    static func completeJSONWithSavedConfig(
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 1024,
        timeout: TimeInterval = 45
    ) async throws -> String {
        let store = AgentConfigStore()
        guard store.hasValidConfiguration else {
            throw AgentLLMError.missingAPIKey
        }
        var cfg = store.config
        cfg.streamEnabled = false
        let apiKey = store.currentAPIKey
        let client = AgentLLMClient()
        let finalConfig = cfg
        let result = try await client.request(
            messages: [AgentMessage(role: .user, content: userPrompt)],
            systemPrompt: systemPrompt,
            config: finalConfig,
            apiKey: apiKey,
            toolsSnapshot: AgentToolRegistrySnapshot(definitions: [], toolsByName: [:]),
            timeout: timeout,
            maxAttempts: 2,
            optionsBuilder: { modelName in
                var opt = finalConfig.titleRequestOptions(for: modelName)
                opt.maxTokens = maxTokens
                return opt
            },
            isAuxiliary: true,
            onDelta: { _ in }
        )
        return result.content
    }

    private func request(
        messages: [AgentMessage],
        systemPrompt: String,
        config: AgentConfig,
        apiKey: String,
        toolsSnapshot: AgentToolRegistrySnapshot,
        timeout: TimeInterval,
        maxAttempts: Int,
        summaryBudget: AgentSummaryBudget? = nil,
        optionsBuilder: ((String) -> AgentRequestOptions)? = nil,
        isAuxiliary: Bool = false,
        onDelta: @MainActor @Sendable (AgentLLMStreamDelta) -> Void
    ) async throws -> AgentLLMCompletionResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.preset.requiresAPIKey || !trimmedKey.isEmpty else { throw AgentLLMError.missingAPIKey }
        let primaryModel = config.trimmedModel
        guard !primaryModel.isEmpty else { throw AgentLLMError.missingModel }

        let endpoint = try resolveEndpoint(config: config)

        beginActiveRequest()
        defer { endActiveRequest() }

        var candidateModels = [primaryModel]
        let fallback = config.trimmedFallbackModel
        if !fallback.isEmpty && fallback != primaryModel {
            candidateModels.append(fallback)
        }

        for (modelIdx, modelName) in candidateModels.enumerated() {
            let key = OptionCacheKey(endpoint: endpoint, model: modelName, preset: config.preset,
                                     revision: config.catalogRevision, effort: config.effort,
                                     isAuxiliary: isAuxiliary)
            var options = optionsBuilder?(modelName) ?? config.requestOptions(for: modelName)
            let cached = await Self.optionCache.disabled(for: key)
            options.disabled.formUnion(cached)
            var attempt = 1
            while true {
                try Task.checkCancellation()
                try await summaryBudget?.claim()

                do {
                    let payload = buildChatPayload(
                        model: modelName,
                        messages: messages,
                        systemPrompt: systemPrompt,
                        stream: config.streamEnabled,
                        toolsSnapshot: toolsSnapshot,
                        options: options
                    )
                    let req = try buildRequest(url: endpoint, apiKey: trimmedKey, body: payload, timeout: timeout)

                    if config.streamEnabled {
                        return try await performStreamingRequest(
                            req: req,
                            requestedModel: modelName,
                            onDelta: { delta in
                                await onDelta(delta)
                            }
                        )
                    } else {
                        let (data, resp) = try await session.data(for: req)
                        guard let http = resp as? HTTPURLResponse else {
                            throw AgentLLMError.malformedResponse("无效的 HTTP 响应")
                        }
                        guard (200...299).contains(http.statusCode) else {
                            throw Self.httpError(http, data: data, requestedModel: modelName)
                        }
                        let result = try parseNonStreamingResponse(data: data, requestedModel: modelName,
                                                                   summary: summaryBudget != nil)
                        if !result.reasoning.isEmpty || !result.content.isEmpty {
                            await onDelta(AgentLLMStreamDelta(
                                contentDelta: result.content,
                                reasoningDelta: result.reasoning
                            ))
                        }
                        return result
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let streamFailure as StreamMidFlightError {
                    if Self.isCancellationURLError(streamFailure.underlying) {
                        throw CancellationError()
                    }
                    throw streamFailure.underlying
                } catch {
                    if Self.isCancellationURLError(error) {
                        throw CancellationError()
                    }
                    try Task.checkCancellation()
                    if summaryBudget != nil, error is AgentSummaryError { throw error }
                    // 只对确实移除了新字段的请求重试，不消耗网络重试次数；流中途失败不会进入此分支。
                    if let failure = error as? AgentLLMHTTPFailure, !failure.isQuotaExhausted {
                        let previous = options.disabled
                        if options.downgrade(status: failure.statusCode, message: failure.parameterError),
                           options.disabled.isStrictSuperset(of: previous) {
                            await Self.optionCache.record(options.disabled.subtracting(previous), for: key)
                            continue
                        }
                    }
                    if attempt < maxAttempts && Self.isRetryableError(error) {
                        let delay = Self.retryDelay(for: error, attempt: attempt)
                        attempt += 1
                        try await Task.sleep(for: .seconds(delay))
                        continue
                    }
                    // 当前模型重试耗尽，若有备用模型且当前仍是主模型则切换
                    if modelIdx < candidateModels.count - 1 {
                        break
                    }
                    throw error
                }
            }
        }

        throw AgentLLMError.emptyResponse
    }

    // MARK: - 请求构造

    private func resolveEndpoint(config: AgentConfig) throws -> URL {
        do {
            return try config.resolvedChatCompletionsURL()
        } catch {
            throw AgentLLMError.invalidBaseURL(error.localizedDescription)
        }
    }

    private func buildRequest(url: URL, apiKey: String, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func buildChatPayload(
        model: String,
        messages: [AgentMessage],
        systemPrompt: String,
        stream: Bool,
        toolsSnapshot: AgentToolRegistrySnapshot,
        options: AgentRequestOptions
    ) -> [String: Any] {
        var wireMessages: [[String: Any]] = []

        let trimmedSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty {
            wireMessages.append([
                "role": "system",
                "content": trimmedSystem
            ])
        }

        for msg in messages {
            switch msg.role {
            case .system:
                wireMessages.append(["role": "system", "content": msg.content])
            case .user:
                wireMessages.append(["role": "user", "content": msg.content])
            case .assistant:
                var assistant: [String: Any] = ["role": "assistant", "content": msg.content]
                if options.replayReasoning, !toolsSnapshot.isEmpty, !msg.reasoning.isEmpty {
                    assistant["reasoning_content"] = msg.reasoning
                }
                if !msg.toolCalls.isEmpty {
                    assistant["tool_calls"] = msg.toolCalls.map { tc in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.arguments
                            ]
                        ]
                    }
                }
                wireMessages.append(assistant)
            case .tool:
                wireMessages.append([
                    "role": "tool",
                    "tool_call_id": msg.toolCallId ?? "",
                    "content": msg.content
                ])
            }
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": wireMessages,
            "stream": stream
        ]
        payload.merge(options.fields) { _, option in option }

        if !toolsSnapshot.isEmpty {
            payload["tools"] = toolsSnapshot.openAIToolsPayload()
            payload["tool_choice"] = "auto"
        }

        return payload
    }

    // MARK: - SSE 流式与非流式解析

    private struct PartialToolCall {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private struct StreamMidFlightError: Error {
        let underlying: Error
    }

    private func performStreamingRequest(
        req: URLRequest,
        requestedModel: String,
        onDelta: (AgentLLMStreamDelta) async -> Void
    ) async throws -> AgentLLMCompletionResult {
        let (bytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw AgentLLMError.malformedResponse("无效的 HTTP 响应")
        }

        if !(200...299).contains(http.statusCode) {
            var errorBytes = Data()
            for try await byte in bytes {
                errorBytes.append(byte)
                if errorBytes.count >= 8192 { break }
            }
            throw Self.httpError(http, data: errorBytes, requestedModel: requestedModel)
        }

        var fullContent = ""
        var fullReasoning = ""
        var modelUsed = requestedModel
        var usage: AgentTokenUsage?
        var toolCallsByIndex: [Int: PartialToolCall] = [:]
        var lastToolIndex = 0
        var emittedAnyDelta = false

        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let rawPayload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if rawPayload.isEmpty { continue }
                if rawPayload == "[DONE]" { break }

                guard let data = rawPayload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                if let errObj = json["error"] as? [String: Any] {
                    throw AgentLLMErrorParser.parseEmbeddedError(
                        statusCode: 200,
                        errorObject: errObj,
                        requestedModel: requestedModel
                    )
                }

                if let m = json["model"] as? String, !m.isEmpty {
                    modelUsed = m
                }
                if let usageObj = json["usage"] as? [String: Any] {
                    usage = Self.parseUsage(usageObj)
                }

                guard let choices = json["choices"] as? [[String: Any]],
                      let first = choices.first,
                      let delta = first["delta"] as? [String: Any] else {
                    continue
                }

                let contentDelta = delta["content"] as? String ?? ""
                let reasoningDelta = (delta["reasoning_content"] as? String)
                    ?? (delta["reasoning"] as? String)
                    ?? ""

                if !contentDelta.isEmpty {
                    fullContent += contentDelta
                }
                if !reasoningDelta.isEmpty {
                    fullReasoning += reasoningDelta
                }
                if !contentDelta.isEmpty || !reasoningDelta.isEmpty {
                    emittedAnyDelta = true
                    await onDelta(AgentLLMStreamDelta(
                        contentDelta: contentDelta,
                        reasoningDelta: reasoningDelta
                    ))
                }

                if let deltaTools = delta["tool_calls"] as? [[String: Any]] {
                    for item in deltaTools {
                        let itemId = item["id"] as? String ?? ""
                        let idx: Int
                        if let explicitIndex = item["index"] as? Int {
                            idx = explicitIndex
                        } else if !itemId.isEmpty {
                            idx = toolCallsByIndex.isEmpty ? 0 : (lastToolIndex + 1)
                        } else {
                            idx = lastToolIndex
                        }
                        lastToolIndex = idx

                        var current = toolCallsByIndex[idx] ?? PartialToolCall()
                        if !itemId.isEmpty {
                            current.id = itemId
                        }
                        if let fn = item["function"] as? [String: Any] {
                            if let namePart = fn["name"] as? String {
                                current.name += namePart
                            }
                            if let argPart = fn["arguments"] as? String {
                                current.arguments += argPart
                            }
                        }
                        toolCallsByIndex[idx] = current
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if emittedAnyDelta {
                throw StreamMidFlightError(underlying: error)
            }
            throw error
        }

        let assembledTools = toolCallsByIndex.keys.sorted().compactMap { key -> AgentToolCall? in
            guard let item = toolCallsByIndex[key], !item.name.isEmpty else { return nil }
            let callId = item.id.isEmpty ? UUID().uuidString : item.id
            return AgentToolCall(id: callId, name: item.name, arguments: item.arguments)
        }

        if fullContent.isEmpty && fullReasoning.isEmpty && assembledTools.isEmpty {
            throw AgentLLMError.emptyResponse
        }

        return AgentLLMCompletionResult(
            content: fullContent,
            reasoning: fullReasoning,
            toolCalls: assembledTools,
            modelUsed: modelUsed,
            usage: usage
        )
    }

    private func parseNonStreamingResponse(data: Data, requestedModel: String, summary: Bool) throws -> AgentLLMCompletionResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentLLMError.malformedResponse("响应不是有效 JSON")
        }
        if let errObj = root["error"] as? [String: Any] {
            throw AgentLLMErrorParser.parseEmbeddedError(
                statusCode: 200,
                errorObject: errObj,
                requestedModel: requestedModel
            )
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw AgentLLMError.malformedResponse("缺少 choices[0].message 字段")
        }
        if summary {
            let reason = first["finish_reason"] as? String
            if (reason != nil && reason != "stop") || message["refusal"] is String ||
                (message["tool_calls"] as? [Any])?.isEmpty == false || message["function_call"] is [String: Any] {
                throw AgentSummaryError.invalid
            }
        }

        let modelUsed = (root["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? requestedModel
        let content = message["content"] as? String ?? ""
        let reasoning = (message["reasoning_content"] as? String)
            ?? (message["reasoning"] as? String)
            ?? ""
        let usage = (root["usage"] as? [String: Any]).flatMap(Self.parseUsage)

        var toolCalls: [AgentToolCall] = []
        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for item in rawCalls {
                guard let fn = item["function"] as? [String: Any],
                      let name = fn["name"] as? String, !name.isEmpty else {
                    continue
                }
                let id = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
                let args = fn["arguments"] as? String ?? "{}"
                toolCalls.append(AgentToolCall(id: id, name: name, arguments: args))
            }
        }

        if content.isEmpty && reasoning.isEmpty && toolCalls.isEmpty {
            throw AgentLLMError.emptyResponse
        }

        return AgentLLMCompletionResult(
            content: content,
            reasoning: reasoning,
            toolCalls: toolCalls,
            modelUsed: modelUsed,
            usage: usage
        )
    }

    // MARK: - 错误提取与退避策略

    private static func responseHeaders(from response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return headers
    }

    private static func httpError(
        _ http: HTTPURLResponse,
        data: Data,
        requestedModel: String? = nil
    ) -> AgentLLMHTTPFailure {
        AgentLLMErrorParser.parse(
            statusCode: http.statusCode,
            headers: responseHeaders(from: http),
            data: data,
            requestedModel: requestedModel
        )
    }

    private static func parseUsage(_ obj: [String: Any]) -> AgentTokenUsage? {
        let prompt = obj["prompt_tokens"] as? Int ?? 0
        let completion = obj["completion_tokens"] as? Int ?? 0
        let total = obj["total_tokens"] as? Int ?? (prompt + completion)
        guard prompt > 0 || completion > 0 || total > 0 else { return nil }
        return AgentTokenUsage(promptTokens: prompt, completionTokens: completion, totalTokens: total)
    }

    private static func isRetryableError(_ error: Error) -> Bool {
        if let failure = error as? AgentLLMHTTPFailure {
            return failure.shouldRetry
        }
        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain else { return false }
        return nsErr.code == NSURLErrorTimedOut
            || nsErr.code == NSURLErrorNetworkConnectionLost
            || nsErr.code == NSURLErrorCannotConnectToHost
            || nsErr.code == NSURLErrorCannotFindHost
            || nsErr.code == NSURLErrorNotConnectedToInternet
            || nsErr.code == NSURLErrorDNSLookupFailed
    }

    private static func isCancellationURLError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }

    private static func backoffSeconds(attempt: Int) -> Double {
        attempt <= 1 ? 1.0 : 2.5
    }

    private static func retryDelay(for error: Error, attempt: Int) -> Double {
        if let failure = error as? AgentLLMHTTPFailure, let explicit = failure.retryDelaySeconds {
            return explicit
        }
        return backoffSeconds(attempt: attempt)
    }
}
