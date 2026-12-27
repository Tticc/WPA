import Foundation
import WebKit

struct EpubStyleConfig: Equatable {
    let backgroundHex: String
    let textHex: String
    let secondaryHex: String
    let accentHex: String
    let cardHex: String
    let fontSize: Double
    let lineSpacing: Double
    let horizontalPadding: Double

    static func make(theme: ReaderTheme, fontSize: Double, lineSpacing: Double, horizontalPadding: Double) -> EpubStyleConfig {
        let bg: String
        let text: String
        let sec: String
        let accent: String
        let card: String
        switch theme {
        case .parchment:
            bg = "#F6F1E7"; text = "#2B241D"; sec = "#7C6F5E"; accent = "#9A5B13"; card = "#EFE7D8"
        case .green:
            bg = "#CCE8CF"; text = "#1E3322"; sec = "#4D6B53"; accent = "#1B6B3A"; card = "#BFE0C3"
        case .white:
            bg = "#FFFFFF"; text = "#1C1C1E"; sec = "#6E6E73"; accent = "#0066CC"; card = "#F2F2F7"
        case .oledBlack:
            bg = "#000000"; text = "#B8B8BE"; sec = "#73737A"; accent = "#5EA1FF"; card = "#161618"
        }
        return EpubStyleConfig(
            backgroundHex: bg,
            textHex: text,
            secondaryHex: sec,
            accentHex: accent,
            cardHex: card,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            horizontalPadding: horizontalPadding
        )
    }

    var cssVariablesJSArgument: String {
        let obj: [String: Any] = [
            "bg": backgroundHex,
            "text": textHex,
            "sec": secondaryHex,
            "accent": accentHex,
            "card": cardHex,
            "fs": fontSize,
            "lh": max(1.3, min(2.4, lineSpacing)),
            "px": max(12, min(40, horizontalPadding))
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

final class EpubSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "wpa-epub"

    private let unpackedRoot: URL
    private let bookHash: String
    private let styleProvider: () -> EpubStyleConfig
    private let initialScrollProvider: () -> (ratio: Double, fragment: String)
    private let navStateProvider: () -> (hasPrev: Bool, hasNext: Bool)
    private let convertProvider: () -> Bool

    init(
        unpackedRoot: URL,
        bookHash: String,
        styleProvider: @escaping () -> EpubStyleConfig,
        initialScrollProvider: @escaping () -> (ratio: Double, fragment: String),
        navStateProvider: @escaping () -> (hasPrev: Bool, hasNext: Bool),
        convertProvider: @escaping () -> Bool = { false }
    ) {
        self.unpackedRoot = unpackedRoot.standardizedFileURL
        self.bookHash = bookHash
        self.styleProvider = styleProvider
        self.initialScrollProvider = initialScrollProvider
        self.navStateProvider = navStateProvider
        self.convertProvider = convertProvider
        super.init()
    }

    static func chapterURL(bookHash: String, href: String) -> URL? {
        let clean = href.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encoded = clean.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "\(scheme)://local/\(bookHash)/\(encoded)")
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == "local" else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }

        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = bookHash + "/"
        let relPath: String
        if rawPath.hasPrefix(prefix) {
            relPath = String(rawPath.dropFirst(prefix.count))
        } else {
            fail(task: urlSchemeTask, status: 403, url: url)
            return
        }

        guard let safeRel = try? EpubZipExtractor.sanitizeRelativePath(relPath) else {
            fail(task: urlSchemeTask, status: 403, url: url)
            return
        }

        let rootPath = unpackedRoot.path.hasSuffix("/") ? unpackedRoot.path : unpackedRoot.path + "/"
        let fileURL = unpackedRoot.appendingPathComponent(safeRel).standardizedFileURL
        guard fileURL.path.hasPrefix(rootPath),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            fail(task: urlSchemeTask, status: 404, url: url)
            return
        }

        let ext = fileURL.pathExtension.lowercased()
        // 禁止执行原书自带脚本
        if ext == "js" || ext == "mjs" {
            fail(task: urlSchemeTask, status: 403, url: url)
            return
        }

        guard let rawData = try? Data(contentsOf: fileURL) else {
            fail(task: urlSchemeTask, status: 404, url: url)
            return
        }

        let mime = Self.mimeType(for: ext)
        let responseData: Data
        let finalMime: String
        if ext == "xhtml" || ext == "html" || ext == "htm" {
            let html = EpubHTMLDecoder.decode(rawData)
            let injected = Self.injectReaderAssets(
                into: html,
                style: styleProvider(),
                initial: initialScrollProvider(),
                navState: navStateProvider(),
                convertToSimplified: convertProvider()
            )
            responseData = Data(injected.utf8)
            // 使用 text/html 避免严格 XML 模式下内联桥接 JS 触发解析错误
            finalMime = "text/html"
        } else {
            responseData = rawData
            finalMime = mime
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": finalMime.hasPrefix("text/") || finalMime == "application/xhtml+xml"
                    ? "\(finalMime); charset=utf-8"
                    : finalMime,
                "Content-Length": "\(responseData.count)",
                "Cache-Control": "no-cache"
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(responseData)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // 同步读取本地小文件，无需异步取消
    }

    private func fail(task: WKURLSchemeTask, status: Int, url: URL) {
        let resp = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "0"]
        )!
        task.didReceive(resp)
        task.didFinish()
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "xhtml", "html", "htm": return "text/html"
        case "css": return "text/css"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "xml", "opf", "ncx": return "application/xml"
        default: return "application/octet-stream"
        }
    }

    private static func sanitizeSourceHTML(_ html: String) -> String {
        var out = html
        // 移除原书 <script>...</script> 块，防止不可信 JS 执行
        if let scriptRegex = try? NSRegularExpression(
            pattern: "<script\\b[^>]*>[\\s\\S]*?</script>",
            options: [.caseInsensitive]
        ) {
            out = scriptRegex.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: ""
            )
        }
        // 移除单标签 <script .../>
        if let selfClose = try? NSRegularExpression(
            pattern: "<script\\b[^>]*/?>",
            options: [.caseInsensitive]
        ) {
            out = selfClose.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: ""
            )
        }
        // 移除内联 on* 事件属性
        if let inlineHandler = try? NSRegularExpression(
            pattern: "\\s+on[a-z]+\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            options: [.caseInsensitive]
        ) {
            out = inlineHandler.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: ""
            )
        }
        return out
    }

    private static func injectReaderAssets(
        into rawHTML: String,
        style: EpubStyleConfig,
        initial: (ratio: Double, fragment: String),
        navState: (hasPrev: Bool, hasNext: Bool),
        convertToSimplified: Bool
    ) -> String {
        let sanitized = sanitizeSourceHTML(rawHTML)
        let cleaned = convertToSimplified
            ? ChineseScriptConverter.shared.convertHTML(sanitized)
            : sanitized
        let fontFallbackCSS = convertToSimplified
            ? """
            body, p, li, dd, dt, blockquote, figcaption, span, div, h1, h2, h3, h4, h5, h6 {
              font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Songti SC", sans-serif !important;
            }
            """
            : ""
        let csp = """
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0, user-scalable=yes">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src wpa-epub: data:; style-src wpa-epub: 'unsafe-inline'; font-src wpa-epub: data:; script-src 'unsafe-inline'; media-src wpa-epub:; base-uri 'none';">
        """
        let styleBlock = """
        <style id="wpa-epub-style">
        :root {
          --wpa-bg: \(style.backgroundHex);
          --wpa-text: \(style.textHex);
          --wpa-sec: \(style.secondaryHex);
          --wpa-accent: \(style.accentHex);
          --wpa-card: \(style.cardHex);
          --wpa-fs: \(style.fontSize)px;
          --wpa-lh: \(max(1.3, min(2.4, style.lineSpacing)));
          --wpa-px: \(max(12, min(40, style.horizontalPadding)))px;
        }
        html {
          background: var(--wpa-bg) !important;
          margin: 0 !important;
          padding: 0 !important;
          overflow-x: hidden !important;
          -webkit-text-size-adjust: 100% !important;
        }
        body {
          background: var(--wpa-bg) !important;
          color: var(--wpa-text) !important;
          font-size: var(--wpa-fs) !important;
          line-height: var(--wpa-lh) !important;
          margin: 0 !important;
          padding: 20px var(--wpa-px) 96px var(--wpa-px) !important;
          box-sizing: border-box !important;
          overflow-x: hidden !important;
          word-wrap: break-word !important;
        }
        p, li, dd, dt, blockquote, figcaption, span, div {
          color: inherit !important;
        }
        p, li, dd, dt {
          font-size: inherit !important;
          line-height: inherit !important;
          background-color: transparent !important;
        }
        h1, h2, h3, h4, h5, h6 {
          color: var(--wpa-text) !important;
          line-height: 1.35 !important;
        }
        a { color: var(--wpa-accent) !important; }
        img, svg, video {
          max-width: 100% !important;
          height: auto !important;
        }
        table {
          display: block !important;
          max-width: 100% !important;
          overflow-x: auto !important;
          border-collapse: collapse !important;
        }
        pre, code {
          background: var(--wpa-card) !important;
          color: var(--wpa-text) !important;
        }
        pre {
          overflow-x: auto !important;
          padding: 10px 12px !important;
          border-radius: 8px !important;
          max-width: 100% !important;
        }
        blockquote {
          border-left: 3px solid var(--wpa-accent) !important;
          padding-left: 12px !important;
          color: var(--wpa-sec) !important;
        }
        #wpa-epub-footer {
          margin-top: 32px !important;
          padding-top: 16px !important;
          border-top: 1px solid rgba(128, 128, 128, 0.22) !important;
          display: flex !important;
          gap: 10px !important;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif !important;
        }
        #wpa-epub-footer button {
          flex: 1 1 0 !important;
          min-width: 0 !important;
          height: 44px !important;
          border: none !important;
          border-radius: 12px !important;
          font-size: 15px !important;
          font-weight: 500 !important;
          background: var(--wpa-card) !important;
          color: var(--wpa-text) !important;
          padding: 0 8px !important;
          margin: 0 !important;
          -webkit-appearance: none !important;
          white-space: nowrap !important;
        }
        #wpa-epub-footer button.wpa-primary {
          background: #B27E4C !important;
          color: #FFFFFF !important;
          font-weight: 600 !important;
        }
        #wpa-epub-footer button:disabled {
          background: var(--wpa-card) !important;
          color: var(--wpa-sec) !important;
          opacity: 0.65 !important;
        }
        \(fontFallbackCSS)
        </style>
        """
        let nextLabel = navState.hasNext ? "下一章" : "已到末章"
        let nextDisabledAttr = navState.hasNext ? "" : " disabled"
        let prevDisabledAttr = navState.hasPrev ? "" : " disabled"
        let footerHTML = """
        <footer id="wpa-epub-footer">
          <button type="button" class="wpa-primary" data-wpa-nav="next"\(nextDisabledAttr)>\(nextLabel)</button>
          <button type="button" data-wpa-nav="toc">目录</button>
          <button type="button" data-wpa-nav="prev"\(prevDisabledAttr)>上一章</button>
        </footer>
        """
        let safeFrag = (try? String(data: JSONSerialization.data(withJSONObject: [initial.fragment]), encoding: .utf8)) ?? "[\"\"]"
        let clampedRatio = min(max(initial.ratio, 0), 1)
        let bridgeScript = """
        <script id="wpa-epub-bridge">
        (function() {
          var timer = null;
          function post(msg) {
            try { window.webkit.messageHandlers.wpaEpub.postMessage(msg); } catch (e) {}
          }
          function reportProgress() {
            var maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
            var ratio = maxScroll > 0 ? Math.min(1, Math.max(0, window.scrollY / maxScroll)) : 0;
            post({ type: 'progress', ratio: ratio });
          }
          window.__wpaApplyStyle = function(cfg) {
            var r = document.documentElement.style;
            if (cfg.bg) r.setProperty('--wpa-bg', cfg.bg);
            if (cfg.text) r.setProperty('--wpa-text', cfg.text);
            if (cfg.sec) r.setProperty('--wpa-sec', cfg.sec);
            if (cfg.accent) r.setProperty('--wpa-accent', cfg.accent);
            if (cfg.card) r.setProperty('--wpa-card', cfg.card);
            if (cfg.fs) r.setProperty('--wpa-fs', cfg.fs + 'px');
            if (cfg.lh) r.setProperty('--wpa-lh', String(cfg.lh));
            if (cfg.px) r.setProperty('--wpa-px', cfg.px + 'px');
          };
          window.__wpaScrollPageForward = function() {
            var maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
            if (window.scrollY >= maxScroll - 8) return false;
            var step = Math.round(window.innerHeight * 0.86);
            var target = Math.min(maxScroll, window.scrollY + step);
            window.scrollTo({ top: target, behavior: 'smooth' });
            return true;
          };
          window.addEventListener('scroll', function() {
            clearTimeout(timer);
            timer = setTimeout(reportProgress, 240);
          }, { passive: true });
          document.addEventListener('click', function(ev) {
            var target = ev.target;
            if (!target) return;
            var navBtn = target.closest ? target.closest('#wpa-epub-footer button[data-wpa-nav]') : null;
            if (navBtn) {
              ev.preventDefault();
              ev.stopPropagation();
              if (!navBtn.disabled) {
                post({ type: 'nav', action: navBtn.getAttribute('data-wpa-nav') });
              }
              return;
            }
            if (target.closest && target.closest('#wpa-epub-footer')) return;
            var img = target.closest ? target.closest('img') : null;
            if (img && img.src) {
              ev.preventDefault();
              post({ type: 'image', src: img.src });
              return;
            }
            var link = target.closest ? target.closest('a[href]') : null;
            if (link) {
              var href = link.getAttribute('href') || '';
              if (href.startsWith('#')) {
                ev.preventDefault();
                var id = decodeURIComponent(href.slice(1));
                var dest = document.getElementById(id) || document.getElementsByName(id)[0];
                if (dest) dest.scrollIntoView({ behavior: 'smooth' });
                return;
              }
              ev.preventDefault();
              post({ type: 'link', href: link.href || href });
              return;
            }
            var sel = window.getSelection ? String(window.getSelection()) : '';
            if (sel && sel.trim().length > 0) return;
            var ratioY = ev.clientY / Math.max(1, window.innerHeight);
            post({ type: 'tap', ratioY: ratioY });
          });
          function restorePosition() {
            var frag = \(safeFrag)[0] || '';
            if (frag) {
              var el = document.getElementById(frag) || document.getElementsByName(frag)[0];
              if (el) { el.scrollIntoView(); return; }
            }
            var ratio = \(clampedRatio);
            if (ratio > 0.005) {
              var maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
              window.scrollTo(0, maxScroll * ratio);
            }
          }
          window.addEventListener('load', function() {
            setTimeout(restorePosition, 60);
          });
          document.addEventListener('DOMContentLoaded', function() {
            setTimeout(restorePosition, 80);
          });
        })();
        </script>
        """

        let headPayload = csp + "\n" + styleBlock
        var result = cleaned
        if let headRange = result.range(of: "</head>", options: [.caseInsensitive]) {
            result.insert(contentsOf: headPayload, at: headRange.lowerBound)
        } else if let bodyStart = result.range(of: "<body", options: [.caseInsensitive]) {
            result.insert(contentsOf: "<head>\(headPayload)</head>", at: bodyStart.lowerBound)
        } else {
            result = "<!DOCTYPE html><html><head>\(headPayload)</head><body>\(result)</body></html>"
        }

        if let bodyEnd = result.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            result.insert(contentsOf: footerHTML + "\n" + bridgeScript, at: bodyEnd.lowerBound)
        } else {
            result += footerHTML + "\n" + bridgeScript
        }
        return result
    }
}
