import Foundation

/// 每次授权只访问展示的地址，不复用 App 的登录信息。
final class AgentFetchHTTP: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    static func get(_ url: URL) async throws -> (Data, String) {
        try Task.checkCancellation()
        try AgentWebFetchTool.checkAddresses(url.host ?? "")
        try Task.checkCancellation()

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/html, application/xhtml+xml, text/markdown, text/plain", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: AgentFetchHTTP())
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw AgentWebFetchTool.FetchFailure(reason: "网页返回 HTTP \(code)，本次读取已结束。")
        }
        guard let mime = http.mimeType?.lowercased(),
              ["text/html", "application/xhtml+xml", "text/plain", "text/markdown"].contains(mime) else {
            throw AgentWebFetchTool.FetchFailure(reason: "仅支持 HTML、Markdown 或纯文本。")
        }
        let tooLarge = AgentWebFetchTool.FetchFailure(reason: "网页超过 2 MiB，已停止读取。")
        guard http.expectedContentLength <= AgentWebFetchTool.maxBytes else { throw tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < AgentWebFetchTool.maxBytes else { throw tooLarge }
            if data.count % 4096 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        return (data, mime)
    }
}
