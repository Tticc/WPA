import Foundation
import NaturalLanguage

struct LocalDictEntry: Codable, Hashable, Sendable {
    let word: String
    let level: String
    let phonetic: String
    let usphone: String
    let ukphone: String
    let meanings: [VocabMeaning]
    let summary: String
    let exampleEn: String
    let exampleZh: String

    enum CodingKeys: String, CodingKey {
        case word, level, phonetic, usphone, ukphone, meanings, summary
        case exampleEn = "example_en"
        case exampleZh = "example_zh"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = (try c.decodeIfPresent(String.self, forKey: .word) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        level = (try c.decodeIfPresent(String.self, forKey: .level) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        phonetic = (try c.decodeIfPresent(String.self, forKey: .phonetic) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        usphone = (try c.decodeIfPresent(String.self, forKey: .usphone) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ukphone = (try c.decodeIfPresent(String.self, forKey: .ukphone) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        meanings = (try c.decodeIfPresent([VocabMeaning].self, forKey: .meanings) ?? []).map {
            VocabMeaning(
                pos: $0.pos.trimmingCharacters(in: .whitespacesAndNewlines),
                cn: $0.cn.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        summary = (try c.decodeIfPresent(String.self, forKey: .summary) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        exampleEn = (try c.decodeIfPresent(String.self, forKey: .exampleEn) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        exampleZh = (try c.decodeIfPresent(String.self, forKey: .exampleZh) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayPhonetic: String {
        if !usphone.isEmpty { return "美 /\(usphone)/" }
        if !ukphone.isEmpty { return "英 /\(ukphone)/" }
        if !phonetic.isEmpty { return phonetic }
        return ""
    }
}

struct LocalDictLookupResult: Equatable, Sendable {
    let tappedWord: String
    let entry: LocalDictEntry?
    let matchedLemma: String?
}

@MainActor
final class LocalDictionary {
    static let shared = LocalDictionary()

    private var entriesByLower: [String: LocalDictEntry]?
    private var loadTask: Task<[String: LocalDictEntry], Never>?

    private init() {}

    func preload() {
        _ = ensureLoadedTask()
    }

    private func ensureLoadedTask() -> Task<[String: LocalDictEntry], Never> {
        if let task = loadTask {
            return task
        }
        let task = Task.detached(priority: .utility) { () -> [String: LocalDictEntry] in
            guard let url = Bundle.main.url(forResource: "cet46_vocab", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let items = try? JSONDecoder().decode([LocalDictEntry].self, from: data) else {
                return [:]
            }
            var map: [String: LocalDictEntry] = [:]
            map.reserveCapacity(items.count)
            for item in items {
                let key = item.word.lowercased()
                if !key.isEmpty && map[key] == nil {
                    map[key] = item
                }
            }
            return map
        }
        loadTask = task
        return task
    }

    func lookup(_ rawWord: String) async -> LocalDictLookupResult {
        let cleaned = Self.cleanWord(rawWord)
        guard !cleaned.isEmpty else {
            return LocalDictLookupResult(tappedWord: rawWord, entry: nil, matchedLemma: nil)
        }

        let map: [String: LocalDictEntry]
        if let cached = entriesByLower {
            map = cached
        } else {
            let loaded = await ensureLoadedTask().value
            entriesByLower = loaded
            map = loaded
        }

        let lower = cleaned.lowercased()
        if let direct = map[lower] {
            return LocalDictLookupResult(tappedWord: cleaned, entry: direct, matchedLemma: nil)
        }

        for candidate in Self.lemmaCandidates(for: lower) where candidate != lower {
            if let hit = map[candidate] {
                return LocalDictLookupResult(tappedWord: cleaned, entry: hit, matchedLemma: hit.word)
            }
        }

        return LocalDictLookupResult(tappedWord: cleaned, entry: nil, matchedLemma: nil)
    }

    nonisolated static func cleanWord(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        for suffix in ["'s", "’s", "s'", "s’"] {
            if s.lowercased().hasSuffix(suffix) && s.count > suffix.count {
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        return s.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
    }

    private static func lemmaCandidates(for lower: String) -> [String] {
        var candidates: [String] = []
        var seen: Set<String> = [lower]

        func appendCandidate(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard trimmed.count >= 2, !seen.contains(trimmed) else { return }
            seen.insert(trimmed)
            candidates.append(trimmed)
        }

        // 1. Apple NaturalLanguage 词形还原（anticipated -> anticipate, events -> event）
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = lower
        tagger.setLanguage(.english, range: lower.startIndex..<lower.endIndex)
        tagger.enumerateTags(
            in: lower.startIndex..<lower.endIndex,
            unit: .word,
            scheme: .lemma,
            options: [.omitPunctuation, .omitWhitespace]
        ) { tag, _ in
            if let lemma = tag?.rawValue {
                appendCandidate(lemma)
            }
            return false
        }

        // 2. 常见英语词尾变形兜底
        if lower.hasSuffix("ies") && lower.count > 4 {
            appendCandidate(String(lower.dropLast(3)) + "y")
        }
        if lower.hasSuffix("es") && lower.count > 4 {
            appendCandidate(String(lower.dropLast(2)))
        }
        if lower.hasSuffix("s") && lower.count > 3 && !lower.hasSuffix("ss") {
            appendCandidate(String(lower.dropLast(1)))
        }
        if lower.hasSuffix("ied") && lower.count > 4 {
            appendCandidate(String(lower.dropLast(3)) + "y")
        }
        if lower.hasSuffix("ed") && lower.count > 4 {
            let stem = String(lower.dropLast(2))
            appendCandidate(stem)
            appendCandidate(String(lower.dropLast(1))) // anticipated -> anticipate
            if stem.count >= 2 && stem.last == stem[stem.index(stem.endIndex, offsetBy: -2)] {
                appendCandidate(String(stem.dropLast()))
            }
        }
        if lower.hasSuffix("ing") && lower.count > 5 {
            let stem = String(lower.dropLast(3))
            appendCandidate(stem)
            appendCandidate(stem + "e")
            if stem.count >= 2 && stem.last == stem[stem.index(stem.endIndex, offsetBy: -2)] {
                appendCandidate(String(stem.dropLast()))
            }
        }
        if lower.hasSuffix("ly") && lower.count > 4 {
            appendCandidate(String(lower.dropLast(2)))
        }

        return candidates
    }
}
