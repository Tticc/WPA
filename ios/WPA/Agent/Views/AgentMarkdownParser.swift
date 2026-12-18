import Foundation

enum AgentMarkdownTableAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing
}

struct AgentMarkdownListItem: Equatable, Sendable {
    let marker: String
    let indentLevel: Int
    let isTask: Bool
    let isChecked: Bool
    let text: String
}

struct AgentMarkdownFormattedMath: Equatable, Sendable {
    let text: String
    let isBoxed: Bool
}

struct AgentMarkdownInlineChunk: Equatable, Sendable {
    let markdownWithPlaceholders: String
    let mathSubstitutions: [String: AgentMarkdownFormattedMath]
    let orderedPlaceholders: [String]
}

enum AgentMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(lines: [String])
    case code(language: String, content: String)
    case mathBlock(latex: String)
    case table(headers: [String], alignments: [AgentMarkdownTableAlignment], rows: [[String]])
    case blockquote(lines: [String])
    case list(items: [AgentMarkdownListItem])
    case thematicBreak
}

enum AgentMarkdownParser {
    // MARK: - Block Parsing

    static func parse(_ text: String) -> [AgentMarkdownBlock] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [AgentMarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            if let fence = parseFenceOpening(trimmed) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let candidate = lines[i]
                    if isFenceClosing(candidate.trimmingCharacters(in: .whitespaces), char: fence.char, minLength: fence.length) {
                        i += 1
                        break
                    }
                    codeLines.append(candidate)
                    i += 1
                }
                blocks.append(.code(language: fence.info, content: codeLines.joined(separator: "\n")))
                continue
            }

            if let mathResult = parseDisplayMathBlock(lines: lines, startIndex: i) {
                blocks.append(.mathBlock(latex: mathResult.latex))
                i = mathResult.nextIndex
                continue
            }

            if i + 1 < lines.count,
               rawLine.contains("|"),
               let rawAlignments = parseTableAlignments(lines[i + 1]) {
                let headers = splitTableRow(rawLine)
                if !headers.isEmpty {
                    let colCount = headers.count
                    let alignments = normalizeAlignments(rawAlignments, count: colCount)
                    var rows: [[String]] = []
                    i += 2
                    while i < lines.count {
                        let rowRaw = lines[i]
                        let rowTrimmed = rowRaw.trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowRaw.contains("|") {
                            break
                        }
                        if !rowTrimmed.hasPrefix("|") && (rowTrimmed.hasPrefix("\\[") || rowTrimmed.hasPrefix("$$") || isNonTableBlockStarter(rawLine: rowRaw, nextLine: i + 1 < lines.count ? lines[i + 1] : nil)) {
                            break
                        }
                        rows.append(normalizeRow(splitTableRow(rowRaw), count: colCount))
                        i += 1
                    }
                    blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                    continue
                }
            }

            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var content = String(qTrimmed.dropFirst())
                    if content.hasPrefix(" ") || content.hasPrefix("\t") {
                        content.removeFirst()
                    }
                    quoteLines.append(content)
                    i += 1
                }
                blocks.append(.blockquote(lines: quoteLines))
                continue
            }

            if let firstItem = parseListItem(rawLine) {
                var items: [AgentMarkdownListItem] = [firstItem]
                i += 1
                while i < lines.count {
                    let nextRaw = lines[i]
                    if let nextItem = parseListItem(nextRaw) {
                        items.append(nextItem)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.list(items: items))
                continue
            }

            var paragraphLines: [String] = [rawLine]
            i += 1
            while i < lines.count {
                let nextRaw = lines[i]
                let nextTrimmed = nextRaw.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty {
                    break
                }
                let lookahead = i + 1 < lines.count ? lines[i + 1] : nil
                if isBlockStarter(rawLine: nextRaw, trimmed: nextTrimmed, nextLine: lookahead, lines: lines, index: i) {
                    break
                }
                paragraphLines.append(nextRaw)
                i += 1
            }
            blocks.append(.paragraph(lines: paragraphLines))
        }

        return blocks
    }

    private static func isBlockStarter(rawLine: String, trimmed: String, nextLine: String?, lines: [String], index: Int) -> Bool {
        if parseFenceOpening(trimmed) != nil { return true }
        if parseDisplayMathBlock(lines: lines, startIndex: index) != nil { return true }
        if isNonTableBlockStarter(rawLine: rawLine, nextLine: nextLine) { return true }
        if let nextLine, rawLine.contains("|"), parseTableAlignments(nextLine) != nil, !splitTableRow(rawLine).isEmpty {
            return true
        }
        return false
    }

    private static func isNonTableBlockStarter(rawLine: String, nextLine: String?) -> Bool {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if parseFenceOpening(trimmed) != nil { return true }
        if parseHeading(trimmed) != nil { return true }
        if isThematicBreak(trimmed) { return true }
        if trimmed.hasPrefix(">") { return true }
        if parseListItem(rawLine) != nil { return true }
        return false
    }

    private static func parseFenceOpening(_ trimmed: String) -> (char: Character, length: Int, info: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == first {
            count += 1
            idx = trimmed.index(after: idx)
        }
        guard count >= 3 else { return nil }
        let info = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        if first == "`" && info.contains("`") {
            return nil
        }
        return (first, count, info)
    }

    private static func isFenceClosing(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        guard !trimmed.isEmpty else { return false }
        var count = 0
        for ch in trimmed {
            if ch == char {
                count += 1
            } else {
                return false
            }
        }
        return count >= minLength
    }

    private static func parseDisplayMathBlock(lines: [String], startIndex: Int) -> (latex: String, nextIndex: Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        let delimiters: [(open: String, close: String)] = [("\\[", "\\]"), ("$$", "$$")]

        for (openDelim, closeDelim) in delimiters {
            guard trimmed.hasPrefix(openDelim) else { continue }
            let afterOpen = String(trimmed.dropFirst(openDelim.count))

            if let closeRange = afterOpen.range(of: closeDelim) {
                let trailing = String(afterOpen[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if trailing.isEmpty {
                    let latex = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    return (latex, startIndex + 1)
                }
                return nil
            }

            var collected: [String] = []
            if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty {
                collected.append(afterOpen)
            }
            var j = startIndex + 1
            while j < lines.count {
                let line = lines[j]
                if let closeRange = line.range(of: closeDelim) {
                    let beforeClose = String(line[..<closeRange.lowerBound])
                    if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
                        collected.append(beforeClose)
                    }
                    let trailing = String(line[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if trailing.isEmpty {
                        return (collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), j + 1)
                    }
                    return nil
                }
                let lineTrimmed = line.trimmingCharacters(in: .whitespaces)
                if lineTrimmed.isEmpty && !hasClosingMathAhead(lines: lines, from: j + 1, openDelim: openDelim, closeDelim: closeDelim) {
                    break
                }
                collected.append(line)
                j += 1
            }
            return (collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), j)
        }
        return nil
    }

    private static func hasClosingMathAhead(lines: [String], from start: Int, openDelim: String, closeDelim: String) -> Bool {
        for idx in start..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if lines[idx].contains(closeDelim) {
                return true
            }
            if trimmed.hasPrefix(openDelim) || parseFenceOpening(trimmed) != nil || parseHeading(trimmed) != nil {
                return false
            }
        }
        return false
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#" {
            level += 1
            if level > 6 { return nil }
            idx = trimmed.index(after: idx)
        }
        guard level >= 1, idx < trimmed.endIndex, (trimmed[idx] == " " || trimmed[idx] == "\t") else {
            return nil
        }
        var content = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        // Strip optional trailing closing #'s preceded by whitespace
        if content.hasSuffix("#") {
            let withoutHashes = content.reversed().drop { $0 == "#" }.reversed()
            let prefix = String(withoutHashes)
            if prefix.isEmpty || prefix.last == " " || prefix.last == "\t" {
                content = prefix.trimmingCharacters(in: .whitespaces)
            }
        }
        return (level, content)
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let marker = compact.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == marker }
    }

    private static func parseListItem(_ rawLine: String) -> AgentMarkdownListItem? {
        var leadingSpaces = 0
        var idx = rawLine.startIndex
        while idx < rawLine.endIndex {
            let ch = rawLine[idx]
            if ch == " " {
                leadingSpaces += 1
            } else if ch == "\t" {
                leadingSpaces += 2
            } else {
                break
            }
            idx = rawLine.index(after: idx)
        }

        let rest = String(rawLine[idx...])
        let indentLevel = min(leadingSpaces / 2, 4)

        if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ")
            || rest.hasPrefix("-\t") || rest.hasPrefix("*\t") || rest.hasPrefix("+\t") {
            let body = String(rest.dropFirst(2))
            if body.hasPrefix("[ ] ") || body == "[ ]" {
                let text = body == "[ ]" ? "" : String(body.dropFirst(4))
                return AgentMarkdownListItem(marker: "•", indentLevel: indentLevel, isTask: true, isChecked: false, text: text)
            }
            if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") || body == "[x]" || body == "[X]" {
                let text = body.count <= 3 ? "" : String(body.dropFirst(4))
                return AgentMarkdownListItem(marker: "•", indentLevel: indentLevel, isTask: true, isChecked: true, text: text)
            }
            let bullet = indentLevel == 0 ? "•" : "◦"
            return AgentMarkdownListItem(marker: bullet, indentLevel: indentLevel, isTask: false, isChecked: false, text: body)
        }

        var digitEnd = rest.startIndex
        var digitCount = 0
        while digitEnd < rest.endIndex, rest[digitEnd].isASCII, rest[digitEnd].isNumber {
            digitCount += 1
            if digitCount > 3 { return nil }
            digitEnd = rest.index(after: digitEnd)
        }
        if digitCount >= 1, digitEnd < rest.endIndex, (rest[digitEnd] == "." || rest[digitEnd] == ")") {
            let afterDelim = rest.index(after: digitEnd)
            if afterDelim < rest.endIndex, (rest[afterDelim] == " " || rest[afterDelim] == "\t") {
                let digits = String(rest[..<digitEnd])
                let body = String(rest[rest.index(after: afterDelim)...])
                return AgentMarkdownListItem(marker: "\(digits).", indentLevel: indentLevel, isTask: false, isChecked: false, text: body)
            }
        }
        return nil
    }

    private static func parseTableAlignments(_ rawLine: String) -> [AgentMarkdownTableAlignment]? {
        guard rawLine.contains("|") else { return nil }
        let rawCells = splitTableRowRaw(rawLine, preserveEscapes: false)
        guard !rawCells.isEmpty else { return nil }

        var result: [AgentMarkdownTableAlignment] = []
        for rawCell in rawCells {
            let cell = rawCell.trimmingCharacters(in: .whitespaces)
            guard !cell.isEmpty else { return nil }
            let leftColon = cell.hasPrefix(":")
            let rightColon = cell.hasSuffix(":")
            var middle = cell[...]
            if leftColon { middle = middle.dropFirst() }
            if rightColon && !middle.isEmpty { middle = middle.dropLast() }
            guard !middle.isEmpty, middle.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if leftColon && rightColon {
                result.append(.center)
            } else if rightColon {
                result.append(.trailing)
            } else {
                result.append(.leading)
            }
        }
        return result
    }

    private static func splitTableRow(_ rawLine: String) -> [String] {
        splitTableRowRaw(rawLine, preserveEscapes: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func splitTableRowRaw(_ rawLine: String, preserveEscapes: Bool) -> [String] {
        var trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") && !hasTrailingEscapedPipe(trimmed) {
            trimmed.removeLast()
        }

        let chars = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var i = 0
        var activeBacktickCount = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "`" {
                var run = 0
                while i + run < chars.count && chars[i + run] == "`" {
                    run += 1
                }
                if activeBacktickCount == 0 {
                    activeBacktickCount = run
                } else if activeBacktickCount == run {
                    activeBacktickCount = 0
                }
                current.append(contentsOf: repeatElement("`", count: run))
                i += run
                continue
            }

            if activeBacktickCount == 0 && ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append(preserveEscapes ? "|" : "\\")
                if !preserveEscapes { current.append("|") }
                i += 2
                continue
            }

            if activeBacktickCount == 0 && ch == "|" {
                cells.append(current)
                current = ""
                i += 1
                continue
            }

            current.append(ch)
            i += 1
        }
        cells.append(current)
        return cells
    }

    private static func hasTrailingEscapedPipe(_ text: String) -> Bool {
        guard text.hasSuffix("\\|") else { return false }
        var backslashes = 0
        for ch in text.dropLast().reversed() {
            if ch == "\\" { backslashes += 1 } else { break }
        }
        return backslashes % 2 == 1
    }

    private static func normalizeAlignments(_ alignments: [AgentMarkdownTableAlignment], count: Int) -> [AgentMarkdownTableAlignment] {
        if alignments.count == count { return alignments }
        if alignments.count > count { return Array(alignments.prefix(count)) }
        return alignments + Array(repeating: .leading, count: count - alignments.count)
    }

    private static func normalizeRow(_ row: [String], count: Int) -> [String] {
        if row.count == count { return row }
        if row.count > count { return Array(row.prefix(count)) }
        return row + Array(repeating: "", count: count - row.count)
    }

    // MARK: - Inline Math Extraction

    static func prepareInline(_ source: String) -> AgentMarkdownInlineChunk {
        guard source.contains("\\") || source.contains("$") else {
            return AgentMarkdownInlineChunk(
                markdownWithPlaceholders: source,
                mathSubstitutions: [:],
                orderedPlaceholders: []
            )
        }

        let chars = Array(source)
        var output = ""
        var substitutions: [String: AgentMarkdownFormattedMath] = [:]
        var orderedPlaceholders: [String] = []
        var i = 0

        func addMath(_ raw: String) {
            let placeholder = "\u{E000}WPAMATH\(orderedPlaceholders.count)END\u{E001}"
            substitutions[placeholder] = formatMath(raw)
            orderedPlaceholders.append(placeholder)
            output.append(placeholder)
        }

        while i < chars.count {
            let ch = chars[i]

            // Protect inline code spans verbatim
            if ch == "`" {
                var tickCount = 0
                while i + tickCount < chars.count && chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if let closeEnd = findClosingBackticks(chars, from: i + tickCount, count: tickCount) {
                    output.append(contentsOf: chars[i..<closeEnd])
                    i = closeEnd
                } else {
                    output.append(contentsOf: chars[i..<(i + tickCount)])
                    i += tickCount
                }
                continue
            }

            if ch == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "\\" || next == "$" {
                    output.append(ch)
                    output.append(next)
                    i += 2
                    continue
                }
                if next == "(", let match = findClosingBackslashDelim(chars, from: i + 2, closingChar: ")") {
                    addMath(match.inner)
                    i = match.nextIndex
                    continue
                }
                if next == "[", let match = findClosingBackslashDelim(chars, from: i + 2, closingChar: "]") {
                    addMath(match.inner)
                    i = match.nextIndex
                    continue
                }
            }

            if ch == "$" {
                if i + 1 < chars.count, chars[i + 1] == "$" {
                    if let match = findClosingDoubleDollar(chars, from: i + 2),
                       !match.inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        addMath(match.inner)
                        i = match.nextIndex
                        continue
                    }
                } else if let match = findClosingSingleDollar(chars, openIndex: i) {
                    addMath(match.inner)
                    i = match.nextIndex
                    continue
                }
            }

            output.append(ch)
            i += 1
        }

        return AgentMarkdownInlineChunk(
            markdownWithPlaceholders: output,
            mathSubstitutions: substitutions,
            orderedPlaceholders: orderedPlaceholders
        )
    }

    private static func findClosingBackticks(_ chars: [Character], from start: Int, count: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "`" {
                var run = 0
                while j + run < chars.count && chars[j + run] == "`" {
                    run += 1
                }
                if run == count {
                    return j + run
                }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    private static func findClosingBackslashDelim(_ chars: [Character], from start: Int, closingChar: Character) -> (inner: String, nextIndex: Int)? {
        var j = start
        while j < chars.count {
            if chars[j] == "\\", j + 1 < chars.count {
                if chars[j + 1] == closingChar {
                    return (String(chars[start..<j]), j + 2)
                }
                j += 2
                continue
            }
            j += 1
        }
        return nil
    }

    private static func findClosingDoubleDollar(_ chars: [Character], from start: Int) -> (inner: String, nextIndex: Int)? {
        var j = start
        while j < chars.count {
            if chars[j] == "\\" && j + 1 < chars.count {
                j += 2
                continue
            }
            if chars[j] == "$", j + 1 < chars.count, chars[j + 1] == "$" {
                return (String(chars[start..<j]), j + 2)
            }
            j += 1
        }
        return nil
    }

    private static func findClosingSingleDollar(_ chars: [Character], openIndex: Int) -> (inner: String, nextIndex: Int)? {
        let start = openIndex + 1
        guard start < chars.count else { return nil }
        let afterOpen = chars[start]
        guard afterOpen != "$", afterOpen != " ", afterOpen != "\t", afterOpen != "\n" else {
            return nil
        }

        var j = start
        while j < chars.count {
            let ch = chars[j]
            if ch == "\n" {
                return nil
            }
            if ch == "\\" && j + 1 < chars.count {
                j += 2
                continue
            }
            if ch == "$" {
                let prev = chars[j - 1]
                let next: Character? = (j + 1 < chars.count) ? chars[j + 1] : nil
                let prevValid = prev != " " && prev != "\t"
                let nextValid = next == nil || (next! != "$" && !(next!.isASCII && next!.isNumber))
                if prevValid && nextValid && j > start {
                    return (String(chars[start..<j]), j + 1)
                }
                return nil
            }
            j += 1
        }
        return nil
    }

    // MARK: - Lightweight LaTeX Math Formatting

    static func formatMath(_ rawLatex: String) -> AgentMarkdownFormattedMath {
        AgentLatexFormatter.format(rawLatex)
    }
}
