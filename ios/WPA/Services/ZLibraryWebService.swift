import Foundation
import SwiftUI
import UIKit
import WebKit

/// Only fixed, user-facing messages may cross the Agent boundary. Do not interpolate
/// WebKit errors, server responses, URLs, filenames or arbitrary page content here.
enum ZLibraryServiceError: String, LocalizedError {
    case busy = "Z-Library 正在处理其他任务，请稍后重试"
    case invalidURL = "Z-Library 地址无效，请检查域名或重新搜索"
    case navigation = "访问 Z-Library 失败，请检查连接或切换域名"
    case verificationCancelled = "已取消 Z-Library 验证"
    case timeout = "Z-Library 操作超时，请检查连接或重新验证"
    case httpError = "Z-Library 站点返回异常状态，请稍后重试、切换域名或打开验证页"
    case unconfirmedEmpty = "未能确认 Z-Library 搜索结果（可能受网络、加载或验证影响），请重试或打开验证页"
    case limit = "Z-Library 提示已达到当前访客每日下载限额"
    case login = "该资源要求登录 Z-Library 账号后才可下载"
    case wrongBook = "详情页与所选书籍不一致，已停止下载"
    case unsupported = "没有符合所选格式的 EPUB / TXT 文件"
    case download = "下载失败，请检查网络或稍后重试"
    case uploadCancelled = "已停止上传请求，重试时会先检查书架。"
    case upload = "未能确认入库成功，请刷新书架检查后再重试"

    var errorDescription: String? { rawValue }
}

@MainActor
final class ZLibraryWebService: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate {
    @Published var isSearching: Bool = false
    @Published var searchResults: [ZLibraryBookItem] = []
    @Published var searchError: String = ""
    @Published var lastSubmittedQuery: String = ""
    @Published var needsUserVerification: Bool = false
    @Published var verificationReason: String = ""
    @Published var downloadPhaseByBookId: [String: ZLibraryDownloadPhase] = [:]
    @Published private(set) var agentImportID: UUID?

    private struct PendingUpload {
        let fileURL: URL
        let filename: String
    }

    let webView: WKWebView
    @Published private var active: Operation?
    @Published private var pendingUploads: [String: PendingUpload] = [:]
    @Published private(set) var isCleaningDownloads = false
    var manualTransfer: ZLibraryBookItem? { active?.agent == false ? active?.item : nil }
    var isDownloadingAny: Bool { active?.item != nil }
    var downloadFilesBusy: Bool { isDownloadingAny || isCleaningDownloads }

    func hasPendingUpload(for bookId: String) -> Bool {
        guard let pending = pendingUploads[bookId] else { return false }
        return FileManager.default.fileExists(atPath: pending.fileURL.path)
    }

    func cleanDownloadResidue() async throws -> ZLibraryDownloadFiles.CleanupResult {
        guard !downloadFilesBusy else { throw ZLibraryServiceError.busy }
        isCleaningDownloads = true
        defer { isCleaningDownloads = false }
        let result = try await Task.detached(priority: .utility) {
            try ZLibraryDownloadFiles.clean()
        }.value
        pendingUploads = pendingUploads.filter { FileManager.default.fileExists(atPath: $0.value.fileURL.path) }
        return result
    }

    /// Identity, not book ID, distinguishes retries. Only the active operation may
    /// change the shared WebView, resolve its caller, or advance to upload.
    @MainActor private final class Operation {
        let agent: Bool
        let item: ZLibraryBookItem?
        let server: String
        let beforeUpload: @MainActor () async throws -> Void
        var onSearch: ((Result<[ZLibraryBookItem], Error>) -> Void)?
        var onImport: ((Result<EbookImportResponse, Error>) -> Void)?
        var worker: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var uploading = false
        var navigation: WKNavigation?
        var committed = false
        var mainFrameStatusCode: Int?
        var downloadURL: URL?
        var responseURL: URL?
        var download: WKDownload?
        var observation: NSKeyValueObservation?
        var targetExtension = ""
        var tempURL: URL?
        var filename = ""

        init(agent: Bool, item: ZLibraryBookItem? = nil, server: String = "",
             beforeUpload: @escaping @MainActor () async throws -> Void = {}) {
            self.agent = agent
            self.item = item
            self.server = server
            self.beforeUpload = beforeUpload
        }
    }

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        self.webView = wv
        super.init()
        wv.navigationDelegate = self
    }

    // MARK: - Agent: never publish into the manual search results or per-book phases

    func agentSearch(query: String, zLibraryBaseURL: String) async throws -> [ZLibraryBookItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let url = buildSearchURL(baseURL: zLibraryBaseURL, query: query) else {
            throw ZLibraryServiceError.invalidURL
        }
        let op = Operation(agent: true)
        return try await waitForAgent(op, url: url) { op.onSearch = $0 }
    }

    func agentDownload(
        item: ZLibraryBookItem, zLibraryBaseURL: String, serverBaseURL: String,
        beforeUpload: @escaping @MainActor () async throws -> Void
    ) async throws -> EbookImportResponse {
        guard item.isDirectlyImportable else { throw ZLibraryServiceError.unsupported }
        guard let url = resolveURL(item.detailURL, baseURL: zLibraryBaseURL) else {
            throw ZLibraryServiceError.invalidURL
        }
        let op = Operation(agent: true, item: item, server: serverBaseURL, beforeUpload: beforeUpload)
        return try await waitForAgent(op, url: url) { op.onImport = $0 }
    }

    private func waitForAgent<T: Sendable>(
        _ op: Operation, url: URL, install: (@escaping (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard active == nil, !needsUserVerification, op.item == nil || !isCleaningDownloads else {
                throw ZLibraryServiceError.busy
            }
            return try await withCheckedThrowingContinuation { continuation in
                install { continuation.resume(with: $0) }
                start(op, url: url)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(op, error: CancellationError()) }
        }
    }

    // MARK: - Bookshelf

    func resetSearch() {
        if let op = active, !op.agent, op.item == nil { cancel(op, error: CancellationError()) }
        isSearching = false
        searchResults = []
        searchError = ""
        lastSubmittedQuery = ""
        if active == nil { closeVerification() }
    }

    func search(query: String, zLibraryBaseURL: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { resetSearch(); return }
        if let op = active, !op.agent, op.item == nil { cancel(op, error: CancellationError()) }
        guard manualTransfer == nil else { return }
        lastSubmittedQuery = trimmed
        searchResults = []
        searchError = ""
        guard active == nil else {
            searchError = ZLibraryServiceError.busy.rawValue
            return
        }
        guard let url = buildSearchURL(baseURL: zLibraryBaseURL, query: trimmed) else {
            searchError = ZLibraryServiceError.invalidURL.rawValue
            return
        }
        isSearching = true
        let op = Operation(agent: false)
        op.onSearch = { [weak self] result in
            self?.isSearching = false
            switch result {
            case .success(let items): self?.searchResults = items
            case .failure(let error): self?.searchError = error.localizedDescription
            }
        }
        start(op, url: url)
    }

    func downloadAndImport(
        item: ZLibraryBookItem, zLibraryBaseURL: String, serverBaseURL: String,
        onImported: @escaping @MainActor (EbookImportResponse) async -> Void
    ) {
        if let op = active, !op.agent, op.item?.id == item.id { return }
        guard active == nil, !isCleaningDownloads else {
            downloadPhaseByBookId[item.id] = .failed(ZLibraryServiceError.busy.rawValue)
            return
        }
        let makeOp: () -> Operation = { [weak self] in
            let op = Operation(agent: false, item: item, server: serverBaseURL)
            op.onImport = { [weak self] result in
                switch result {
                case .success(let response):
                    self?.downloadPhaseByBookId[item.id] = .done
                    Task { await onImported(response) }
                case .failure(let error):
                    self?.downloadPhaseByBookId[item.id] = .failed(error.localizedDescription)
                }
            }
            return op
        }
        if let pending = pendingUploads[item.id] {
            if FileManager.default.fileExists(atPath: pending.fileURL.path) {
                let op = makeOp()
                op.tempURL = pending.fileURL
                op.filename = pending.filename
                active = op
                closeVerification()
                webView.stopLoading()
                DebugLogStore.log("ZLIB", "复用本地临时文件直接重试上传 bookId=\(item.id)")
                startUpload(op, item: item, file: pending.fileURL)
                return
            }
            pendingUploads.removeValue(forKey: item.id)
            downloadPhaseByBookId[item.id] = .failed("临时文件已失效，请确认后重新下载。")
            return
        }
        guard let url = resolveURL(item.detailURL, baseURL: zLibraryBaseURL) else {
            downloadPhaseByBookId[item.id] = .failed(ZLibraryServiceError.invalidURL.rawValue)
            return
        }
        let op = makeOp()
        downloadPhaseByBookId[item.id] = .fetchingDetail
        start(op, url: url)
    }

    func openVerificationSheet(reason: String = "请完成页面验证后等待自动继续，或点击右上角关闭。") {
        guard active?.agent != true, active?.item == nil else { return }
        showVerification(reason)
    }

    private func showVerification(_ reason: String) {
        verificationReason = reason
        needsUserVerification = true
    }

    private func closeVerification() {
        needsUserVerification = false
        verificationReason = ""
    }

    func dismissVerificationSheetByUser() {
        guard needsUserVerification else { return }
        closeVerification()
        if let op = active { cancel(op, error: ZLibraryServiceError.verificationCancelled) }
    }

    func reloadCurrentPage() {
        guard needsUserVerification else { return }
        if let op = active {
            op.committed = false
            op.navigation = webView.reload()
        } else { webView.reload() }
    }

    // MARK: - Shared lifecycle

    private func start(_ op: Operation, url: URL) {
        active = op
        closeVerification()
        webView.stopLoading()
        if op.item == nil {
            DebugLogStore.log("ZLIB", "开始\(op.agent ? "Agent" : "手动")搜索")
        }
        op.navigation = webView.load(URLRequest(url: url))
        op.deadline = Task { [weak self, weak op] in
            guard let op else { return }
            do { try await Task.sleep(for: .seconds(op.item == nil ? 120 : 300)) }
            catch { return }
            self?.cancel(op, error: ZLibraryServiceError.timeout)
        }
        op.worker = Task { [weak self, weak op] in
            guard let self, let op else { return }
            do { try await poll(op, url: url) }
            catch where Task.isCancelled { return } // WKDownload took over, or already released.
            catch { cancel(op, error: error) }
        }
    }

    private func cancel(_ op: Operation, error: Error) {
        guard active === op else { return }
        // After POST dispatch the caller may leave, but the service owns the file
        // and the exclusive slot until APIClient returns (600 s transfer timeout).
        if !op.uploading { release(op) }
        op.onSearch?(.failure(error))
        op.onImport?(.failure(error))
        op.onSearch = nil
        op.onImport = nil
    }

    private func release(_ op: Operation) {
        active = nil
        op.deadline?.cancel()
        op.worker?.cancel()
        op.observation?.invalidate()
        let tempURL = op.tempURL
        if let download = op.download {
            download.cancel { _ in
                if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
            }
        } else if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
        webView.stopLoading()
        closeVerification()
    }

    // MARK: - Search / detail / download response

    private func poll(_ op: Operation, url: URL) async throws {
        var ticks = 0, blocked = 0, empty = 0, noResultStreak = 0
        while active === op, op.responseURL == nil {
            try await Task.sleep(for: .milliseconds(800))
            guard active === op, op.responseURL == nil else { return }
            let navigation = op.navigation
            // While a provisional load is pending evaluateJavaScript still sees
            // the previous document, possibly a different book or search query.
            let script = op.item == nil ? Self.searchExtractJS : Self.detailExtractJS
            let state = op.committed ? await evaluate(script) : nil
            guard active === op, op.responseURL == nil else { return }
            guard navigation === op.navigation else { continue }
            let complete = state?["readyState"] as? String == "complete"
            if op.item == nil {
                if complete {
                    empty += 1
                    noResultStreak = (state?["noResults"] as? Bool == true) ? (noResultStreak + 1) : 0
                } else {
                    empty = 0
                    noResultStreak = 0
                }
                switch classifySearchState(
                    state,
                    expectedURL: url,
                    statusCode: op.mainFrameStatusCode,
                    emptyTicks: empty,
                    noResultStreak: noResultStreak
                ) {
                case .blocked:
                    empty = 0
                    noResultStreak = 0
                    blocked += 1
                    if blocked >= 4, !needsUserVerification {
                        DebugLogStore.log("ZLIB", "搜索触发验证页 status=\(op.mainFrameStatusCode.map(String.init) ?? "nil")")
                        showVerification("Z-Library 需要安全验证，完成后将自动继续。关闭将取消操作。")
                    }
                    continue
                case .results(let items):
                    logSearchOutcome("results(\(items.count))", op: op, state: state, ticks: ticks + 1, empty: empty)
                    release(op)
                    op.onSearch?(.success(items))
                    op.onSearch = nil
                    return
                case .confirmedEmpty:
                    logSearchOutcome("confirmedEmpty", op: op, state: state, ticks: ticks + 1, empty: empty)
                    release(op)
                    op.onSearch?(.success([]))
                    op.onSearch = nil
                    return
                case .httpError:
                    logSearchOutcome("httpError", op: op, state: state, ticks: ticks + 1, empty: empty)
                    throw ZLibraryServiceError.httpError
                case .unconfirmed:
                    logSearchOutcome("unconfirmed", op: op, state: state, ticks: ticks + 1, empty: empty)
                    throw ZLibraryServiceError.unconfirmedEmpty
                case .waiting:
                    blocked = 0
                    ticks += 1
                    if ticks >= 32 {
                        logSearchOutcome("timeout", op: op, state: state, ticks: ticks, empty: empty)
                        throw ZLibraryServiceError.timeout
                    }
                    continue
                }
            }
            if state?["blocked"] as? Bool == true {
                blocked += 1
                if blocked >= 4, !needsUserVerification {
                    showVerification("Z-Library 需要安全验证，完成后将自动继续。关闭将取消操作。")
                }
                continue
            }
            blocked = 0
            ticks += 1
            if let item = op.item {
                if let message = state?["limitMessage"] as? String, !message.isEmpty {
                    throw message.contains("登录") ? ZLibraryServiceError.login : ZLibraryServiceError.limit
                }
                if op.downloadURL != nil {
                    if ticks >= 25 { throw ZLibraryServiceError.timeout }
                    continue
                }
                let required = op.agent ? item.normalizedExtension : ""
                if let picked = pickPreferredDownloadLink(from: state, baseURL: url, requiredFormat: required) {
                    if op.agent {
                        guard let page = state?["pageURL"] as? String, let current = URL(string: page),
                              current.scheme?.lowercased() == url.scheme?.lowercased(),
                              current.host?.lowercased() == url.host?.lowercased(), current.port == url.port,
                              current.standardized.pathComponents.prefix(3).elementsEqual(["/", "book", item.bookId])
                        else { throw ZLibraryServiceError.wrongBook }
                    }
                    closeVerification()
                    op.targetExtension = picked.ext
                    op.downloadURL = picked.url
                    op.committed = false
                    op.navigation = webView.load(URLRequest(url: picked.url))
                    if !op.agent { downloadPhaseByBookId[item.id] = .downloading(progress: 0) }
                    ticks = 0
                    continue
                }
                if complete, ticks >= 4,
                   (state?["unsupportedFormats"] as? [String])?.isEmpty == false ||
                    (state?["links"] as? [[String: Any]])?.isEmpty == false {
                    throw ZLibraryServiceError.unsupported
                }
            }
            if ticks >= 32 { throw ZLibraryServiceError.timeout }
        }
    }

    private func logSearchOutcome(_ outcome: String, op: Operation, state: [String: Any]?, ticks: Int, empty: Int) {
        let status = op.mainFrameStatusCode.map(String.init) ?? "nil"
        let ready = state?["readyState"] as? String ?? "nil"
        let isSearch = (state?["isSearchPath"] as? Bool) ?? false
        let hasShell = (state?["hasSearchShell"] as? Bool) ?? false
        let noResult = (state?["noResults"] as? Bool) ?? false
        let cards = (state?["rawCardCount"] as? Int) ?? -1
        let links = (state?["rawBookLinkCount"] as? Int) ?? -1
        let bodyLen = (state?["bodyLength"] as? Int) ?? -1
        DebugLogStore.log(
            "ZLIB",
            "搜索结束 \(outcome) · status=\(status) ready=\(ready) search=\(isSearch) shell=\(hasShell) noRes=\(noResult) cards=\(cards) links=\(links) body=\(bodyLen) ticks=\(ticks) empty=\(empty)"
        )
    }

    private func evaluate(_ script: String) async -> [String: Any]? {
        let text: String? = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { value, _ in continuation.resume(returning: value as? String) }
        }
        guard let text else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let navigation, let op = active, op.item == nil, op.responseURL == nil else { return }
        // Track client-side JS/meta redirects during search or verification without
        // accepting stale callbacks from an uncommitted previous load.
        guard op.committed || op.navigation === navigation else { return }
        op.navigation = navigation
        op.committed = false
        op.mainFrameStatusCode = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let navigation, let op = active, op.navigation === navigation else { return }
        op.committed = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }

    private func navigationFailed(_ navigation: WKNavigation?, error: Error) {
        guard let navigation, let op = active, op.navigation === navigation, op.responseURL == nil else { return }
        let ns = error as NSError
        // A policy handoff to WKDownload interrupts navigation normally.
        if (ns.domain == "WebKitErrorDomain" && ns.code == 102) || ns.code == NSURLErrorCancelled { return }
        if op.item == nil {
            DebugLogStore.log("ZLIB", "搜索导航失败 domain=\(ns.domain) code=\(ns.code)")
        }
        cancel(op, error: ZLibraryServiceError.navigation)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Only a programmatic load of the selected link may initiate an import.
        if navigationAction.shouldPerformDownload { decisionHandler(.cancel); return }
        if let op = active, op.agent, op.downloadURL != nil, navigationAction.targetFrame?.isMainFrame == true {
            guard let url = navigationAction.request.url,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  !url.path.contains("/dl/") || url == op.downloadURL else {
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let http = navigationResponse.response as? HTTPURLResponse
        if navigationResponse.isForMainFrame, let op = active, op.responseURL == nil, let http {
            op.mainFrameStatusCode = http.statusCode
        }
        let disp = (http?.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
        let mime = (http?.mimeType ?? "").lowercased()
        let ebook = mime.contains("epub") || mime == "application/octet-stream"
            || mime == "application/zip" || (active?.downloadURL != nil && mime == "text/plain")
        guard !navigationResponse.canShowMIMEType || disp.contains("attachment") || ebook else {
            decisionHandler(.allow)
            return
        }
        guard let op = active, op.downloadURL != nil, op.responseURL == nil,
              navigationResponse.isForMainFrame, let http, (200...299).contains(http.statusCode),
              let url = http.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              !op.agent || !op.committed || url == op.downloadURL else {
            decisionHandler(.cancel)
            return
        }
        op.responseURL = url
        op.worker?.cancel()
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard let op = active, let item = op.item, let expected = op.responseURL,
              navigationResponse.response.url == expected, op.download == nil, op.tempURL == nil,
              let request = download.originalRequest?.url,
              request == op.downloadURL || request == expected else {
            download.cancel { _ in }
            return
        }
        op.download = download
        download.delegate = self
        closeVerification()
        guard !op.agent else { return }
        op.observation = download.progress.observe(\.fractionCompleted, options: [.new]) { [weak self, weak op] progress, _ in
            let fraction = min(max(progress.fractionCompleted, 0), 1)
            Task { @MainActor in
                guard let self, let op, self.active === op, op.download != nil else { return }
                self.downloadPhaseByBookId[item.id] = .downloading(progress: fraction)
            }
        }
    }

    // MARK: - WKDownloadDelegate

    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        guard let op = active, op.download === download, op.tempURL == nil else {
            completionHandler(nil)
            return
        }
        let trimmed = suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "book.\(op.targetExtension)" : trimmed
        let ext = (name as NSString).pathExtension.lowercased()
        let required = op.item?.normalizedExtension.lowercased() ?? ""
        let mime = response.mimeType?.lowercased() ?? ""
        if op.agent, (!ext.isEmpty && !["epub", "txt"].contains(ext)) ||
            (!required.isEmpty && !ext.isEmpty && ext != required) ||
            (required == "txt" && (mime.contains("epub") || mime == "application/zip")) ||
            (required == "epub" && mime == "text/plain") {
            completionHandler(nil)
            cancel(op, error: ZLibraryServiceError.unsupported)
            return
        }
        // Do not let the server infer a different format for extensionless names.
        let filename = op.agent && ext.isEmpty && !required.isEmpty ? "book.\(required)" : name
        op.filename = filename.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let dest = ZLibraryDownloadFiles.destination()
        op.tempURL = dest
        completionHandler(dest)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let op = active, op.download === download else { return }
        cancel(op, error: ZLibraryServiceError.download)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let op = active, op.download === download, let item = op.item else { return }
        op.observation?.invalidate()
        op.download = nil
        guard let file = op.tempURL else { cancel(op, error: ZLibraryServiceError.download); return }
        startUpload(op, item: item, file: file)
    }

    private func makeUploadProgressHandler(for op: Operation, itemId: String) -> @Sendable (Double) -> Void {
        { [weak self, weak op] fraction in
            let clamped = min(max(fraction, 0), 1)
            Task { @MainActor in
                guard let self, let op, self.active === op, op.uploading else { return }
                self.downloadPhaseByBookId[itemId] = .uploading(progress: clamped)
            }
        }
    }

    func cancelManualUpload(for id: String) {
        guard let op = active, manualTransfer?.id == id,
              case .uploading = downloadPhaseByBookId[id] else { return }
        failUpload(op, error: ZLibraryServiceError.uploadCancelled)
    }

    private func failUpload(_ op: Operation, error: Error) {
        guard active === op else { return }
        op.uploading = false
        if !op.agent, let id = op.item?.id, let file = op.tempURL,
           FileManager.default.fileExists(atPath: file.path) {
            pendingUploads[id] = PendingUpload(fileURL: file, filename: op.filename)
            // Detach from op so release() preserves the downloaded file for upload retry.
            op.tempURL = nil
        }
        cancel(op, error: error)
    }

    private func startUpload(_ op: Operation, item: ZLibraryBookItem, file: URL) {
        if !op.agent { downloadPhaseByBookId[item.id] = .uploading(progress: 0) }
        let itemId = item.id
        let onProgress: (@Sendable (Double) -> Void)? = op.agent
            ? nil
            : makeUploadProgressHandler(for: op, itemId: itemId)
        op.worker = Task { [self] in
            guard active === op else { return }
            do {
                if !op.agent, pendingUploads[itemId] != nil {
                    // A cancelled request may already have committed on the VPS.
                    guard !item.expectedBookKey.isEmpty else { throw ZLibraryServiceError.wrongBook }
                    let books = try await APIClient.shared.fetchBooks(baseURL: op.server)
                    guard active === op else { return }
                    if books.contains(where: { $0.bookKey == item.expectedBookKey }) {
                        pendingUploads[itemId] = nil
                        downloadPhaseByBookId[itemId] = .done
                        release(op)
                        return
                    }
                }
                try await op.beforeUpload()
                try Task.checkCancellation()
            } catch {
                failUpload(op, error: error)
                return
            }
            guard active === op else { return }
            op.uploading = true
            op.deadline?.cancel()
            do {
                let response = try await APIClient.shared.uploadEbook(
                    baseURL: op.server, fileURL: file, filename: op.filename,
                    bookTitle: item.title, bookId: item.bookId, author: item.author,
                    siteName: "Z-Library", catalogURL: item.detailURL, year: item.year,
                    onProgress: onProgress
                )
                guard active === op else { return }
                guard response.ok else { throw ZLibraryServiceError.upload }
                if response.bookFormat.lowercased() == "epub", !response.bookKey.isEmpty {
                    // 原版 EPUB 上传成功后顺手保存在本机，打开即离线可读
                    try? EpubLocalStore.shared.saveImportedEpub(bookKey: response.bookKey, from: file)
                }
                if !op.agent { pendingUploads.removeValue(forKey: itemId) }
                release(op)
                if op.agent { agentImportID = UUID() }
                op.onImport?(.success(response))
                op.onImport = nil
            } catch {
                failUpload(op, error: op.agent ? ZLibraryServiceError.upload : error)
            }
        }
    }
}
