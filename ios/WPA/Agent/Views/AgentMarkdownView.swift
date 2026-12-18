import SwiftUI

struct AgentMarkdownView: View {
    let text: String

    var body: some View {
        let blocks = AgentMarkdownParser.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                renderBlock(block)
            }
        }
    }

    @ViewBuilder
    private func renderBlock(_ block: AgentMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let content):
            headingView(level: level, content: content)

        case .paragraph(let lines):
            inlineText(lines.joined(separator: "\n"))
                .font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
                .textSelection(.enabled)

        case .code(let language, let code):
            AgentCodeBlockView(language: language, code: code)

        case .mathBlock(let latex):
            AgentMathBlockView(latex: latex)

        case .table(let headers, let alignments, let rows):
            AgentMarkdownTableView(headers: headers, alignments: alignments, rows: rows)

        case .blockquote(let lines):
            inlineText(lines.joined(separator: "\n"))
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .textSelection(.enabled)
                .padding(.leading, 11)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(AppTheme.toggleTint)
                        .frame(width: 3)
                }

        case .list(let items):
            AgentMarkdownListView(items: items)

        case .thematicBreak:
            Divider()
                .overlay(AppTheme.cardBorder)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, content: String) -> some View {
        switch level {
        case 1:
            inlineText(content)
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .textSelection(.enabled)
                .padding(.top, 4)
        case 2:
            inlineText(content)
                .font(.headline.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .textSelection(.enabled)
                .padding(.top, 4)
        case 3:
            inlineText(content)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .textSelection(.enabled)
                .padding(.top, 2)
        default:
            inlineText(content)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .textSelection(.enabled)
                .padding(.top, 2)
        }
    }

    private func inlineText(_ source: String) -> Text {
        Text(Self.makeInlineAttributedString(source))
    }

    static func makeInlineAttributedString(_ source: String) -> AttributedString {
        let chunk = AgentMarkdownParser.prepareInline(source)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )

        guard var attr = try? AttributedString(markdown: chunk.markdownWithPlaceholders, options: options) else {
            var fallback = source
            for placeholder in chunk.orderedPlaceholders {
                if let math = chunk.mathSubstitutions[placeholder] {
                    let text = math.isBoxed ? " \(math.text) " : math.text
                    fallback = fallback.replacingOccurrences(of: placeholder, with: text)
                }
            }
            return AttributedString(fallback)
        }

        for placeholder in chunk.orderedPlaceholders {
            guard let math = chunk.mathSubstitutions[placeholder],
                  let range = attr.range(of: placeholder) else {
                continue
            }
            let existingIntent = attr[range].inlinePresentationIntent
            let existingLink = attr[range].link
            var container = AttributeContainer()
            if let existingLink {
                container.link = existingLink
            }
            if math.isBoxed {
                container.inlinePresentationIntent = existingIntent.map { $0.union(.stronglyEmphasized) } ?? .stronglyEmphasized
                container.backgroundColor = AppTheme.lemonBadgeBackground
                container.foregroundColor = AppTheme.primaryText
                let replacement = AttributedString(" \(math.text) ", attributes: container)
                attr.replaceSubrange(range, with: replacement)
            } else {
                if let existingIntent {
                    container.inlinePresentationIntent = existingIntent
                }
                let replacement = AttributedString(math.text, attributes: container)
                attr.replaceSubrange(range, with: replacement)
            }
        }

        return attr
    }
}

private struct AgentMathBlockView: View {
    let latex: String

    var body: some View {
        let formatted = AgentMarkdownParser.formatMath(latex)
        ViewThatFits(in: .horizontal) {
            mathContent(formatted)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .center)

            ScrollView(.horizontal, showsIndicators: false) {
                mathContent(formatted)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func mathContent(_ formatted: AgentMarkdownFormattedMath) -> some View {
        if formatted.isBoxed {
            Text(formatted.text)
                .font(.system(.subheadline, design: .serif).weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(AppTheme.lemonBadgeBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(AppTheme.softPillBorder, lineWidth: 1)
                )
        } else {
            Text(formatted.text)
                .font(.system(.subheadline, design: .serif))
                .foregroundStyle(AppTheme.primaryText)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
    }
}

private struct AgentMarkdownTableView: View {
    let headers: [String]
    let alignments: [AgentMarkdownTableAlignment]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow(alignment: .top) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, header in
                        cellView(text: header, colIndex: colIdx, isHeader: true)
                    }
                }
                .background(AppTheme.unselectedFill)

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                        .overlay(AppTheme.cardBorder)
                        .gridCellUnsizedAxes(.horizontal)

                    GridRow(alignment: .top) {
                        ForEach(Array(row.enumerated()), id: \.offset) { colIdx, cell in
                            cellView(text: cell, colIndex: colIdx, isHeader: false)
                        }
                    }
                }
            }
        }
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    private func cellView(text: String, colIndex: Int, isHeader: Bool) -> some View {
        let align = colIndex < alignments.count ? alignments[colIndex] : .leading
        return Text(AgentMarkdownView.makeInlineAttributedString(text))
            .font(isHeader ? .footnote.weight(.semibold) : .footnote)
            .foregroundStyle(AppTheme.primaryText)
            .multilineTextAlignment(textAlignment(for: align))
            .frame(minWidth: 64, maxWidth: 220, alignment: frameAlignment(for: align))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .gridColumnAlignment(columnAlignment(for: align))
            .textSelection(.enabled)
    }

    private func frameAlignment(for alignment: AgentMarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func columnAlignment(for alignment: AgentMarkdownTableAlignment) -> HorizontalAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(for alignment: AgentMarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

private struct AgentMarkdownListView: View {
    let items: [AgentMarkdownListItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 6) {
                    if item.isTask {
                        Image(systemName: item.isChecked ? "checkmark.square.fill" : "square")
                            .font(.subheadline)
                            .foregroundStyle(item.isChecked ? AppTheme.positiveText : AppTheme.secondaryText)
                    } else {
                        let isBullet = item.marker == "•" || item.marker == "◦"
                        Text(item.marker)
                            .font(.subheadline.weight(isBullet ? .bold : .medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Text(AgentMarkdownView.makeInlineAttributedString(item.text))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primaryText)
                        .textSelection(.enabled)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 14)
            }
        }
    }
}
