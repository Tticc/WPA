import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Pure-Swift OpenCC `t2s` (Traditional -> Simplified) converter backed by
/// official OpenCC Apache-2.0 dictionaries (`TSCharacters.txt`, `TSPhrases.txt`).
/// Keeps original punctuation (e.g. `「」`, `『』`) and regional vocabulary unchanged.
final class ChineseScriptConverter: @unchecked Sendable {
    static let shared = ChineseScriptConverter.loadFromMainBundle()

    private struct PhraseEntry {
        let scalars: [Unicode.Scalar]
        let replacement: String
    }

    private let charMap: [Unicode.Scalar: String]
    private let phraseBuckets: [Unicode.Scalar: [PhraseEntry]]

    var isLoaded: Bool {
        !charMap.isEmpty || !phraseBuckets.isEmpty
    }

    init(charactersText: String, phrasesText: String) {
        var chars: [Unicode.Scalar: String] = [:]
        for rawLine in charactersText.split(whereSeparator: \.isNewline) {
            guard let (key, value) = Self.parseDictionaryLine(rawLine) else { continue }
            let keyScalars = Array(key.unicodeScalars)
            guard keyScalars.count == 1 else { continue }
            chars[keyScalars[0]] = value
        }

        var buckets: [Unicode.Scalar: [PhraseEntry]] = [:]
        for rawLine in phrasesText.split(whereSeparator: \.isNewline) {
            guard let (key, value) = Self.parseDictionaryLine(rawLine) else { continue }
            let keyScalars = Array(key.unicodeScalars)
            guard let first = keyScalars.first, keyScalars.count >= 2 else { continue }
            buckets[first, default: []].append(PhraseEntry(scalars: keyScalars, replacement: value))
        }
        // Longest match first per leading scalar (OpenCC mmseg semantics).
        for (lead, entries) in buckets {
            buckets[lead] = entries.sorted { $0.scalars.count > $1.scalars.count }
        }

        self.charMap = chars
        self.phraseBuckets = buckets
    }

    static func loadFromMainBundle() -> ChineseScriptConverter {
        let charsURL = Bundle.main.url(forResource: "opencc_ts_characters", withExtension: "txt")
        let phrasesURL = Bundle.main.url(forResource: "opencc_ts_phrases", withExtension: "txt")
        let charsText = charsURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let phrasesText = phrasesURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return ChineseScriptConverter(charactersText: charsText, phrasesText: phrasesText)
    }

    private static func parseDictionaryLine(_ rawLine: Substring) -> (String, String)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") {
            return nil
        }
        guard let tabIndex = trimmed.firstIndex(of: "\t") else {
            return nil
        }
        let key = String(trimmed[..<tabIndex])
        let rest = trimmed[trimmed.index(after: tabIndex)...]
        guard !key.isEmpty, !rest.isEmpty else {
            return nil
        }
        let firstCandidate: String
        if let spaceIdx = rest.firstIndex(of: " ") {
            firstCandidate = String(rest[..<spaceIdx])
        } else {
            firstCandidate = String(rest)
        }
        guard !firstCandidate.isEmpty else {
            return nil
        }
        return (key, firstCandidate)
    }

    /// Converts Traditional Chinese plain text to Simplified Chinese using
    /// phrase-first longest matching (`TSPhrases` then `TSCharacters`).
    func convert(_ text: String) -> String {
        guard isLoaded, !text.isEmpty else { return text }
        var hasCandidate = false
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x2000 {
                hasCandidate = true
                break
            }
        }
        guard hasCandidate else { return text }

        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var output = String()
        output.reserveCapacity(text.utf8.count)
        var i = 0
        var changed = false

        while i < count {
            let lead = scalars[i]
            if lead.value < 0x2000 {
                output.unicodeScalars.append(lead)
                i += 1
                continue
            }

            if let candidates = phraseBuckets[lead] {
                var matched = false
                for entry in candidates {
                    let len = entry.scalars.count
                    if i + len <= count && matches(scalars, at: i, pattern: entry.scalars) {
                        output.append(entry.replacement)
                        i += len
                        matched = true
                        changed = true
                        break
                    }
                }
                if matched { continue }
            }

            if let mapped = charMap[lead] {
                output.append(mapped)
                if mapped != String(lead) {
                    changed = true
                }
            } else {
                output.unicodeScalars.append(lead)
            }
            i += 1
        }
        return changed ? output : text
    }

    private func matches(_ text: [Unicode.Scalar], at offset: Int, pattern: [Unicode.Scalar]) -> Bool {
        for j in 1..<pattern.count {
            if text[offset + j] != pattern[j] {
                return false
            }
        }
        return true
    }

    /// Converts only visible HTML/XHTML text nodes while preserving tags, attributes,
    /// comments, CDATA, processing instructions, `<script>`/`<style>` raw bodies,
    /// and named/ASCII entities verbatim.
    func convertHTML(_ html: String) -> String {
        guard isLoaded, !html.isEmpty else { return html }
        var output = String()
        output.reserveCapacity(html.utf8.count)
        var index = html.startIndex
        let end = html.endIndex

        while index < end {
            guard let lt = html[index...].firstIndex(of: "<") else {
                output.append(convertTextChunk(html[index..<end]))
                break
            }
            if lt > index {
                output.append(convertTextChunk(html[index..<lt]))
            }

            // HTML comment: <!-- ... -->
            if html[lt...].hasPrefix("<!--") {
                let afterOpen = html.index(lt, offsetBy: 4)
                if let closeRange = html.range(of: "-->", range: afterOpen..<end) {
                    output.append(contentsOf: html[lt..<closeRange.upperBound])
                    index = closeRange.upperBound
                } else {
                    output.append(contentsOf: html[lt..<end])
                    break
                }
                continue
            }

            // CDATA: <![CDATA[ ... ]]>
            if html[lt...].hasPrefix("<![CDATA[") {
                let afterOpen = html.index(lt, offsetBy: 9)
                if let closeRange = html.range(of: "]]>", range: afterOpen..<end) {
                    output.append(contentsOf: html[lt..<closeRange.upperBound])
                    index = closeRange.upperBound
                } else {
                    output.append(contentsOf: html[lt..<end])
                    break
                }
                continue
            }

            // Processing instruction: <? ... ?>
            if html[lt...].hasPrefix("<?") {
                let afterOpen = html.index(lt, offsetBy: 2)
                if let closeRange = html.range(of: "?>", range: afterOpen..<end) {
                    output.append(contentsOf: html[lt..<closeRange.upperBound])
                    index = closeRange.upperBound
                } else {
                    output.append(contentsOf: html[lt..<end])
                    break
                }
                continue
            }

            // Regular tag or declaration: scan to matching `>` respecting attribute quotes.
            guard let tagClose = findTagEnd(in: html, from: lt) else {
                output.append(contentsOf: html[lt..<end])
                break
            }
            let tagSlice = html[lt...tagClose]
            output.append(contentsOf: tagSlice)
            index = html.index(after: tagClose)

            // Skip raw-text element bodies for <script> and <style>.
            if let rawTag = openingRawTextTagName(tagSlice) {
                if let closeStart = findClosingRawTagStart(in: html, from: index, tagName: rawTag) {
                    output.append(contentsOf: html[index..<closeStart])
                    index = closeStart
                } else {
                    output.append(contentsOf: html[index..<end])
                    break
                }
            }
        }
        return output
    }

    private func convertTextChunk(_ chunk: Substring) -> String {
        guard !chunk.isEmpty else { return "" }
        let raw = String(chunk)
        guard raw.contains("&#") else {
            return convert(raw)
        }
        let decoded = decodeHighNumericEntities(raw)
        return convert(decoded)
    }

    /// Decodes numeric character references (`&#...;` / `&#x...;`) only when
    /// codepoint >= 0x2000 so XML-significant ASCII entities (`&lt;`, `&gt;`,
    /// `&amp;`, `&quot;`, `&apos;`, `&nbsp;`) remain untouched.
    private func decodeHighNumericEntities(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count)
        var i = text.startIndex
        let end = text.endIndex

        while i < end {
            guard let amp = text[i...].firstIndex(of: "&") else {
                out.append(contentsOf: text[i..<end])
                break
            }
            out.append(contentsOf: text[i..<amp])

            let afterAmp = text.index(after: amp)
            if afterAmp < end && text[afterAmp] == "#",
               let semi = text[afterAmp...].firstIndex(of: ";"),
               text.distance(from: afterAmp, to: semi) <= 10 {
                let bodyStart = text.index(after: afterAmp)
                let body = text[bodyStart..<semi]
                let parsed: UInt32?
                if body.hasPrefix("x") || body.hasPrefix("X") {
                    parsed = UInt32(body.dropFirst(), radix: 16)
                } else {
                    parsed = UInt32(body, radix: 10)
                }
                if let code = parsed, code >= 0x2000, let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                    i = text.index(after: semi)
                    continue
                }
            }

            out.append("&")
            i = afterAmp
        }
        return out
    }

    private func findTagEnd(in html: String, from lt: String.Index) -> String.Index? {
        var i = html.index(after: lt)
        let end = html.endIndex
        var quote: Character?
        while i < end {
            let ch = html[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                return i
            }
            i = html.index(after: i)
        }
        return nil
    }

    private func openingRawTextTagName(_ tag: Substring) -> String? {
        guard tag.count >= 4, tag.first == "<", tag.last == ">" else { return nil }
        let inner = tag.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty, !inner.hasPrefix("/"), !inner.hasPrefix("!"), !inner.hasSuffix("/") else {
            return nil
        }
        let lowerName = inner.prefix { ch in
            (ch >= "A" && ch <= "Z") || (ch >= "a" && ch <= "z")
        }.lowercased()
        if lowerName == "script" || lowerName == "style" {
            return lowerName
        }
        return nil
    }

    private func findClosingRawTagStart(in html: String, from start: String.Index, tagName: String) -> String.Index? {
        let needle = "</" + tagName
        var searchStart = start
        let end = html.endIndex
        while searchStart < end,
              let range = html.range(of: needle, options: [.caseInsensitive], range: searchStart..<end) {
            let after = range.upperBound
            if after < end {
                let nextChar = html[after]
                if nextChar == ">" || nextChar.isWhitespace || nextChar == "/" {
                    return range.lowerBound
                }
            }
            searchStart = after
        }
        return nil
    }
}

enum EpubHTMLDecoder {
    /// Decodes raw EPUB XHTML/HTML bytes with UTF-8, UTF-16 BOM, declared charset,
    /// Big5/Big5-HKSCS, and GB18030 fallbacks to prevent mojibake on older Traditional EPUBs.
    static func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        // 1. UTF-16 BOM check (must run before loose fallbacks)
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                if let s = String(data: data, encoding: .utf16) { return s }
            }
        }

        // 2. Strict UTF-8 (handles UTF-8 with or without BOM)
        if let s = String(data: data, encoding: .utf8) {
            return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
        }

        // 3. Sniff ASCII-safe charset declaration in the first 1024 bytes.
        let headBytes = data.prefix(1024)
        let asciiHead = String(decoding: headBytes.map { $0 < 128 ? $0 : 0x20 }, as: UTF8.self).lowercased()
        let declaredBig5 = asciiHead.contains("big5") || asciiHead.contains("big-5") || asciiHead.contains("hkscs")
        let declaredGB = asciiHead.contains("gb18030") || asciiHead.contains("gbk") || asciiHead.contains("gb2312")

        let big5Encodings = availableBig5Encodings()
        let gbEncodings = availableGB18030Encodings()

        var candidates: [String.Encoding] = []
        if declaredBig5 {
            candidates.append(contentsOf: big5Encodings)
            candidates.append(contentsOf: gbEncodings)
        } else if declaredGB {
            candidates.append(contentsOf: gbEncodings)
            candidates.append(contentsOf: big5Encodings)
        } else {
            candidates.append(contentsOf: gbEncodings)
            candidates.append(contentsOf: big5Encodings)
        }

        for encoding in candidates {
            if let s = String(data: data, encoding: encoding) {
                return s
            }
        }
        if let s = String(data: data, encoding: .utf16) { return s }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func availableBig5Encodings() -> [String.Encoding] {
        #if canImport(CoreFoundation)
        let hkscs = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
        )
        let big5 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        )
        return [
            String.Encoding(rawValue: hkscs),
            String.Encoding(rawValue: big5)
        ]
        #else
        return []
        #endif
    }

    private static func availableGB18030Encodings() -> [String.Encoding] {
        #if canImport(CoreFoundation)
        let gb = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return [String.Encoding(rawValue: gb)]
        #else
        return []
        #endif
    }
}
