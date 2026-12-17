import Foundation
import SwiftUI
import UIKit
import WebKit

@MainActor
final class ZLibraryWebService: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate {
    @Published var isSearching: Bool = false
    @Published var searchResults: [ZLibraryBookItem] = []
    @Published var searchError: String = ""
    @Published var lastSubmittedQuery: String = ""
    @Published var needsUserVerification: Bool = false
    @Published var verificationReason: String = ""
    @Published var downloadPhaseByBookId: [String: ZLibraryDownloadPhase] = [:]

    let webView: WKWebView

    private var searchTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var progressObservation: NSKeyValueObservation?
    private var activeDownload: WKDownload?
    private var activeDownloadContext: DownloadContext?
    private var userClosedVerification: Bool = false

    private struct DownloadContext {
        let item: ZLibraryBookItem
        let targetExtension: String
        let serverBaseURL: String
        let onImported: @MainActor (EbookImportResponse) async -> Void
        var tempFileURL: URL?
        var suggestedFilename: String = ""
        var didStartDownload: Bool = false
        var terminalMessage: String?
    }

    var isDownloadingAny: Bool {
        activeDownloadContext != nil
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

    func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchResults = []
        searchError = ""
        lastSubmittedQuery = ""
        if !isDownloadingAny {
            needsUserVerification = false
            verificationReason = ""
        }
    }

    func openVerificationSheet(reason: String = "请完成页面验证后等待自动继续，或点击右上角关闭。") {
        userClosedVerification = false
        verificationReason = reason
        needsUserVerification = true
    }

    func dismissVerificationSheetByUser() {
        userClosedVerification = true
        needsUserVerification = false
    }

    func reloadCurrentPage() {
        webView.reload()
    }

    func search(query: String, zLibraryBaseURL: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetSearch()
            return
        }
        guard !isDownloadingAny else {
            searchError = "当前正在下载导入书籍，请稍后再搜索"
            return
        }

        searchTask?.cancel()
        lastSubmittedQuery = trimmed
        searchResults = []
        searchError = ""
        isSearching = true
        userClosedVerification = false

        guard let searchURL = buildSearchURL(baseURL: zLibraryBaseURL, query: trimmed) else {
            isSearching = false
            searchError = "Z-Library 域名格式无效，请在「设置」检查"
            return
        }

        searchTask = Task { [weak self] in
            await self?.runSearch(url: searchURL)
        }
    }

    func downloadAndImport(
        item: ZLibraryBookItem,
        zLibraryBaseURL: String,
        serverBaseURL: String,
        onImported: @escaping @MainActor (EbookImportResponse) async -> Void
    ) {
        if let existing = activeDownloadContext {
            if existing.item.id == item.id { return }
            downloadPhaseByBookId[item.id] = .failed("已有另一本书正在下载导入，请稍候")
            return
        }

        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        userClosedVerification = false
        downloadPhaseByBookId[item.id] = .fetchingDetail

        downloadTask = Task { [weak self] in
            await self?.runDownloadFlow(
                item: item,
                zLibraryBaseURL: zLibraryBaseURL,
                serverBaseURL: serverBaseURL,
                onImported: onImported
            )
        }
    }

    // MARK: - Search Pipeline

    private func runSearch(url: URL) async {
        webView.load(URLRequest(url: url))
        var activeTicks = 0
        var blockedTicks = 0
        var completeEmptyTicks = 0

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(800))
            if Task.isCancelled { return }

            if needsUserVerification {
                let state = await evalJSON(Self.searchExtractJS)
                let isBlocked = (state?["blocked"] as? Bool) ?? false
                if !isBlocked, let items = parseSearchItems(from: state, fallbackBase: url), !items.isEmpty {
                    needsUserVerification = false
                    verificationReason = ""
                    searchResults = items
                    searchError = ""
                    isSearching = false
                    return
                }
                continue
            }

            activeTicks += 1
            let state = await evalJSON(Self.searchExtractJS)
            let isBlocked = (state?["blocked"] as? Bool) ?? false
            let readyState = (state?["readyState"] as? String) ?? ""
            let items = parseSearchItems(from: state, fallbackBase: url) ?? []

            if !items.isEmpty && !isBlocked {
                searchResults = items
                searchError = ""
                isSearching = false
                return
            }

            if isBlocked {
                blockedTicks += 1
                if blockedTicks >= 4 && !userClosedVerification {
                    openVerificationSheet(reason: "Z-Library 需要人机/防火墙验证，完成后将自动继续搜索")
                } else if userClosedVerification && blockedTicks >= 12 {
                    isSearching = false
                    searchError = "未完成安全验证，可点「打开验证页」继续"
                    return
                }
                continue
            }

            blockedTicks = 0
            if readyState == "complete" {
                let isNoResult = (state?["noResults"] as? Bool) ?? false
                if isNoResult {
                    searchResults = []
                    searchError = ""
                    isSearching = false
                    return
                }
                completeEmptyTicks += 1
                if completeEmptyTicks >= 6 {
                    searchResults = []
                    searchError = ""
                    isSearching = false
                    return
                }
            }

            if activeTicks >= 32 {
                isSearching = false
                searchError = "Z-Library 搜索超时，请检查代理连接或切换域名"
                return
            }
        }
    }

    // MARK: - Detail -> Download -> Upload Pipeline

    private func runDownloadFlow(
        item: ZLibraryBookItem,
        zLibraryBaseURL: String,
        serverBaseURL: String,
        onImported: @escaping @MainActor (EbookImportResponse) async -> Void
    ) async {
        guard let detailURL = resolveURL(item.detailURL, baseURL: zLibraryBaseURL) else {
            downloadPhaseByBookId[item.id] = .failed("书籍详情链接无效")
            return
        }

        webView.load(URLRequest(url: detailURL))
        var activeTicks = 0
        var blockedTicks = 0
        var chosenDownloadURL: URL?
        var chosenExt = "epub"

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(750))
            if Task.isCancelled { return }

            let state = await evalJSON(Self.detailExtractJS)
            let isBlocked = (state?["blocked"] as? Bool) ?? false

            if needsUserVerification {
                if !isBlocked, let picked = pickPreferredDownloadLink(from: state, baseURL: detailURL) {
                    needsUserVerification = false
                    verificationReason = ""
                    chosenDownloadURL = picked.url
                    chosenExt = picked.ext
                    break
                }
                continue
            }

            activeTicks += 1
            if isBlocked {
                blockedTicks += 1
                if blockedTicks >= 4 && !userClosedVerification {
                    openVerificationSheet(reason: "进入详情页前需完成验证，完成后将自动开始下载")
                } else if userClosedVerification && blockedTicks >= 10 {
                    downloadPhaseByBookId[item.id] = .failed("已取消验证")
                    return
                }
                continue
            }

            blockedTicks = 0
            if let picked = pickPreferredDownloadLink(from: state, baseURL: detailURL) {
                chosenDownloadURL = picked.url
                chosenExt = picked.ext
                break
            }

            let readyState = (state?["readyState"] as? String) ?? ""
            if readyState == "complete" {
                if let limitMsg = state?["limitMessage"] as? String, !limitMsg.isEmpty {
                    downloadPhaseByBookId[item.id] = .failed(limitMsg)
                    return
                }
                let unsupported = (state?["unsupportedFormats"] as? [String]) ?? []
                if !unsupported.isEmpty && activeTicks >= 3 {
                    let joined = unsupported.joined(separator: "/")
                    downloadPhaseByBookId[item.id] = .failed("本书仅有 \(joined) 格式，当前纯文字模式暂不支持")
                    return
                }
            }

            if activeTicks >= 26 {
                downloadPhaseByBookId[item.id] = .failed("详情页解析超时，未能找到 EPUB / TXT 下载链接")
                return
            }
        }

        guard let dlURL = chosenDownloadURL else {
            downloadPhaseByBookId[item.id] = .failed("未找到可下载的 EPUB / TXT 链接")
            return
        }

        activeDownloadContext = DownloadContext(
            item: item,
            targetExtension: chosenExt,
            serverBaseURL: serverBaseURL,
            onImported: onImported
        )
        downloadPhaseByBookId[item.id] = .downloading(progress: 0)
        webView.load(URLRequest(url: dlURL))

        // 兜底监控：如果服务器未触发附件下载（比如跳去了验证页或限额提示页）
        var waitTicks = 0
        while activeDownloadContext?.item.id == item.id && !(activeDownloadContext?.didStartDownload ?? false) {
            try? await Task.sleep(for: .milliseconds(800))
            if Task.isCancelled {
                cleanupActiveDownload(errorMessage: "下载已取消")
                return
            }
            if activeDownloadContext?.didStartDownload ?? false { break }

            let state = await evalJSON(Self.detailExtractJS)
            let isBlocked = (state?["blocked"] as? Bool) ?? false
            if isBlocked {
                if !needsUserVerification && !userClosedVerification {
                    openVerificationSheet(reason: "下载前需要安全验证，完成后请等待或重试")
                }
                continue
            }
            if let limitMsg = state?["limitMessage"] as? String, !limitMsg.isEmpty {
                cleanupActiveDownload(errorMessage: limitMsg)
                return
            }
            waitTicks += 1
            if waitTicks >= 25 {
                cleanupActiveDownload(errorMessage: "下载响应超时，请稍后重试")
                return
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let http = navigationResponse.response as? HTTPURLResponse {
            let disp = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            let mime = (http.mimeType ?? "").lowercased()
            let isEbookMime = mime.contains("epub")
                || mime == "application/octet-stream"
                || mime == "application/zip"
                || (activeDownloadContext != nil && mime == "text/plain")
            if !navigationResponse.canShowMIMEType || disp.contains("attachment") || isEbookMime {
                decisionHandler(.download)
                return
            }
        } else if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        attachDownload(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        attachDownload(download)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    private func handleNavigationFailure(_ error: Error) {
        let nsErr = error as NSError
        // WebKit frame load interrupted by policy change (.download) 时会报 WebKitErrorDomain 102，属于正常交接
        if nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102 {
            return
        }
        if nsErr.code == NSURLErrorCancelled {
            return
        }
        if isSearching {
            searchTask?.cancel()
            isSearching = false
            searchError = "访问 Z-Library 失败：\(error.localizedDescription)"
        }
        if activeDownloadContext != nil && !(activeDownloadContext?.didStartDownload ?? false) {
            cleanupActiveDownload(errorMessage: "下载请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: - WKDownloadDelegate

    private func attachDownload(_ download: WKDownload) {
        download.delegate = self
        activeDownload = download
        activeDownloadContext?.didStartDownload = true
        needsUserVerification = false
        progressObservation?.invalidate()
        progressObservation = download.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] prog, _ in
            Task { @MainActor [weak self] in
                guard let self, let ctx = self.activeDownloadContext else { return }
                let clamped = min(max(prog.fractionCompleted, 0), 1)
                self.downloadPhaseByBookId[ctx.item.id] = .downloading(progress: clamped)
            }
        }
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let fallbackExt = activeDownloadContext?.targetExtension ?? "epub"
        let trimmedName = suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmedName.isEmpty ? "book.\(fallbackExt)" : trimmedName
        let safeName = baseName.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("zlib_\(UUID().uuidString)_\(safeName)")
        try? FileManager.default.removeItem(at: destURL)
        activeDownloadContext?.tempFileURL = destURL
        activeDownloadContext?.suggestedFilename = safeName
        completionHandler(destURL)
    }

    func downloadDidFinish(_ download: WKDownload) {
        progressObservation?.invalidate()
        progressObservation = nil
        activeDownload = nil

        guard let ctx = activeDownloadContext, let tempURL = ctx.tempFileURL else {
            cleanupActiveDownload(errorMessage: "下载文件丢失")
            return
        }
        activeDownloadContext = nil
        downloadPhaseByBookId[ctx.item.id] = .uploading

        Task { @MainActor in
            defer {
                try? FileManager.default.removeItem(at: tempURL)
            }
            do {
                let res = try await APIClient.shared.uploadEbook(
                    baseURL: ctx.serverBaseURL,
                    fileURL: tempURL,
                    filename: ctx.suggestedFilename.isEmpty ? "\(ctx.item.title).\(ctx.targetExtension)" : ctx.suggestedFilename,
                    bookTitle: ctx.item.title,
                    bookId: ctx.item.bookId,
                    author: ctx.item.author,
                    siteName: "Z-Library",
                    catalogURL: ctx.item.detailURL
                )
                downloadPhaseByBookId[ctx.item.id] = .done
                await ctx.onImported(res)
            } catch {
                downloadPhaseByBookId[ctx.item.id] = .failed("上传入库失败：\(error.localizedDescription)")
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        cleanupActiveDownload(errorMessage: "下载失败：\(error.localizedDescription)")
    }

    private func cleanupActiveDownload(errorMessage: String) {
        progressObservation?.invalidate()
        progressObservation = nil
        activeDownload = nil
        if let ctx = activeDownloadContext {
            if let tempURL = ctx.tempFileURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            downloadPhaseByBookId[ctx.item.id] = .failed(errorMessage)
            activeDownloadContext = nil
        }
    }

    // MARK: - Helpers & JS Extractors

    private func evalJSON(_ script: String) async -> [String: Any]? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { value, _ in
                guard let str = value as? String,
                      let data = str.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: obj)
            }
        }
    }

    private func buildSearchURL(baseURL: String, query: String) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "\(baseURL)/s/\(encoded)")
    }

    private func resolveURL(_ raw: String, baseURL: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed), direct.scheme != nil {
            return direct
        }
        guard let base = URL(string: baseURL) else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    private func parseSearchItems(from state: [String: Any]?, fallbackBase: URL) -> [ZLibraryBookItem]? {
        guard let rawItems = state?["items"] as? [[String: Any]] else { return nil }
        var out: [ZLibraryBookItem] = []
        var seen: Set<String> = []
        for entry in rawItems {
            let detail = (entry["detailURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = resolveURL(detail, baseURL: fallbackBase.absoluteString)?.absoluteString ?? detail
            let bookId = (entry["bookId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (entry["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolved.isEmpty, !title.isEmpty else { continue }
            let dedupeKey = bookId.isEmpty ? resolved : bookId
            if seen.contains(dedupeKey) { continue }
            seen.insert(dedupeKey)
            out.append(
                ZLibraryBookItem(
                    bookId: bookId,
                    title: title,
                    author: (entry["author"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    publisher: (entry["publisher"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    year: (entry["year"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    language: (entry["language"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    fileExtension: (entry["fileExtension"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    fileSize: (entry["fileSize"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    detailURL: resolved
                )
            )
        }
        return out.enumerated()
            .sorted { a, b in
                if a.element.importPriority != b.element.importPriority {
                    return a.element.importPriority < b.element.importPriority
                }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    private func pickPreferredDownloadLink(from state: [String: Any]?, baseURL: URL) -> (url: URL, ext: String)? {
        guard let links = state?["links"] as? [[String: Any]] else { return nil }
        var txtCandidate: URL?
        var unknownCandidate: URL?

        for entry in links {
            let href = (entry["href"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ext = (entry["ext"] as? String ?? "").uppercased()
            guard !href.isEmpty, let url = resolveURL(href, baseURL: baseURL.absoluteString) else { continue }
            if ext == "EPUB" {
                return (url, "epub")
            }
            if ext == "TXT" && txtCandidate == nil {
                txtCandidate = url
            } else if ext.isEmpty && unknownCandidate == nil {
                unknownCandidate = url
            }
        }
        if let txtCandidate { return (txtCandidate, "txt") }
        if let unknownCandidate { return (unknownCandidate, "epub") }
        return nil
    }

    private static let searchExtractJS: String = #"""
    (() => {
      const title = document.title || '';
      const bodyText = (document.body && document.body.innerText) || '';
      const blocked = /diamwall|access denied|just a moment|attention required|verify/i.test(title)
        || !!document.querySelector('#verification, iframe[src*="diamwall"], iframe[src*="turnstile"], #cf-challenge-running');
      const noResults = /没有找到|未找到|nothing found|no books found|0 results/i.test(bodyText)
        && document.querySelectorAll('a[href*="/book/"]').length === 0;

      const items = [];
      const seen = new Set();
      const addItem = (obj) => {
        if (!obj || !obj.detailURL || !obj.title) return;
        const k = obj.bookId || obj.detailURL;
        if (seen.has(k)) return;
        seen.add(k);
        items.push(obj);
      };

      for (const card of document.querySelectorAll('z-bookcard')) {
        const href = card.getAttribute('href') || (card.querySelector('a[href*="/book/"]') || {}).getAttribute?.('href') || '';
        const mId = href.match(/\/book\/([^\/?#]+)/);
        const bookId = card.getAttribute('id') || (mId ? mId[1] : '');
        const bookTitle = (card.querySelector('[slot="title"]')?.textContent || card.querySelector('h3, a[href*="/book/"]')?.textContent || '').trim();
        const author = (card.querySelector('[slot="author"]')?.textContent || '').trim();
        const ext = (card.getAttribute('extension') || '').trim();
        const size = (card.getAttribute('filesize') || '').trim();
        const lang = (card.getAttribute('language') || '').trim();
        const year = (card.getAttribute('year') || '').trim();
        const pub = (card.getAttribute('publisher') || '').trim();
        addItem({ bookId, title: bookTitle, author, publisher: pub, year, language: lang, fileExtension: ext, fileSize: size, detailURL: href });
      }

      for (const a of document.querySelectorAll('a[href*="/book/"]')) {
        const href = a.getAttribute('href') || '';
        if (!href || href.includes('dsource=recommend') || href.includes('dsource=mostpopular')) continue;
        const mId = href.match(/\/book\/([^\/?#]+)/);
        const bookId = mId ? mId[1] : '';
        if (seen.has(bookId || href)) continue;
        const card = a.closest('.book-item, .resItemBox, .bookRow, tr, li') || a.parentElement?.parentElement || a.parentElement;
        const text = (card ? card.innerText : a.innerText) || '';
        const lines = text.split('\n').map(s => s.trim()).filter(Boolean);
        const rawTitle = (a.textContent || '').trim() || (lines[0] || '');
        if (!rawTitle || /已下载|downloaded|mark as/i.test(rawTitle) && lines.length <= 1) continue;
        const mFile = text.match(/\b(EPUB|PDF|TXT|MOBI|AZW3|FB2|DJVU|RTF)\b(?:\s*[,，]\s*([\d.]+\s*(?:KB|MB|GB|B)))?/i);
        const mYear = text.match(/(?:年[:：]\s*|,\s*)((?:19|20)\d{2})\b/);
        const authorLink = card ? card.querySelector('a[href*="/author/"]') : null;
        const pubLink = card ? card.querySelector('a[href*="/publisher/"]') : null;
        addItem({
          bookId,
          title: rawTitle,
          author: authorLink ? authorLink.textContent.trim() : '',
          publisher: pubLink ? pubLink.textContent.trim() : '',
          year: mYear ? mYear[1] : '',
          language: '',
          fileExtension: mFile ? mFile[1].toUpperCase() : '',
          fileSize: (mFile && mFile[2]) ? mFile[2] : '',
          detailURL: href
        });
        if (items.length >= 25) break;
      }

      return JSON.stringify({
        readyState: document.readyState,
        blocked,
        noResults,
        items: items.slice(0, 25)
      });
    })()
    """#

    private static let detailExtractJS: String = #"""
    (() => {
      const title = document.title || '';
      const bodyText = (document.body && document.body.innerText) || '';
      const blocked = /diamwall|access denied|just a moment|attention required|verify/i.test(title)
        || !!document.querySelector('#verification, iframe[src*="diamwall"], iframe[src*="turnstile"], #cf-challenge-running');
      let limitMessage = '';
      if (/daily limit|download limit|每日.*限制|下载限制|次数已达上限/i.test(bodyText)) {
        limitMessage = 'Z-Library 提示已达到当前访客每日下载限额';
      } else if (/^https?:\/\/[^\/]+\/login/i.test(location.href)) {
        limitMessage = '该资源页面要求登录 Z-Library 账号后才可下载';
      }

      const links = [];
      const unsupported = new Set();
      for (const a of document.querySelectorAll('a[href*="/dl/"], a.addDownloadedBook, a.dlButton')) {
        const href = (a.getAttribute('href') || '').trim();
        if (!href || href.startsWith('javascript:')) continue;
        if (!href.includes('/dl/')) continue;
        const txt = (a.innerText || a.textContent || '').trim();
        const mExt = txt.match(/\b(EPUB|TXT|PDF|MOBI|AZW3|FB2|DJVU|RTF)\b/i);
        const ext = mExt ? mExt[1].toUpperCase() : '';
        if (ext && ext !== 'EPUB' && ext !== 'TXT') {
          unsupported.add(ext);
          continue;
        }
        links.push({ href, text: txt, ext });
      }
      return JSON.stringify({
        readyState: document.readyState,
        blocked,
        limitMessage,
        links,
        unsupportedFormats: Array.from(unsupported)
      });
    })()
    """#
}

struct ZLibraryWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        attach(webView, to: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if webView.superview !== uiView {
            attach(webView, to: uiView)
        }
    }

    private func attach(_ child: WKWebView, to parent: UIView) {
        child.removeFromSuperview()
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }
}
