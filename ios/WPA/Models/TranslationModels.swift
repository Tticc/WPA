import Foundation

enum TranslationDirection: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case enToZh = "en_to_zh"
    case zhToEn = "zh_to_en"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动 中↔英"
        case .enToZh: return "英 → 中"
        case .zhToEn: return "中 → 英"
        }
    }
}

enum BilingualDisplayMode: String, Codable, CaseIterable, Identifiable {
    case bilingual = "bilingual"
    case translationOnly = "translation_only"
    case sourceOnly = "source_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilingual: return "双语对照"
        case .translationOnly: return "仅译文"
        case .sourceOnly: return "仅原文"
        }
    }
}

struct TranslatedParagraph: Identifiable, Codable, Hashable {
    let id: Int
    let sourceText: String
    var translatedText: String
    let directionTag: String
    var isFailed: Bool = false
}

struct TranslationRecord: Identifiable, Codable, Hashable {
    let id: String
    var title: String
    var sourceText: String
    var direction: TranslationDirection
    var paragraphs: [TranslatedParagraph]
    var createdAt: TimeInterval
    var updatedAt: TimeInterval

    var translatedCount: Int {
        paragraphs.filter { !$0.isFailed && !$0.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    var sourceCharCount: Int {
        sourceText.count
    }

    var relativeTimeText: String {
        guard updatedAt > 0 else { return "" }
        let diff = max(0, Int(Date().timeIntervalSince1970 - updatedAt))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        if diff < 86400 * 30 { return "\(diff / 86400) 天前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd"
        return df.string(from: Date(timeIntervalSince1970: updatedAt))
    }

    var combinedTranslationText: String {
        paragraphs.map { p in
            let t = p.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? p.sourceText : p.translatedText
        }.joined(separator: "\n\n")
    }

    var combinedBilingualText: String {
        paragraphs.map { p in
            let t = p.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? p.sourceText : "\(p.sourceText)\n\(p.translatedText)"
        }.joined(separator: "\n\n")
    }
}

enum TranslationTextHelper {
    static func extractTitle(from rawText: String) -> String {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.count > 36 {
                    return String(trimmed.prefix(36)) + "…"
                }
                return trimmed
            }
        }
        return "未命名文章"
    }

    static func splitIntoParagraphs(_ rawText: String, maxChunkChars: Int = 900) -> [String] {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var result: [String] = []
        let limit = max(120, maxChunkChars)

        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.count <= limit {
                result.append(trimmed)
            } else {
                result.append(contentsOf: splitLongParagraph(trimmed, maxChunkChars: limit))
            }
        }
        return result
    }

    private static func splitLongParagraph(_ text: String, maxChunkChars: Int) -> [String] {
        let sentenceEnds: Set<Character> = ["。", "！", "？", "；", ".", "!", "?", ";"]
        var chunks: [String] = []
        var current = ""
        var i = text.startIndex

        while i < text.endIndex {
            let ch = text[i]
            current.append(ch)
            let nextIdx = text.index(after: i)
            let atBoundary = sentenceEnds.contains(ch)
            if atBoundary && current.count >= maxChunkChars / 2 {
                // Absorb trailing closing quotes/brackets or spaces after punctuation if needed
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    chunks.append(trimmed)
                }
                current = ""
            } else if current.count >= maxChunkChars {
                if let splitIdx = lastPreferredBreakIndex(in: current) {
                    let head = String(current[..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let tail = String(current[splitIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !head.isEmpty {
                        chunks.append(head)
                    }
                    current = tail
                } else {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        chunks.append(trimmed)
                    }
                    current = ""
                }
            }
            i = nextIdx
        }

        let rem = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty {
            chunks.append(rem)
        }
        return chunks
    }

    private static func lastPreferredBreakIndex(in text: String) -> String.Index? {
        let preferred: Set<Character> = ["。", "！", "？", "；", "，", ".", "!", "?", ";", ",", " "]
        let minOffset = text.count / 3
        var idx = text.endIndex
        var stepsFromEnd = 0
        while idx > text.startIndex {
            idx = text.index(before: idx)
            let pos = text.count - stepsFromEnd - 1
            if pos < minOffset { break }
            if preferred.contains(text[idx]) {
                return text.index(after: idx)
            }
            stepsFromEnd += 1
        }
        return nil
    }

    static func resolvePair(for text: String, mode: TranslationDirection) -> (sourceId: String, targetId: String, tag: String)? {
        var cjkCount = 0
        var latinCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) {
                cjkCount += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                latinCount += 1
            }
        }

        if cjkCount == 0 && latinCount == 0 {
            return nil
        }

        switch mode {
        case .enToZh:
            return ("en", "zh-Hans", "en->zh")
        case .zhToEn:
            return ("zh-Hans", "en", "zh->en")
        case .auto:
            if cjkCount > 0 && cjkCount * 3 >= latinCount {
                return ("zh-Hans", "en", "zh->en")
            } else {
                return ("en", "zh-Hans", "en->zh")
            }
        }
    }
}
