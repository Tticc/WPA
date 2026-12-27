import SwiftUI

private final class AgentMarkdownSectionsCacheEntry {
    let sections: [AgentMarkdownSection]

    init(sections: [AgentMarkdownSection]) {
        self.sections = sections
    }
}

@MainActor
private enum AgentMarkdownSectionsCache {
    private static let cache: NSCache<NSString, AgentMarkdownSectionsCacheEntry> = {
        let cache = NSCache<NSString, AgentMarkdownSectionsCacheEntry>()
        cache.countLimit = 64
        return cache
    }()

    static func sections(for source: String) -> [AgentMarkdownSection] {
        let key = source as NSString
        if let hit = cache.object(forKey: key) {
            return hit.sections
        }
        let parsed = AgentMarkdownSection.group(AgentMarkdownParser.parse(source))
        cache.setObject(AgentMarkdownSectionsCacheEntry(sections: parsed), forKey: key)
        return parsed
    }
}

struct AgentMarkdownView: View, Equatable {
    let text: String

    static func == (lhs: AgentMarkdownView, rhs: AgentMarkdownView) -> Bool {
        lhs.text == rhs.text
    }

    var body: some View {
        let sections = AgentMarkdownSectionsCache.sections(for: text)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                renderSection(section)
            }
        }
    }

    @ViewBuilder
    private func renderSection(_ section: AgentMarkdownSection) -> some View {
        switch section {
        case .richText(let blocks):
            AgentSelectableMarkdownTextView(blocks: blocks)

        case .code(let language, let code):
            AgentCodeBlockView(language: language, code: code)

        case .mathBlock(let latex):
            AgentMathBlockView(latex: latex)

        case .table(let headers, let alignments, let rows):
            AgentMarkdownTableView(headers: headers, alignments: alignments, rows: rows)
        }
    }
}

private struct AgentMathBlockView: View {
    let latex: String

    var body: some View {
        let formatted = AgentMarkdownParser.formatMath(latex)
        ViewThatFits(in: .horizontal) {
            mathContent(formatted)
                .frame(maxWidth: .infinity, alignment: .center)

            ScrollView(.horizontal, showsIndicators: false) {
                mathContent(formatted)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs + 2)
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func mathContent(_ formatted: AgentMarkdownFormattedMath) -> some View {
        AgentSelectableTextView(
            content: .plain(formatted.text),
            style: formatted.isBoxed ? .subheadlineSerifBold : .subheadlineSerif,
            colorKind: .primary,
            alignment: .center,
            hugsHorizontal: true
        )
        .padding(.horizontal, formatted.isBoxed ? AppTheme.Spacing.sm : 0)
        .padding(.vertical, formatted.isBoxed ? AppTheme.Spacing.xxs + 2 : 0)
        .background(formatted.isBoxed ? AppTheme.lemonBadgeBackground : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xs + 2, style: .continuous)
                .stroke(formatted.isBoxed ? AppTheme.softPillBorder : Color.clear, lineWidth: 1)
        )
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
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    private func cellView(text: String, colIndex: Int, isHeader: Bool) -> some View {
        let align = colIndex < alignments.count ? alignments[colIndex] : .leading
        return AgentSelectableTextView(
            content: .inlineMarkdown(text),
            style: isHeader ? .footnoteBold : .footnote,
            colorKind: .primary,
            alignment: nsTextAlignment(for: align),
            minWidth: 64,
            maxWidth: 220,
            lineSpacing: 2
        )
        .padding(.horizontal, AppTheme.Spacing.xs + 2)
        .padding(.vertical, AppTheme.Spacing.xs)
        .gridColumnAlignment(columnAlignment(for: align))
    }

    private func nsTextAlignment(for alignment: AgentMarkdownTableAlignment) -> NSTextAlignment {
        switch alignment {
        case .leading: return .left
        case .center: return .center
        case .trailing: return .right
        }
    }

    private func columnAlignment(for alignment: AgentMarkdownTableAlignment) -> HorizontalAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}
