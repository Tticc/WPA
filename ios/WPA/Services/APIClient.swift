import Foundation
import UIKit

enum APIError: LocalizedError {
    case invalidURL
    case badStatus(Int, String)
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务地址格式无效"
        case .badStatus(let code, let msg):
            return msg.isEmpty ? "服务器返回错误 (\(code))" : msg
        case .decodingFailed(let msg):
            return "数据解析失败：\(msg)"
        }
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let onProgress: @Sendable (Double) -> Void
    private var lastReportedFraction: Double = -1
    private var lastReportedTime: TimeInterval = 0

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = min(max(Double(totalBytesSent) / Double(totalBytesExpectedToSend), 0), 1)
        let now = Date().timeIntervalSinceReferenceDate
        let shouldReport: Bool = {
            lock.lock()
            defer { lock.unlock() }
            if fraction >= 1.0 && lastReportedFraction < 1.0 {
                lastReportedFraction = 1.0
                lastReportedTime = now
                return true
            }
            if fraction != lastReportedFraction,
               lastReportedFraction < 0 || (fraction - lastReportedFraction >= 0.01) || (now - lastReportedTime >= 0.1) {
                lastReportedFraction = fraction
                lastReportedTime = now
                return true
            }
            return false
        }()
        if shouldReport {
            onProgress(fraction)
        }
    }
}

final class APIClient {
    static let shared = APIClient()

    private let session: URLSession
    /// 大文件（原版 EPUB 上传/下载）专用会话：避免被常规 API 的 75s 整单上限截断。
    private let transferSession: URLSession
    private let decoder: JSONDecoder

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 75
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)

        let transferCfg = URLSessionConfiguration.default
        transferCfg.timeoutIntervalForRequest = 60
        transferCfg.timeoutIntervalForResource = 600
        transferCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.transferSession = URLSession(configuration: transferCfg)
        self.decoder = JSONDecoder()

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // App 切回前台时清理后台挂起留下的僵死 TCP/HTTP2 连接，避免刷书架一直超时离线
            self?.session.reset {}
            self?.transferSession.reset {}
            DebugLogStore.log("HTTP", "已重置 URLSession 连接池")
        }
    }

    static func isTransientNetworkError(_ error: Error) -> Bool {
        if case let .badStatus(code, _) = error as? APIError {
            return (502...504).contains(code)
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

    private func makeURL(baseURL: String, path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var comp = URLComponents(string: baseURL + path) else {
            throw APIError.invalidURL
        }
        if !queryItems.isEmpty {
            comp.queryItems = queryItems
        }
        guard let url = comp.url else {
            throw APIError.invalidURL
        }
        return url
    }

    private func requestJSON<T: Decodable>(_ type: T.Type, url: URL, method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let resp: URLResponse
        let start = Date()
        let pathDesc = url.path + (url.query.map { "?\($0.prefix(60))" } ?? "")
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let nsErr = error as NSError
            DebugLogStore.log("HTTP", "ERR \(method) \(pathDesc) [\(url.host ?? "")] \(ms)ms \(nsErr.domain)(\(nsErr.code)): \(nsErr.localizedDescription)")
            if nsErr.domain == NSURLErrorDomain {
                session.reset {}
            }
            throw error
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if let http = resp as? HTTPURLResponse {
            DebugLogStore.log("HTTP", "\(http.statusCode) \(method) \(pathDesc) [\(url.host ?? "")] \(ms)ms \(data.count)B")
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? ""
            throw APIError.badStatus(http.statusCode, errMsg)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    private func postFormRedirect(url: URL, params: [String: String]) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        var comp = URLComponents()
        comp.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = (comp.percentEncodedQuery ?? "").data(using: .utf8)
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...399).contains(http.statusCode) {
            throw APIError.badStatus(http.statusCode, "请求失败")
        }
    }

    // MARK: - Health & Books

    func healthCheck(baseURL: String) async -> Bool {
        guard let url = try? makeURL(baseURL: baseURL, path: "/health") else { return false }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 4
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func fetchVPSMetrics(baseURL: String) async throws -> VPSMetrics {
        let url = try makeURL(baseURL: baseURL, path: "/api/vps")
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        // 高频轮询取消时不重置书架共用的连接池，也不刷屏调试日志。
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let message = http.statusCode == 404 ? "书架服务尚未启用 VPS 监控" : "无法获取主机指标 (\(http.statusCode))"
            throw APIError.badStatus(http.statusCode, message)
        }
        return try decoder.decode(VPSMetrics.self, from: data)
    }

    func fetchBooks(baseURL: String, query: String = "") async throws -> [Book] {
        var items: [URLQueryItem] = []
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        let url = try makeURL(baseURL: baseURL, path: "/api/books", queryItems: items)
        let res = try await requestJSON(BooksResponse.self, url: url)
        guard res.ok else { throw APIError.decodingFailed("书架查询失败") }
        return res.books
    }

    func fetchBookDetail(baseURL: String, bookKey: String) async throws -> BookDetailResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/book", queryItems: [
            URLQueryItem(name: "key", value: bookKey)
        ])
        return try await requestJSON(BookDetailResponse.self, url: url)
    }

    func fetchReadTarget(baseURL: String, bookKey: String) async throws -> ReadTargetResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/read-target", queryItems: [
            URLQueryItem(name: "key", value: bookKey)
        ])
        return try await requestJSON(ReadTargetResponse.self, url: url)
    }

    func fetchChapter(baseURL: String, chapterUrl: String, sync: Bool = true) async throws -> ChapterContent {
        let url = try makeURL(baseURL: baseURL, path: "/api/cache", queryItems: [
            URLQueryItem(name: "url", value: chapterUrl),
            URLQueryItem(name: "sync", value: sync ? "1" : "0")
        ])
        return try await requestJSON(ChapterContent.self, url: url)
    }

    func fetchChaptersBatch(baseURL: String, startUrl: String, count: Int = 30, includeStart: Bool = true, sync: Bool = false) async throws -> [ChapterContent] {
        let url = try makeURL(baseURL: baseURL, path: "/api/cache/batch", queryItems: [
            URLQueryItem(name: "url", value: startUrl),
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "include_start", value: includeStart ? "1" : "0"),
            URLQueryItem(name: "sync", value: sync ? "1" : "0")
        ])
        let res = try await requestJSON(BatchCacheResponse.self, url: url)
        return res.chapters
    }

    func syncProgress(baseURL: String, bookKey: String, chapterTitle: String, chapterUrl: String) async throws {
        let url = try makeURL(baseURL: baseURL, path: "/api/progress")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "book_key": bookKey,
            "chapter_title": chapterTitle,
            "chapter_url": chapterUrl
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw APIError.badStatus(http.statusCode, "同步进度失败")
        }
    }

    func togglePin(baseURL: String, bookKey: String) async throws {
        let url = try makeURL(baseURL: baseURL, path: "/pin")
        try await postFormRedirect(url: url, params: ["book_key": bookKey])
    }

    func deleteBook(baseURL: String, bookKey: String) async throws {
        let url = try makeURL(baseURL: baseURL, path: "/delete")
        try await postFormRedirect(url: url, params: ["book_key": bookKey])
    }

    // MARK: - Vocab

    func fetchVocabList(baseURL: String, page: Int = 1, size: Int = 30, desc: Bool = true, query: String = "", filter: String = "all") async throws -> VocabListResponse {
        var items = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "size", value: String(size)),
            URLQueryItem(name: "desc", value: desc ? "1" : "0"),
            URLQueryItem(name: "filter", value: filter)
        ]
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        let url = try makeURL(baseURL: baseURL, path: "/api/vocab/list", queryItems: items)
        return try await requestJSON(VocabListResponse.self, url: url)
    }

    func drawNewWord(baseURL: String) async throws -> VocabActionResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/vocab/draw")
        return try await requestJSON(VocabActionResponse.self, url: url, method: "POST", body: [:])
    }

    func setWordMastered(baseURL: String, wordId: Int, mastered: Bool) async throws -> VocabActionResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/vocab/master")
        return try await requestJSON(VocabActionResponse.self, url: url, method: "POST", body: [
            "id": wordId,
            "mastered": mastered
        ])
    }

    func fetchVocabWord(baseURL: String, wordId: Int? = nil, seq: Int? = nil) async throws -> VocabActionResponse {
        var items: [URLQueryItem] = []
        if let wordId {
            items.append(URLQueryItem(name: "id", value: String(wordId)))
        }
        if let seq {
            items.append(URLQueryItem(name: "seq", value: String(seq)))
        }
        let url = try makeURL(baseURL: baseURL, path: "/api/vocab/word", queryItems: items)
        return try await requestJSON(VocabActionResponse.self, url: url)
    }

    // MARK: - Bark Push Config

    func fetchBarkConfig(baseURL: String) async throws -> BarkConfigResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/bark/config")
        return try await requestJSON(BarkConfigResponse.self, url: url)
    }

    func saveBarkConfig(baseURL: String, barkServer: String, barkKey: String?, enabled: Bool) async throws -> BarkConfigResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/bark/config")
        var body: [String: Any] = [
            "bark_server": barkServer,
            "enabled": enabled
        ]
        if let barkKey, !barkKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["bark_key"] = barkKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await requestJSON(BarkConfigResponse.self, url: url, method: "POST", body: body)
    }

    func testBarkPush(baseURL: String) async throws -> BarkActionResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/bark/test")
        return try await requestJSON(BarkActionResponse.self, url: url, method: "POST", body: [:])
    }

    func triggerVocabPushNow(baseURL: String) async throws -> VocabActionResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/vocab/push-now")
        return try await requestJSON(VocabActionResponse.self, url: url, method: "POST", body: [:])
    }

    // MARK: - Ebook Upload & Import

    func uploadEbook(
        baseURL: String,
        fileURL: URL,
        filename: String,
        bookTitle: String,
        bookId: String,
        author: String,
        siteName: String = "Z-Library",
        catalogURL: String = "",
        year: String = "",
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> EbookImportResponse {
        var items = [
            URLQueryItem(name: "filename", value: filename),
            URLQueryItem(name: "book_title", value: bookTitle),
            URLQueryItem(name: "book_id", value: bookId),
            URLQueryItem(name: "author", value: author),
            URLQueryItem(name: "site_name", value: siteName),
            URLQueryItem(name: "catalog_url", value: catalogURL)
        ]
        if !year.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "year", value: year.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let url = try makeURL(baseURL: baseURL, path: "/api/import/ebook", queryItems: items)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let progressDelegate = onProgress.map { UploadProgressDelegate(onProgress: $0) }
        let start = Date()
        let (data, resp) = try await transferSession.upload(for: req, fromFile: fileURL, delegate: progressDelegate)
        let _ = progressDelegate
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if let http = resp as? HTTPURLResponse {
            let speedText: String
            if fileBytes > 0 && ms > 0 {
                let kbps = (Double(fileBytes) / 1024.0) / (Double(ms) / 1000.0)
                speedText = String(format: " up=%lldB %.1fKB/s", fileBytes, kbps)
            } else if fileBytes > 0 {
                speedText = " up=\(fileBytes)B"
            } else {
                speedText = ""
            }
            DebugLogStore.log("HTTP", "\(http.statusCode) POST /api/import/ebook \(ms)ms\(speedText) resp=\(data.count)B")
            if !(200...299).contains(http.statusCode) {
                let errMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? ""
                throw APIError.badStatus(http.statusCode, errMsg.isEmpty ? "导入电子书失败 (\(http.statusCode))" : errMsg)
            }
        }
        do {
            return try decoder.decode(EbookImportResponse.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - 原版 EPUB 接口

    func fetchEpubMeta(baseURL: String, bookKey: String) async throws -> EpubMeta {
        let url = try makeURL(
            baseURL: baseURL,
            path: "/api/epub/meta",
            queryItems: [URLQueryItem(name: "key", value: bookKey)]
        )
        let resp = try await requestJSON(EpubMetaResponse.self, url: url)
        guard resp.ok, let meta = resp.meta else {
            throw APIError.badStatus(404, resp.error ?? "未能获取 EPUB 目录")
        }
        return meta
    }

    func downloadEpubFile(baseURL: String, bookKey: String) async throws -> URL {
        let url = try makeURL(
            baseURL: baseURL,
            path: "/api/epub/file",
            queryItems: [URLQueryItem(name: "key", value: bookKey)]
        )
        var req = URLRequest(url: url)
        req.timeoutInterval = 600
        let start = Date()
        let (tempURL, resp) = try await transferSession.download(for: req)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if let http = resp as? HTTPURLResponse {
            DebugLogStore.log("HTTP", "\(http.statusCode) GET /api/epub/file \(ms)ms")
            if !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tempURL)
                throw APIError.badStatus(http.statusCode, "下载 EPUB 失败 (\(http.statusCode))")
            }
        }
        return tempURL
    }

    func fetchEpubProgress(baseURL: String, bookKey: String) async throws -> EpubProgress? {
        let url = try makeURL(
            baseURL: baseURL,
            path: "/api/epub/progress",
            queryItems: [URLQueryItem(name: "key", value: bookKey)]
        )
        let resp = try await requestJSON(EpubProgressResponse.self, url: url)
        return resp.progress
    }

    func updateBookMeta(
        baseURL: String,
        bookKey: String,
        category: String? = nil,
        categorySource: String? = nil,
        readFinished: Bool? = nil
    ) async throws -> Book? {
        let url = try makeURL(baseURL: baseURL, path: "/api/book/meta")
        var body: [String: Any] = ["book_key": bookKey]
        if let category { body["category"] = category }
        if let categorySource { body["category_source"] = categorySource }
        if let readFinished { body["read_finished"] = readFinished }
        let resp = try await requestJSON(BookMetaResponse.self, url: url, method: "POST", body: body)
        return resp.book
    }

    func downloadEpubCover(baseURL: String, bookKey: String) async -> Data? {
        guard let url = try? makeURL(
            baseURL: baseURL,
            path: "/api/epub/cover",
            queryItems: [URLQueryItem(name: "key", value: bookKey)]
        ) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return data
    }

    func syncEpubProgress(baseURL: String, progress: EpubProgress) async throws {
        let url = try makeURL(baseURL: baseURL, path: "/api/epub/progress")
        let body: [String: Any] = [
            "book_key": progress.bookKey,
            "spine_index": progress.spineIndex,
            "chapter_href": progress.chapterHref,
            "chapter_title": progress.chapterTitle,
            "scroll_ratio": progress.scrollRatio
        ]
        _ = try await requestJSON(EpubProgressResponse.self, url: url, method: "POST", body: body)
    }

    func uploadReadingSessions(
        baseURL: String,
        sessions: [PendingReadingSession]
    ) async throws -> ReadingSessionsUploadResponse {
        let url = try makeURL(baseURL: baseURL, path: "/api/reading/sessions")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: [PendingReadingSession]] = ["sessions": sessions]
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw APIError.badStatus(0, "无 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw APIError.badStatus(http.statusCode, text)
        }
        return try JSONDecoder().decode(ReadingSessionsUploadResponse.self, from: data)
    }
}
