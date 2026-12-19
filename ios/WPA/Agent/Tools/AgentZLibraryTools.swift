import Foundation

/// Only public metadata crosses this boundary. Navigation, session cookies and files stay in the host.
@MainActor protocol AgentBookProvider: Sendable {
    func search(_ request: AgentBookQuery, sessionID: String) async throws -> [AgentBookResult]
    func preview(id: String, sessionID: String) throws -> String
    func download(id: String, sessionID: String) async throws -> AgentBookImportResult
}

struct AgentBookQuery: Sendable {
    let query: String
    let language: String
    let format: String
    let limit: Int

    init(_ args: AgentJSONValue) throws {
        guard case .object(let fields) = args,
              Set(fields.keys).isSubset(of: ["query", "language", "format", "limit"]),
              let text = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...200).contains(text.count), text != ".", text != "..",
              let language = (args["language"] ?? .string("")).stringValue, language.count <= 40,
              let format = (args["format"] ?? .string("")).stringValue, format.count <= 16,
              let limit = (args["limit"] ?? .int(10)).intValue, (1...20).contains(limit) else {
            throw AgentBookError("请提供书名或作者（1–200 字），可选语言、格式和 1–20 的整数 limit。")
        }
        query = text
        self.language = language.trimmingCharacters(in: .whitespacesAndNewlines)
        self.format = format.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.limit = limit
    }
}

struct AgentBookResult: Encodable, Sendable {
    let resultId: String
    let title, author, publisher, year, language, format, size: String
    let importable: Bool
    let alreadyInBookshelf: Bool
}

struct AgentBookImportResult: Encodable, Sendable {
    let success = true
    let importedToBookshelf = true
    let title, format: String
    let chapters, totalChars: Int
}

struct AgentBookError: Error {
    let message: String
    init(_ message: String) { self.message = message }
    static let expired = Self("未找到本会话的有效搜索结果，请重新搜书。")
    var output: AgentToolOutput { AgentToolOutput(content: message, isError: true) }

    static func safe(_ error: Error) -> Self {
        if let known = error as? Self { return known }
        return Self(error is CancellationError ? "已取消" : "书籍操作失败，请稍后重试。")
    }
}

private func bookOutput(_ value: some Encodable) throws -> AgentToolOutput {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    return AgentToolOutput(content: String(decoding: try encoder.encode(value), as: UTF8.self))
}

struct AgentZLibrarySearchTool: AgentTool {
    static let toolName = "zlibrary_search"
    static let spec = AgentToolDefinition(
        name: toolName, displayName: "搜书",
        description: "在 Z-Library 按书名或作者搜索。language 和 format 是排序偏好，默认返回 10 项。书架标记来自本地快照。",
        parametersSchema: .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "properties": .object([
                "query": .object(["type": .string("string"), "maxLength": .int(200)]),
                "language": .object(["type": .string("string")]),
                "format": .object(["type": .string("string")]),
                "limit": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(20)])
            ]), "required": .array([.string("query")])
        ]), effect: .readOnly
    )
    let provider: any AgentBookProvider
    var definition: AgentToolDefinition { Self.spec }

    private struct Response: Encodable {
        let success = true
        let results: [AgentBookResult]
        let count: Int
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        do {
            var page = try await provider.search(AgentBookQuery(arguments), sessionID: context.sessionId)
            // Drop whole results rather than deliver malformed JSON to the model.
            let maxChars = AgentOutputTruncationHook().maxChars
            while true {
                let output = try bookOutput(Response(results: page, count: page.count))
                if output.content.count <= maxChars || page.isEmpty { return output }
                page.removeLast()
            }
        } catch { return AgentBookError.safe(error).output }
    }
}

struct AgentZLibraryDownloadTool: AgentTool {
    static let toolName = "zlibrary_download"
    static let spec = AgentToolDefinition(
        name: toolName, displayName: "下载入库",
        description: "用本会话 zlibrary_search 返回的 result_id 下载 EPUB/TXT 到私人书架。不可传网址，不覆盖已有书籍。",
        parametersSchema: .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "properties": .object(["result_id": .object(["type": .string("string")])]),
            "required": .array([.string("result_id")])
        ]), effect: .mutating
    )
    let provider: any AgentBookProvider
    var definition: AgentToolDefinition { Self.spec }

    private func resultID(_ args: AgentJSONValue) throws -> String {
        guard case .object(let fields) = args, fields.count == 1,
              let id = args["result_id"]?.stringValue, UUID(uuidString: id) != nil else {
            throw AgentBookError.expired
        }
        return id
    }

    @MainActor func preview(_ args: AgentJSONValue, sessionID: String) -> Result<String, AgentBookError> {
        do { return .success(try provider.preview(id: resultID(args), sessionID: sessionID)) }
        catch { return .failure(.safe(error)) }
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        do {
            let result = try await provider.download(id: resultID(arguments), sessionID: context.sessionId)
            return try bookOutput(result)
        } catch { return AgentBookError.safe(error).output }
    }
}

extension AgentToolRegistry {
    func syncBookTools(_ config: AgentConfig, provider: (any AgentBookProvider)?) {
        if config.zLibrarySearchEnabled, let provider {
            register(AgentZLibrarySearchTool(provider: provider))
        } else { unregister(name: AgentZLibrarySearchTool.toolName) }
        if config.zLibraryDownloadEnabled, let provider {
            register(AgentZLibraryDownloadTool(provider: provider))
        } else { unregister(name: AgentZLibraryDownloadTool.toolName) }
    }
}
