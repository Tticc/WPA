import Foundation

enum BookshelfAIClassifier {
    private static let allowedCategories = Set(BookshelfGrouper.presetCategories)
    private static let batchSize = 20

    struct ClassificationSummary {
        let updatedCount: Int
        let failedCount: Int
        let skippedCount: Int
        let updatedBooks: [Book]
    }

    private struct BookInput: Encodable {
        let book_key: String
        let title: String
        let author: String
        let subjects: String
        let description: String
        let chapter_hint: String
    }

    private struct AIItem: Decodable {
        let book_key: String
        let category: String
    }

    @MainActor
    static func classifyBooks(
        _ targets: [Book],
        baseURL: String
    ) async throws -> ClassificationSummary {
        let candidates = targets.filter { $0.categorySource != "manual" }
        guard !candidates.isEmpty else {
            return ClassificationSummary(updatedCount: 0, failedCount: 0, skippedCount: 0, updatedBooks: [])
        }

        let allowedList = BookshelfGrouper.presetCategories.joined(separator: "、")
        let systemPrompt = """
        你是一个精准的图书分类器。请根据每本书的书名、作者、原始标签、简介与章节线索，从以下 17 个固定分类中为每本书选择最贴切的一个：
        \(allowedList)

        要求：
        1. 只能输出严格 JSON 数组，不要输出任何额外说明或 Markdown。
        2. 每个元素格式：{"book_key":"原样返回","category":"必须是上述 17 个分类之一"}。
        3. 如果确实无法判断，category 返回空字符串 ""。
        4. 不要发明新分类，也不要输出“导入书籍”“网页小说”“未分类”。
        """

        var updatedCount = 0
        var failedCount = 0
        var skippedCount = 0
        var updatedBooks: [Book] = []

        for start in stride(from: 0, to: candidates.count, by: batchSize) {
            let chunk = Array(candidates[start..<min(start + batchSize, candidates.count)])
            let payload = chunk.map { book in
                BookInput(
                    book_key: book.bookKey,
                    title: book.bookTitle,
                    author: book.author,
                    subjects: String(book.rawSubjects.prefix(120)),
                    description: String(book.description.prefix(200)),
                    chapter_hint: String(book.chapterTitle.prefix(60))
                )
            }
            let jsonData = try JSONEncoder().encode(payload)
            let userPrompt = "请分类以下书籍：\n" + (String(data: jsonData, encoding: .utf8) ?? "[]")

            let rawReply = try await AgentLLMClient.completeJSONWithSavedConfig(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                maxTokens: 1200,
                timeout: 45
            )
            let items = parseAIItems(from: rawReply)
            let allowedKeys = Set(chunk.map { $0.bookKey })
            var matchedKeys = Set<String>()

            for item in items {
                guard allowedKeys.contains(item.book_key), !matchedKeys.contains(item.book_key) else {
                    continue
                }
                let cat = item.category.trimmingCharacters(in: .whitespacesAndNewlines)
                guard allowedCategories.contains(cat) else {
                    skippedCount += 1
                    continue
                }
                matchedKeys.insert(item.book_key)
                do {
                    if let updated = try await APIClient.shared.updateBookMeta(
                        baseURL: baseURL,
                        bookKey: item.book_key,
                        category: cat,
                        categorySource: "ai"
                    ) {
                        updatedBooks.append(updated)
                        updatedCount += 1
                    } else {
                        failedCount += 1
                    }
                } catch {
                    failedCount += 1
                }
            }

            let unmatched = max(0, chunk.count - matchedKeys.count)
            skippedCount += unmatched
        }

        return ClassificationSummary(
            updatedCount: updatedCount,
            failedCount: failedCount,
            skippedCount: skippedCount,
            updatedBooks: updatedBooks
        )
    }

    static func parseAIItems(from raw: String) -> [AIItem] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = decodeItems(trimmed) {
            return direct
        }
        if let first = trimmed.firstIndex(of: "["),
           let last = trimmed.lastIndex(of: "]"),
           first <= last {
            let slice = String(trimmed[first...last])
            if let parsed = decodeItems(slice) {
                return parsed
            }
        }
        return []
    }

    private static func decodeItems(_ text: String) -> [AIItem]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([AIItem].self, from: data)
    }
}
