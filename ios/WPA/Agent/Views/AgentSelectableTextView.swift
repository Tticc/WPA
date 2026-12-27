import SwiftUI
import UIKit

struct AgentSelectableMarkdownTextView: UIViewRepresentable {
    let blocks: [AgentMarkdownBlock]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textStorage = NSTextStorage()
        let layoutManager = AgentMarkdownLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let tv = UITextView(frame: .zero, textContainer: textContainer)
        layoutManager.hostView = tv
        context.coordinator.textStorage = textStorage
        context.coordinator.layoutManager = layoutManager

        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.adjustsFontForContentSizeCategory = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let sig = Coordinator.Signature(
            blocks: blocks,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize
        )
        let trait = AgentMarkdownRichTextBuilder.makeTraitCollection(
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize
        )
        let positive = AppTheme.UI.positiveText.resolvedColor(with: trait)
        uiView.tintColor = positive
        uiView.linkTextAttributes = [
            .foregroundColor: positive,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]

        guard context.coordinator.lastSignature != sig else { return }
        context.coordinator.lastSignature = sig
        uiView.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        uiView.attributedText = AgentMarkdownRichTextBuilder.build(blocks: blocks, traitCollection: trait)
        uiView.invalidateIntrinsicContentSize()
        uiView.setNeedsDisplay()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return nil
        }
        guard uiView.attributedText.length > 0 else {
            return CGSize(width: width, height: 0)
        }
        if abs(uiView.textContainer.size.width - width) > 0.5 {
            uiView.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    @MainActor
    final class Coordinator {
        struct Signature: Equatable {
            let blocks: [AgentMarkdownBlock]
            let colorScheme: ColorScheme
            let dynamicTypeSize: DynamicTypeSize
        }

        var textStorage: NSTextStorage?
        var layoutManager: AgentMarkdownLayoutManager?
        var lastSignature: Signature?
    }
}

struct AgentSelectableTextView: UIViewRepresentable {
    enum Content: Equatable {
        case plain(String)
        case inlineMarkdown(String)
    }

    let content: Content
    let style: AgentMarkdownRichTextBuilder.PlainStyle
    var colorKind: AgentMarkdownRichTextBuilder.ColorKind = .primary
    var alignment: NSTextAlignment = .left
    var hugsHorizontal: Bool = false
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = nil
    var lineSpacing: CGFloat = 2

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let initialWidth: CGFloat = hugsHorizontal ? .greatestFiniteMagnitude : 0
        let textContainer = NSTextContainer(size: CGSize(width: initialWidth, height: .greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = !hugsHorizontal
        layoutManager.addTextContainer(textContainer)

        let tv = UITextView(frame: .zero, textContainer: textContainer)
        context.coordinator.textStorage = textStorage
        context.coordinator.layoutManager = layoutManager

        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.adjustsFontForContentSizeCategory = false
        tv.setContentCompressionResistancePriority(hugsHorizontal ? .required : .defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let sig = Coordinator.Signature(
            content: content,
            style: style,
            colorKind: colorKind,
            alignment: alignment,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            lineSpacing: lineSpacing
        )
        let trait = AgentMarkdownRichTextBuilder.makeTraitCollection(
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize
        )
        let positive = AppTheme.UI.positiveText.resolvedColor(with: trait)
        uiView.tintColor = positive
        uiView.linkTextAttributes = [
            .foregroundColor: positive,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]

        guard context.coordinator.lastSignature != sig else { return }
        context.coordinator.lastSignature = sig
        uiView.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light

        let baseFont = AgentMarkdownRichTextBuilder.makeFont(for: style, traitCollection: trait)
        let textColor = AgentMarkdownRichTextBuilder.resolveColor(colorKind, traitCollection: trait)
        let isBold = style == .footnoteBold || style == .subheadlineSerifBold

        let attributed: NSMutableAttributedString
        switch content {
        case .plain(let raw):
            attributed = NSMutableAttributedString(string: raw, attributes: [
                .font: baseFont,
                .foregroundColor: textColor
            ])
        case .inlineMarkdown(let raw):
            attributed = AgentMarkdownRichTextBuilder.makeInlineNSAttributedString(
                raw,
                baseFont: baseFont,
                textColor: textColor,
                baseBold: isBold,
                traitCollection: trait
            )
        }

        if attributed.length > 0 {
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = alignment
            pStyle.lineSpacing = lineSpacing
            attributed.addAttribute(.paragraphStyle, value: pStyle, range: NSRange(location: 0, length: attributed.length))
        }

        uiView.attributedText = attributed
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard uiView.attributedText.length > 0 else {
            return CGSize(width: minWidth ?? 0, height: 0)
        }

        if hugsHorizontal {
            let maxW = CGFloat.greatestFiniteMagnitude
            uiView.textContainer.size = CGSize(width: maxW, height: .greatestFiniteMagnitude)
            uiView.layoutManager.ensureLayout(for: uiView.textContainer)
            let fitted = uiView.sizeThatFits(CGSize(width: maxW, height: .greatestFiniteMagnitude))
            return CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
        }

        let targetWidth: CGFloat
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            var w = proposed
            if let minW = minWidth { w = max(w, minW) }
            if let maxW = maxWidth { w = min(w, maxW) }
            targetWidth = w
        } else {
            uiView.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            uiView.layoutManager.ensureLayout(for: uiView.textContainer)
            var natural = ceil(uiView.layoutManager.usedRect(for: uiView.textContainer).width)
            if let minW = minWidth { natural = max(natural, minW) }
            if let maxW = maxWidth { natural = min(natural, maxW) }
            targetWidth = max(natural, 1)
        }

        if abs(uiView.textContainer.size.width - targetWidth) > 0.5 {
            uiView.textContainer.size = CGSize(width: targetWidth, height: .greatestFiniteMagnitude)
        }
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: ceil(fitted.height))
    }

    @MainActor
    final class Coordinator {
        struct Signature: Equatable {
            let content: Content
            let style: AgentMarkdownRichTextBuilder.PlainStyle
            let colorKind: AgentMarkdownRichTextBuilder.ColorKind
            let alignment: NSTextAlignment
            let colorScheme: ColorScheme
            let dynamicTypeSize: DynamicTypeSize
            let lineSpacing: CGFloat
        }

        var textStorage: NSTextStorage?
        var layoutManager: NSLayoutManager?
        var lastSignature: Signature?
    }
}
