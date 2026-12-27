import SwiftUI
import UIKit

extension NSAttributedString.Key {
    static let agentBlockquoteBar = NSAttributedString.Key("wpa.agent.blockquoteBar")
    static let agentThematicBreak = NSAttributedString.Key("wpa.agent.thematicBreak")
}

/// 将连续的正文 Markdown 块合并为同一段富文本，交给单个 TextKit 1 UITextView 渲染，
/// 避免 SwiftUI 多 Text 分散选区及 iOS 27.3 卡片内 textSelection 坐标错位/反转问题。
enum AgentMarkdownSection: Equatable {
    case richText([AgentMarkdownBlock])
    case code(language: String, content: String)
    case mathBlock(latex: String)
    case table(headers: [String], alignments: [AgentMarkdownTableAlignment], rows: [[String]])

    static func group(_ blocks: [AgentMarkdownBlock]) -> [AgentMarkdownSection] {
        var sections: [AgentMarkdownSection] = []
        var buffer: [AgentMarkdownBlock] = []

        func flushBuffer() {
            if !buffer.isEmpty {
                sections.append(.richText(buffer))
                buffer.removeAll(keepingCapacity: true)
            }
        }

        for block in blocks {
            switch block {
            case .code(let language, let content):
                flushBuffer()
                sections.append(.code(language: language, content: content))
            case .mathBlock(let latex):
                flushBuffer()
                sections.append(.mathBlock(latex: latex))
            case .table(let headers, let alignments, let rows):
                flushBuffer()
                sections.append(.table(headers: headers, alignments: alignments, rows: rows))
            case .heading, .paragraph, .blockquote, .list, .thematicBreak:
                buffer.append(block)
            }
        }
        flushBuffer()
        return sections
    }
}

final class AgentMarkdownLayoutManager: NSLayoutManager {
    weak var hostView: UIView?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let textStorage = textStorage, textStorage.length > 0 else { return }

        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let clampedStart = max(0, charRange.location)
        let clampedEnd = min(textStorage.length, NSMaxRange(charRange))
        guard clampedStart < clampedEnd else { return }
        let safeRange = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        let trait = hostView?.traitCollection ?? .current

        let barColor = AppTheme.UI.toggleTint.resolvedColor(with: trait)
        barColor.setFill()
        textStorage.enumerateAttribute(.agentBlockquoteBar, in: safeRange, options: []) { value, attrRange, _ in
            guard value as? Bool == true else { return }
            let glyphRange = self.glyphRange(forCharacterRange: attrRange, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { return }
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY: CGFloat = 0
            self.enumerateLineFragments(forGlyphRange: glyphRange) { rect, _, _, _, _ in
                minY = min(minY, rect.minY)
                maxY = max(maxY, rect.maxY)
            }
            if minY < maxY {
                let barRect = CGRect(
                    x: origin.x,
                    y: origin.y + minY + 1,
                    width: 3,
                    height: max(4, maxY - minY - 2)
                )
                UIBezierPath(roundedRect: barRect, cornerRadius: 1.5).fill()
            }
        }

        let dividerColor = AppTheme.UI.cardBorder.resolvedColor(with: trait)
        dividerColor.setFill()
        let containerWidth = textContainers.first?.size.width ?? 0
        textStorage.enumerateAttribute(.agentThematicBreak, in: safeRange, options: []) { value, attrRange, _ in
            guard value as? Bool == true else { return }
            let glyphRange = self.glyphRange(forCharacterRange: attrRange, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { return }
            self.enumerateLineFragments(forGlyphRange: glyphRange) { rect, _, _, _, _ in
                let width = containerWidth > 0 ? containerWidth : rect.width
                let dividerRect = CGRect(
                    x: origin.x,
                    y: origin.y + rect.midY - 0.5,
                    width: max(0, width),
                    height: 1
                )
                UIRectFill(dividerRect)
            }
        }
    }
}

@MainActor
enum AgentMarkdownRichTextBuilder {
    enum PlainStyle: Equatable {
        case caption
        case captionMonospaced
        case footnote
        case footnoteBold
        case subheadlineSerif
        case subheadlineSerifBold
    }

    enum ColorKind: Equatable {
        case primary
        case secondary
    }

    static func makeTraitCollection(
        colorScheme: ColorScheme,
        dynamicTypeSize: DynamicTypeSize
    ) -> UITraitCollection {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let category = UIContentSizeCategory(dynamicTypeSize)
        return UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: style),
            UITraitCollection(preferredContentSizeCategory: category)
        ])
    }

    static func resolveColor(_ kind: ColorKind, traitCollection: UITraitCollection) -> UIColor {
        switch kind {
        case .primary:
            return AppTheme.UI.primaryText.resolvedColor(with: traitCollection)
        case .secondary:
            return AppTheme.UI.secondaryText.resolvedColor(with: traitCollection)
        }
    }

    static func makeFont(for style: PlainStyle, traitCollection: UITraitCollection) -> UIFont {
        switch style {
        case .caption:
            return UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        case .captionMonospaced:
            let base = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
            return UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
        case .footnote:
            return UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
        case .footnoteBold:
            let base = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
            return UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        case .subheadlineSerif:
            return makeSerifFont(traitCollection: traitCollection, bold: false)
        case .subheadlineSerifBold:
            return makeSerifFont(traitCollection: traitCollection, bold: true)
        }
    }

    private static func makeSerifFont(traitCollection: UITraitCollection, bold: Bool) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        if let desc = base.fontDescriptor.withDesign(.serif) {
            let target = bold ? (desc.withSymbolicTraits(.traitBold) ?? desc) : desc
            return UIFont(descriptor: target, size: base.pointSize)
        }
        return bold ? applyInlineTraits(to: base, bold: true, italic: false, code: false) : base
    }

    private static func makeHeadingFont(level: Int, traitCollection: UITraitCollection) -> UIFont {
        switch level {
        case 1:
            let base = UIFont.preferredFont(forTextStyle: .title3, compatibleWith: traitCollection)
            return UIFont.systemFont(ofSize: base.pointSize, weight: .bold)
        case 2:
            let base = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
            return UIFont.systemFont(ofSize: base.pointSize, weight: .bold)
        case 3:
            let base = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
            return UIFont.systemFont(ofSize: base.pointSize, weight: .bold)
        default:
            let base = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
            return UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        }
    }

    private static func applyInlineTraits(
        to base: UIFont,
        bold: Bool,
        italic: Bool,
        code: Bool
    ) -> UIFont {
        if code {
            return UIFont.monospacedSystemFont(
                ofSize: max(11, base.pointSize * 0.92),
                weight: bold ? .semibold : .regular
            )
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        if let desc = base.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: desc, size: base.pointSize)
        }
        if bold, let boldDesc = base.fontDescriptor.withSymbolicTraits(.traitBold) {
            return UIFont(descriptor: boldDesc, size: base.pointSize)
        }
        return base
    }

    static func makeInlineNSAttributedString(
        _ source: String,
        baseFont: UIFont,
        textColor: UIColor,
        baseBold: Bool = false,
        traitCollection: UITraitCollection
    ) -> NSMutableAttributedString {
        let chunk = AgentMarkdownParser.prepareInline(source)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let codeBg = AppTheme.UI.unselectedFill.resolvedColor(with: traitCollection)
        let lemonBg = AppTheme.UI.lemonBadgeBackground.resolvedColor(with: traitCollection)
        let primaryColor = AppTheme.UI.primaryText.resolvedColor(with: traitCollection)
        let linkColor = AppTheme.UI.positiveText.resolvedColor(with: traitCollection)

        let result = NSMutableAttributedString()
        if let attr = try? AttributedString(markdown: chunk.markdownWithPlaceholders, options: options) {
            for run in attr.runs {
                let text = String(attr[run.range].characters)
                guard !text.isEmpty else { continue }
                let intent = run.inlinePresentationIntent ?? []
                let isBold = baseBold || intent.contains(.stronglyEmphasized)
                let isItalic = intent.contains(.emphasized)
                let isCode = intent.contains(.code)
                let font = applyInlineTraits(to: baseFont, bold: isBold, italic: isItalic, code: isCode)

                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: run.link != nil ? linkColor : textColor
                ]
                if isCode {
                    attrs[.backgroundColor] = codeBg
                }
                if intent.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let url = run.link {
                    attrs[.link] = url
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: text, attributes: attrs))
            }
        } else {
            result.append(NSAttributedString(string: chunk.markdownWithPlaceholders, attributes: [
                .font: baseFont,
                .foregroundColor: textColor
            ]))
        }

        for placeholder in chunk.orderedPlaceholders {
            guard let math = chunk.mathSubstitutions[placeholder] else { continue }
            let nsRange = (result.string as NSString).range(of: placeholder)
            guard nsRange.location != NSNotFound, nsRange.length > 0 else { continue }

            var attrs = result.attributes(at: nsRange.location, effectiveRange: nil)
            if math.isBoxed {
                let currentFont = (attrs[.font] as? UIFont) ?? baseFont
                attrs[.font] = applyInlineTraits(to: currentFont, bold: true, italic: false, code: false)
                attrs[.backgroundColor] = lemonBg
                attrs[.foregroundColor] = primaryColor
                result.replaceCharacters(
                    in: nsRange,
                    with: NSAttributedString(string: " \(math.text) ", attributes: attrs)
                )
            } else {
                result.replaceCharacters(
                    in: nsRange,
                    with: NSAttributedString(string: math.text, attributes: attrs)
                )
            }
        }

        return result
    }

    static func build(
        blocks: [AgentMarkdownBlock],
        traitCollection: UITraitCollection
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let bodyFont = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        let primaryColor = AppTheme.UI.primaryText.resolvedColor(with: traitCollection)
        let secondaryColor = AppTheme.UI.secondaryText.resolvedColor(with: traitCollection)
        let positiveColor = AppTheme.UI.positiveText.resolvedColor(with: traitCollection)

        for (index, block) in blocks.enumerated() {
            let isFirst = index == 0
            let isLast = index == blocks.count - 1
            let blockGap: CGFloat = isLast ? 0 : 8

            switch block {
            case .heading(let level, let content):
                let font = makeHeadingFont(level: level, traitCollection: traitCollection)
                let attr = makeInlineNSAttributedString(
                    content,
                    baseFont: font,
                    textColor: primaryColor,
                    baseBold: true,
                    traitCollection: traitCollection
                )
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 2
                style.paragraphSpacingBefore = isFirst ? 0 : (level <= 2 ? 4 : 2)
                style.paragraphSpacing = blockGap
                applyBlock(
                    attr,
                    to: output,
                    paragraphStyle: style,
                    trailingFont: font,
                    appendNewline: !isLast,
                    extraAttributes: [:]
                )

            case .paragraph(let lines):
                let attr = makeInlineNSAttributedString(
                    lines.joined(separator: "\n"),
                    baseFont: bodyFont,
                    textColor: primaryColor,
                    traitCollection: traitCollection
                )
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 3
                style.paragraphSpacing = blockGap
                applyBlock(
                    attr,
                    to: output,
                    paragraphStyle: style,
                    trailingFont: bodyFont,
                    appendNewline: !isLast,
                    extraAttributes: [:]
                )

            case .blockquote(let lines):
                let attr = makeInlineNSAttributedString(
                    lines.joined(separator: "\n"),
                    baseFont: bodyFont,
                    textColor: secondaryColor,
                    traitCollection: traitCollection
                )
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 3
                style.firstLineHeadIndent = 14
                style.headIndent = 14
                style.paragraphSpacingBefore = isFirst ? 0 : 2
                style.paragraphSpacing = blockGap
                applyBlock(
                    attr,
                    to: output,
                    paragraphStyle: style,
                    trailingFont: bodyFont,
                    appendNewline: !isLast,
                    extraAttributes: [.agentBlockquoteBar: true]
                )

            case .list(let items):
                for (itemIndex, item) in items.enumerated() {
                    let isLastItem = itemIndex == items.count - 1
                    let baseIndent = CGFloat(item.indentLevel) * 14
                    let markerText: String
                    let markerColor: UIColor
                    let markerWeight: UIFont.Weight

                    if item.isTask {
                        markerText = item.isChecked ? "☑" : "☐"
                        markerColor = item.isChecked ? positiveColor : secondaryColor
                        markerWeight = .regular
                    } else {
                        markerText = item.marker
                        markerColor = secondaryColor
                        let isBullet = item.marker == "•" || item.marker == "◦"
                        markerWeight = isBullet ? .bold : .medium
                    }

                    let markerFont = UIFont.systemFont(ofSize: bodyFont.pointSize, weight: markerWeight)
                    let measuredWidth = (markerText as NSString).size(withAttributes: [.font: markerFont]).width
                    let markerColumnWidth = max(16, ceil(measuredWidth + 6))

                    let itemAttr = NSMutableAttributedString(
                        string: "\(markerText)\t",
                        attributes: [
                            .font: markerFont,
                            .foregroundColor: markerColor
                        ]
                    )
                    let contentAttr = makeInlineNSAttributedString(
                        item.text,
                        baseFont: bodyFont,
                        textColor: primaryColor,
                        traitCollection: traitCollection
                    )
                    itemAttr.append(contentAttr)

                    let style = NSMutableParagraphStyle()
                    style.firstLineHeadIndent = baseIndent
                    style.headIndent = baseIndent + markerColumnWidth
                    style.tabStops = [NSTextTab(textAlignment: .left, location: baseIndent + markerColumnWidth)]
                    style.defaultTabInterval = baseIndent + markerColumnWidth
                    style.lineSpacing = 3
                    style.paragraphSpacing = isLastItem ? blockGap : 5

                    let needsNewline = !isLastItem || !isLast
                    applyBlock(
                        itemAttr,
                        to: output,
                        paragraphStyle: style,
                        trailingFont: bodyFont,
                        appendNewline: needsNewline,
                        extraAttributes: [:]
                    )
                }

            case .thematicBreak:
                let breakFont = UIFont.systemFont(ofSize: 9)
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = isFirst ? 0 : 4
                style.paragraphSpacing = isLast ? 0 : 4
                let breakAttr = NSMutableAttributedString(
                    string: "\u{200B}",
                    attributes: [
                        .font: breakFont,
                        .foregroundColor: UIColor.clear
                    ]
                )
                applyBlock(
                    breakAttr,
                    to: output,
                    paragraphStyle: style,
                    trailingFont: breakFont,
                    appendNewline: !isLast,
                    extraAttributes: [.agentThematicBreak: true]
                )

            case .code, .mathBlock, .table:
                break
            }
        }

        return output
    }

    private static func applyBlock(
        _ attr: NSMutableAttributedString,
        to output: NSMutableAttributedString,
        paragraphStyle: NSParagraphStyle,
        trailingFont: UIFont,
        appendNewline: Bool,
        extraAttributes: [NSAttributedString.Key: Any]
    ) {
        if attr.length > 0 {
            let fullRange = NSRange(location: 0, length: attr.length)
            attr.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
            for (key, value) in extraAttributes {
                attr.addAttribute(key, value: value, range: fullRange)
            }
            output.append(attr)
        }
        if appendNewline {
            var newlineAttrs: [NSAttributedString.Key: Any] = [
                .font: trailingFont,
                .paragraphStyle: paragraphStyle
            ]
            for (key, value) in extraAttributes {
                newlineAttrs[key] = value
            }
            output.append(NSAttributedString(string: "\n", attributes: newlineAttrs))
        }
    }
}
