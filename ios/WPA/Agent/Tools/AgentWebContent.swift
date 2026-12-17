import Foundation

/// 使用系统 libxml2 解析静态 HTML，不创建浏览器、不加载子资源。
enum AgentWebContent {
    private static let limit = 10_000
    private static let ignored: Set<String> = [
        "head", "script", "style", "noscript", "template", "iframe", "svg", "canvas",
        "form", "button", "nav", "footer", "aside", "object", "embed"
    ]
    private static let blocks: Set<String> = [
        "main", "article", "section", "div", "p", "br", "li", "pre", "blockquote", "tr",
        "h1", "h2", "h3", "h4", "h5", "h6"
    ]

    static func extract(_ data: Data, mime: String) -> String? {
        guard !data.isEmpty, data.count <= AgentWebFetchTool.maxBytes,
              let decoded = String(data: data, encoding: .utf8) else { return nil }
        let text: String
        switch mime {
        case "text/html", "application/xhtml+xml":
            let flags = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
                | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
            let document = data.withUnsafeBytes { buffer in
                htmlReadMemory(buffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                               Int32(data.count), nil, "UTF-8", Int32(flags))
            }
            guard let document else { return nil }
            defer { xmlFreeDoc(document) }
            var output = ""
            append(xmlDocGetRootElement(document), to: &output, depth: 0)
            text = output.split(separator: "\n").lazy.map { line in
                line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }.filter { !$0.isEmpty }.joined(separator: "\n")
        case "text/plain", "text/markdown":
            text = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return nil
        }
        guard !text.isEmpty else { return nil }
        let prefix = String(text.unicodeScalars.prefix(limit))
        return prefix.utf8.count < text.utf8.count ? prefix + "\n[正文已截断]" : prefix
    }

    private static func append(_ start: xmlNodePtr?, to output: inout String, depth: Int) {
        guard depth < 128 else { return }
        var cursor = start
        while let node = cursor {
            let value = node.pointee
            cursor = value.next
            if value.type == XML_TEXT_NODE, let content = value.content {
                output += String(cString: content)
                continue
            }
            guard value.type == XML_ELEMENT_NODE, let name = value.name else { continue }
            let tag = String(cString: name).lowercased()
            guard !ignored.contains(tag), xmlHasProp(node, "hidden") == nil else { continue }
            if let hidden = xmlGetProp(node, "aria-hidden") {
                let skip = String(cString: hidden).lowercased() == "true"
                xmlFree(hidden)
                if skip { continue }
            }
            if blocks.contains(tag) { output += "\n" }
            if tag == "li" { output += "- " }
            if tag == "td" || tag == "th" { output += " " }
            if tag.count == 2, tag.first == "h", let level = tag.last?.wholeNumberValue, (1...6).contains(level) {
                output += String(repeating: "#", count: level) + " "
            }
            append(value.children, to: &output, depth: depth + 1)
            if blocks.contains(tag) { output += "\n" }
        }
    }
}
