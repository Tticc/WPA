import Foundation
import SwiftUI
import WebKit

enum ZLibrarySearchVerdict: Equatable {
    case results([ZLibraryBookItem])
    case confirmedEmpty
    case waiting
    case blocked
    case httpError
    case unconfirmed
}

extension ZLibraryWebService {
    func buildSearchURL(baseURL: String, query: String) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return resolveURL("\(baseURL)/s/\(encoded)", baseURL: baseURL)
    }

    func resolveURL(_ raw: String, baseURL: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let base = URL(string: baseURL),
              let url = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    func classifySearchState(
        _ state: [String: Any]?,
        expectedURL: URL,
        statusCode: Int?,
        emptyTicks: Int,
        noResultStreak: Int
    ) -> ZLibrarySearchVerdict {
        guard let state else { return .waiting }
        if state["blocked"] as? Bool == true { return .blocked }
        let items = parseSearchItems(from: state, fallbackBase: expectedURL) ?? []
        if !items.isEmpty { return .results(items) }
        guard state["readyState"] as? String == "complete" else { return .waiting }
        if let statusCode, !(200...299).contains(statusCode) {
            return emptyTicks >= 3 ? .httpError : .waiting
        }
        let isSearchPath = (state["isSearchPath"] as? Bool) ?? false
        let hasSearchShell = (state["hasSearchShell"] as? Bool) ?? false
        let hasNoResultContainer = (state["hasNoResultContainer"] as? Bool) ?? false
        let noResults = (state["noResults"] as? Bool) ?? false
        let rawCardCount = (state["rawCardCount"] as? Int) ?? 0
        let rawBookLinkCount = (state["rawBookLinkCount"] as? Int) ?? 0
        let bodyLength = (state["bodyLength"] as? Int) ?? 0
        if isSearchPath,
           (hasSearchShell || hasNoResultContainer),
           noResults,
           rawCardCount == 0,
           rawBookLinkCount == 0,
           bodyLength >= 20,
           noResultStreak >= 2 {
            return .confirmedEmpty
        }
        let maxEmptyTicks = (rawCardCount > 0 || rawBookLinkCount > 0) ? 12 : 10
        return emptyTicks >= maxEmptyTicks ? .unconfirmed : .waiting
    }

    func parseSearchItems(from state: [String: Any]?, fallbackBase: URL) -> [ZLibraryBookItem]? {
        guard let rawItems = state?["items"] as? [[String: Any]] else { return nil }
        var out: [ZLibraryBookItem] = []
        var seen: Set<String> = []
        for entry in rawItems {
            let detail = (entry["detailURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let resolved = resolveURL(detail, baseURL: fallbackBase.absoluteString)?.absoluteString else { continue }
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

    func pickPreferredDownloadLink(
        from state: [String: Any]?, baseURL: URL, requiredFormat: String
    ) -> (url: URL, ext: String)? {
        guard let links = state?["links"] as? [[String: Any]] else { return nil }
        var txtCandidate: URL?
        var unknownCandidate: URL?

        for entry in links {
            let href = (entry["href"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ext = (entry["ext"] as? String ?? "").uppercased()
            guard requiredFormat.isEmpty || ext == requiredFormat,
                  let url = resolveURL(href, baseURL: baseURL.absoluteString) else { continue }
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

    static let searchExtractJS: String = #"""
    (() => {
      const title = document.title || '';
      const bodyText = (document.body && document.body.innerText) || '';
      const pageURL = location.href || '';
      const blocked = /diamwall|access denied|just a moment|attention required|verify you are human|checking your browser|security check|安全验证|请稍候|人机验证/i.test(title)
        || /diamwall|verify you are human|checking your browser|enable javascript and cookies/i.test(bodyText.slice(0, 1200))
        || !!document.querySelector('#verification, iframe[src*="diamwall"], iframe[src*="turnstile"], iframe[src*="hcaptcha"], iframe[src*="recaptcha"], #cf-challenge-running, #challenge-form');

      let isSearchPath = false;
      try {
        const parsed = new URL(pageURL);
        isSearchPath = (parsed.protocol === 'http:' || parsed.protocol === 'https:')
          && /^\/s(?:\/|$)/i.test(parsed.pathname);
      } catch (_) {
        isSearchPath = /^\/s(?:\/|$)/i.test(location.pathname || '');
      }

      const cardNodes = document.querySelectorAll('z-bookcard');
      const allBookLinkNodes = document.querySelectorAll('a[href*="/book/"]');
      const resultBookLinkNodes = Array.from(allBookLinkNodes).filter((a) => {
        const href = a.getAttribute('href') || '';
        return href && !href.includes('dsource=recommend') && !href.includes('dsource=mostpopular');
      });
      const hasSearchShell = !!document.querySelector('form[action*="/s"], input[name="q"], #searchFieldx, .search-form, .searchInput, #searchResultBox, .search-results, .resItemTable');
      const noResultContainer = document.querySelector('.notFound, .not-found, .no-results, #searchResultBox .notFound, .search-empty, .empty-results');
      const hasNoResultContainer = !!noResultContainer;
      const resultRoot = document.querySelector('#searchResultBox, .search-results, .resItemTable, main');
      const resultText = (
        (noResultContainer && noResultContainer.innerText)
        || (resultRoot && resultRoot.innerText)
        || (hasSearchShell ? bodyText : '')
        || ''
      ).trim();
      const strictNoResultsRe = /(?:nothing\s+found|no\s+books?\s+found|no\s+results?\s+(?:found|for)|0\s+results?\b|没有找到相关|未找到相关|没有找到匹配|未找到匹配|暂无相关|没有找到任何|未找到任何|找不到相关|搜不到相关|nothing\s+matched|did\s+not\s+match\s+any)/i;
      const noResults = isSearchPath
        && !blocked
        && cardNodes.length === 0
        && resultBookLinkNodes.length === 0
        && (hasNoResultContainer || strictNoResultsRe.test(resultText.slice(0, 2000)));

      const items = [];
      const seen = new Set();
      const addItem = (obj) => {
        if (!obj || !obj.detailURL || !obj.title) return;
        const k = obj.bookId || obj.detailURL;
        if (seen.has(k)) return;
        seen.add(k);
        items.push(obj);
      };

      for (const card of cardNodes) {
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

      for (const a of resultBookLinkNodes) {
        const href = a.getAttribute('href') || '';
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
        pageURL,
        blocked,
        isSearchPath,
        hasSearchShell,
        hasNoResultContainer,
        noResults,
        rawCardCount: cardNodes.length,
        rawBookLinkCount: resultBookLinkNodes.length,
        bodyLength: bodyText.trim().length,
        items: items.slice(0, 25)
      });
    })()
    """#

    static let detailExtractJS: String = #"""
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
        pageURL: location.href,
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
