import Foundation

/// Tavily 联网搜索工具（只读，按需动态注册进 AgentToolRegistry）。
struct AgentWebSearchTool: AgentTool {
    static let toolName = "web_search"
    private static let endpointURL = URL(string: "https://api.tavily.com/search")!
    private static let maxAnswerChars = 600
    private static let maxSnippetChars = 320

    private let apiKey: String

    let definition = AgentToolDefinition(
        name: AgentWebSearchTool.toolName,
        displayName: "联网搜索",
        description: "使用 Tavily 搜索互联网实时信息、最新动态或公开事实。仅在需要联网检索最新或未知信息时调用。",
        parametersSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("用于搜索引擎的关键词或问题")
                ]),
                "max_results": .object([
                    "type": .string("integer"),
                    "description": .string("最多返回的结果条数（1-5，默认 5）")
                ])
            ]),
            "required": .array([.string("query")])
        ]),
        effect: .readOnly
    )

    init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        let query = (arguments["query"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return AgentToolOutput(content: "搜索参数错误：query 不能为空。", isError: true)
        }
        guard !apiKey.isEmpty else {
            return AgentToolOutput(content: "Tavily API Key 未配置。", isError: true)
        }

        let requestedMax = arguments["max_results"]?.intValue ?? 5
        let maxResults = min(5, max(1, requestedMax))

        let payload: [String: Any] = [
            "api_key": apiKey,
            "query": query,
            "search_depth": "basic",
            "max_results": maxResults,
            "include_answer": true
        ]

        var req = URLRequest(url: Self.endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 25
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            return AgentToolOutput(content: "Tavily 返回了无效的响应。", isError: true)
        }

        guard (200...299).contains(http.statusCode) else {
            let errDetail = Self.extractErrorMessage(from: data)
            let msg = errDetail.isEmpty
                ? "Tavily 搜索失败 (HTTP \(http.statusCode))"
                : "Tavily 搜索失败 (HTTP \(http.statusCode))：\(errDetail)"
            return AgentToolOutput(content: msg, isError: true)
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return AgentToolOutput(content: "Tavily 响应 JSON 解析失败。", isError: true)
        }

        return AgentToolOutput(content: formatSearchOutput(query: query, root: root))
    }

    private func formatSearchOutput(query: String, root: [String: Any]) -> String {
        var sections: [String] = ["搜索关键词：\(query)"]

        if let rawAnswer = root["answer"] as? String {
            let answer = Self.compactText(rawAnswer, limit: Self.maxAnswerChars)
            if !answer.isEmpty {
                sections.append("摘要回答：\n\(answer)")
            }
        }

        let results = (root["results"] as? [[String: Any]]) ?? []
        if !results.isEmpty {
            var itemLines: [String] = ["参考结果："]
            for (index, item) in results.prefix(5).enumerated() {
                let rawTitle = (item["title"] as? String) ?? "无标题"
                let title = Self.compactText(rawTitle, limit: 120)
                let url = ((item["url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawContent = (item["content"] as? String) ?? ""
                let snippet = Self.compactText(rawContent, limit: Self.maxSnippetChars)

                var line = "\(index + 1). \(title)"
                if !url.isEmpty {
                    line += "\n   来源：\(url)"
                }
                if !snippet.isEmpty {
                    line += "\n   摘要：\(snippet)"
                }
                itemLines.append(line)
            }
            sections.append(itemLines.joined(separator: "\n"))
        }

        if sections.count == 1 {
            return "未搜索到与「\(query)」相关的公开结果。"
        }
        return sections.joined(separator: "\n\n")
    }

    private static func compactText(_ raw: String, limit: Int) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > limit else { return singleLine }
        return String(singleLine.prefix(limit)) + "…"
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let detail = root["detail"] as? [String: Any],
               let error = detail["error"] as? String, !error.isEmpty {
                return error
            }
            if let detail = root["detail"] as? String, !detail.isEmpty {
                return detail
            }
            if let error = root["error"] as? String, !error.isEmpty {
                return error
            }
            if let msg = root["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        return ""
    }
}
