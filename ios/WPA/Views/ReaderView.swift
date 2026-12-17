import SwiftUI
import UIKit

@MainActor
private final class ReaderScrollHolder: ObservableObject {
    weak var scrollView: UIScrollView? {
        didSet {
            if oldValue !== scrollView {
                attachObservers(to: scrollView)
            }
        }
    }
    weak var textView: UITextView?
    var paragraphRanges: [NSRange] = []

    var activeChapterUrl: String = ""
    private var pendingRestoreUrl: String?
    private var pendingRestoreY: CGFloat?
    private var lastRequestedSpacerForUrl: String?
    private var saveDebounceTask: Task<Void, Never>?
    private var restoreFallbackTask: Task<Void, Never>?
    private var lastSavedY: CGFloat = -1

    var onSaveScrollPosition: ((String, Double) -> Void)?
    var onNeedTailSpacer: ((CGFloat) -> Void)?

    private var offsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?

    func beginRestore(chapterUrl: String, targetY: CGFloat) {
        saveDebounceTask?.cancel()
        restoreFallbackTask?.cancel()
        activeChapterUrl = chapterUrl
        pendingRestoreUrl = chapterUrl
        pendingRestoreY = targetY
        lastRequestedSpacerForUrl = nil
        lastSavedY = targetY

        tryApplyPendingRestore()
        restoreFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.35))
            guard !Task.isCancelled else { return }
            self?.tryApplyPendingRestore(forceFinish: true)
        }
    }

    func resetForNewChapter(chapterUrl: String) {
        saveDebounceTask?.cancel()
        restoreFallbackTask?.cancel()
        activeChapterUrl = chapterUrl
        pendingRestoreUrl = nil
        pendingRestoreY = nil
        lastRequestedSpacerForUrl = nil
        lastSavedY = 0
    }

    func hasPendingRestore(for chapterUrl: String) -> Bool {
        pendingRestoreUrl == chapterUrl && pendingRestoreY != nil
    }

    func saveImmediately() {
        saveDebounceTask?.cancel()
        guard pendingRestoreUrl == nil,
              !activeChapterUrl.isEmpty,
              let sv = scrollView else { return }
        let minY = -sv.adjustedContentInset.top
        let y = max(0, sv.contentOffset.y - minY)
        lastSavedY = y
        onSaveScrollPosition?(activeChapterUrl, Double(y))
    }

    func recordTargetScroll(_ targetY: CGFloat, in sv: UIScrollView, chapterUrl: String) {
        saveDebounceTask?.cancel()
        guard !chapterUrl.isEmpty else { return }
        let minY = -sv.adjustedContentInset.top
        let y = max(0, targetY - minY)
        lastSavedY = y
        onSaveScrollPosition?(chapterUrl, Double(y))
    }

    private func attachObservers(to sv: UIScrollView?) {
        offsetObservation?.invalidate()
        contentSizeObservation?.invalidate()
        guard let sv else { return }

        offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.handleScrollOffsetChanged()
            }
        }
        contentSizeObservation = sv.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.tryApplyPendingRestore()
            }
        }
        tryApplyPendingRestore()
    }

    private func handleScrollOffsetChanged() {
        guard pendingRestoreUrl == nil,
              !activeChapterUrl.isEmpty,
              let sv = scrollView,
              sv.contentSize.height > 20 else { return }
        let minY = -sv.adjustedContentInset.top
        let y = max(0, sv.contentOffset.y - minY)
        guard abs(y - lastSavedY) >= 4 else { return }

        let url = activeChapterUrl
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled,
                  let self,
                  self.pendingRestoreUrl == nil,
                  self.activeChapterUrl == url else { return }
            self.lastSavedY = y
            self.onSaveScrollPosition?(url, Double(y))
        }
    }

    func tryApplyPendingRestore(forceFinish: Bool = false) {
        guard let url = pendingRestoreUrl,
              url == activeChapterUrl,
              let targetRelY = pendingRestoreY,
              let sv = scrollView,
              sv.bounds.height > 40 else { return }

        let minY = -sv.adjustedContentInset.top
        let desiredY = minY + targetRelY
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)

        if sv.contentSize.height <= sv.bounds.height && !forceFinish {
            return
        }

        var maxTextScrollY = maxY
        if let tv = textView {
            tv.layoutManager.ensureLayout(for: tv.textContainer)
            let glyphRange = tv.layoutManager.glyphRange(for: tv.textContainer)
            var lastTopInSV: CGFloat?
            tv.layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                guard usedRect.height > 2, usedRect.width > 0 else { return }
                let rectInTV = CGRect(
                    x: usedRect.origin.x + tv.textContainerInset.left,
                    y: usedRect.origin.y + tv.textContainerInset.top,
                    width: usedRect.width,
                    height: usedRect.height
                )
                lastTopInSV = tv.convert(rectInTV, to: sv).minY
            }
            if let lastTopInSV {
                maxTextScrollY = max(minY, round(lastTopInSV - 2))
            }
        }

        let clampedDesiredY = min(desiredY, maxTextScrollY)
        if clampedDesiredY > maxY + 2 && lastRequestedSpacerForUrl != url {
            let shortfall = ceil(clampedDesiredY - maxY)
            lastRequestedSpacerForUrl = url
            onNeedTailSpacer?(shortfall)
            return
        }

        if clampedDesiredY > maxY + 2 && !forceFinish {
            return
        }

        let finalY = max(minY, min(maxY, clampedDesiredY))
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: finalY), animated: false)
        lastSavedY = max(0, finalY - minY)
        pendingRestoreUrl = nil
        pendingRestoreY = nil
        restoreFallbackTask?.cancel()
    }
}

private struct ReaderTextSignature: Equatable {
    let chapterUrl: String
    let fontFamilyRaw: String
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let firstLineIndent: Bool
    let themeRaw: String
    let highlightIndex: Int?
}

private struct ChapterTextView: UIViewRepresentable {
    let chapter: ChapterContent
    let fontFamily: ReaderFontFamily
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let firstLineIndent: Bool
    let themeRaw: String
    let textColor: UIColor
    let highlightParagraphIndex: Int?
    let highlightColor: UIColor
    let holder: ReaderScrollHolder

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.isUserInteractionEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        holder.textView = tv
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        holder.textView = uiView
        let sig = ReaderTextSignature(
            chapterUrl: chapter.chapterUrl,
            fontFamilyRaw: fontFamily.rawValue,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            firstLineIndent: firstLineIndent,
            themeRaw: themeRaw,
            highlightIndex: highlightParagraphIndex
        )
        guard context.coordinator.lastSignature != sig else { return }
        context.coordinator.lastSignature = sig

        let (attributed, ranges) = buildAttributedContent()
        holder.paragraphRanges = ranges
        uiView.attributedText = attributed
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let targetWidth = proposal.width ?? UIScreen.main.bounds.width
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: ceil(fitted.height))
    }

    private func buildAttributedContent() -> (NSAttributedString, [NSRange]) {
        let result = NSMutableAttributedString()
        var ranges: [NSRange] = []

        // 段落 0：章节标题
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineSpacing = max(2, lineSpacing * 0.5)
        titleStyle.paragraphSpacing = paragraphSpacing + 8
        let titleFont = fontFamily.uiFont(size: fontSize + 5, weight: .bold)
        var titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: textColor,
            .paragraphStyle: titleStyle
        ]
        if highlightParagraphIndex == 0 {
            titleAttrs[.backgroundColor] = highlightColor
        }
        let titleStart = result.length
        result.append(NSAttributedString(string: chapter.chapterTitle, attributes: titleAttrs))
        ranges.append(NSRange(location: titleStart, length: result.length - titleStart))
        if !chapter.paragraphs.isEmpty {
            result.append(NSAttributedString(string: "\n", attributes: [.font: titleFont]))
        }

        // 正文段落 1...N
        let bodyFont = fontFamily.uiFont(size: fontSize, weight: .regular)
        for (idx, para) in chapter.paragraphs.enumerated() {
            let speechIdx = idx + 1
            let isLast = (idx == chapter.paragraphs.count - 1)
            let display = firstLineIndent ? "　　\(para)" : para

            let pStyle = NSMutableParagraphStyle()
            pStyle.lineSpacing = lineSpacing
            pStyle.paragraphSpacing = isLast ? 0 : paragraphSpacing
            var attrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont,
                .foregroundColor: textColor,
                .paragraphStyle: pStyle
            ]
            if highlightParagraphIndex == speechIdx {
                attrs[.backgroundColor] = highlightColor
            }
            let pStart = result.length
            result.append(NSAttributedString(string: display, attributes: attrs))
            ranges.append(NSRange(location: pStart, length: result.length - pStart))
            if !isLast {
                result.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            }
        }
        return (result, ranges)
    }

    final class Coordinator {
        var lastSignature: ReaderTextSignature?
    }
}

private struct ScrollViewFinder: UIViewRepresentable {
    let holder: ReaderScrollHolder

    func makeUIView(context: Context) -> UIView {
        let view = FinderView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onMove = { [weak holder] sv in
            sv.clipsToBounds = true
            holder?.scrollView = sv
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let sv = findScrollView(from: uiView) {
            sv.clipsToBounds = true
            holder.scrollView = sv
        }
    }

    private func findScrollView(from view: UIView) -> UIScrollView? {
        var current: UIView? = view.superview
        while let cur = current {
            if let sv = cur as? UIScrollView {
                return sv
            }
            current = cur.superview
        }
        return nil
    }

    private final class FinderView: UIView {
        var onMove: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var current: UIView? = superview
            while let cur = current {
                if let sv = cur as? UIScrollView {
                    onMove?(sv)
                    break
                }
                current = cur.superview
            }
        }
    }
}

struct ReaderView: View {
    let book: Book
    let initialChapterUrl: String

    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var speech: SpeechManager
    @Environment(\.dismiss) private var dismiss

    @StateObject private var scrollHolder = ReaderScrollHolder()

    @State private var currentChapter: ChapterContent?
    @State private var currentUrl: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String = ""
    @State private var showChrome: Bool = false
    @State private var showTOC: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showSpeechSheet: Bool = false
    @State private var isPrefetching: Bool = false
    @State private var prefetchStatus: String = ""
    @State private var toastText: String = ""
    @State private var tailSpacerHeight: CGFloat = 0
    @State private var toastTask: Task<Void, Never>?
    @State private var prefetchTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            settings.theme.backgroundColor
                .ignoresSafeArea()

            if let chapter = currentChapter {
                contentScrollView(chapter: chapter)
            } else if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载章节...")
                        .font(.subheadline)
                        .foregroundStyle(settings.theme.secondaryTextColor)
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(settings.theme.secondaryTextColor)
                    Text(errorMessage.isEmpty ? "无法加载该章节" : errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(settings.theme.secondaryTextColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    HStack(spacing: 16) {
                        Button("返回书架") { dismiss() }
                            .buttonStyle(.bordered)
                        Button("重试") {
                            Task { await loadChapter(url: currentUrl.isEmpty ? initialChapterUrl : currentUrl, syncProgress: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            if showChrome {
                chromeOverlay
            }

            if !toastText.isEmpty {
                VStack {
                    Spacer()
                    Text(toastText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.84))
                        .clipShape(Capsule())
                        .padding(.bottom, showChrome ? 80 : 32)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(settings.theme.colorScheme)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $showTOC) {
            TOCView(book: book, currentChapterUrl: currentChapter?.chapterUrl ?? currentUrl) { meta in
                Task {
                    await loadChapter(url: meta.chapterUrl, syncProgress: true)
                }
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            readerSettingsSheet
                .presentationDetents([.fraction(0.68), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSpeechSheet) {
            speechControlSheet
                .presentationDetents([.medium])
        }
        .task {
            let store = localStore
            scrollHolder.onSaveScrollPosition = { url, offsetY in
                store.saveScrollPosition(chapterUrl: url, offsetY: offsetY)
            }
            scrollHolder.onNeedTailSpacer = { shortfall in
                tailSpacerHeight += shortfall
            }
            setupSpeechCallbacks()
            let targetUrl = initialChapterUrl.isEmpty ? (book.chapterUrl.isEmpty ? book.latestCachedUrl : book.chapterUrl) : initialChapterUrl
            await loadChapter(url: targetUrl, syncProgress: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            scrollHolder.saveImmediately()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            scrollHolder.saveImmediately()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            scrollHolder.saveImmediately()
        }
        .onDisappear {
            scrollHolder.saveImmediately()
            prefetchTask?.cancel()
            toastTask?.cancel()
        }
    }

    @ViewBuilder
    private func contentScrollView(chapter: ChapterContent) -> some View {
        GeometryReader { geo in
            let topGap: CGFloat = 12
            let bottomGap: CGFloat = 14
            let readingHeight = max(120, geo.size.height - topGap - bottomGap)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: settings.paragraphSpacing) {
                        ScrollViewFinder(holder: scrollHolder)
                            .frame(width: 0, height: 0)

                        // 顶部书名（右上角留空）
                        Text(chapter.bookTitle)
                            .lineLimit(1)
                            .font(.caption)
                            .foregroundStyle(settings.theme.secondaryTextColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .id("top")

                        let activeSpeechIdx: Int? = (
                            speech.isSpeaking &&
                            speech.activeChapterTitle == chapter.chapterTitle &&
                            speech.currentParagraphIndex >= 0
                        ) ? speech.currentParagraphIndex : nil

                        ChapterTextView(
                            chapter: chapter,
                            fontFamily: settings.fontFamily,
                            fontSize: settings.fontSize,
                            lineSpacing: settings.lineSpacing,
                            paragraphSpacing: settings.paragraphSpacing,
                            firstLineIndent: settings.firstLineIndent,
                            themeRaw: settings.themeRaw,
                            textColor: UIColor(settings.theme.textColor),
                            highlightParagraphIndex: activeSpeechIdx,
                            highlightColor: UIColor(AppTheme.readerAccent).withAlphaComponent(0.16),
                            holder: scrollHolder
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // 空白垫高区（参考 PWA #r-tail-spacer：短章自动把按钮固定在底部约 1/4 处，长章末页翻屏也对齐该固定位置）
                        Spacer(minLength: tailSpacerHeight)

                        // 章末大按钮翻页区（参考 PWA：顺序为 下一章 / 目录 / 上一章，位于底部约 25% 处）
                        chapterFooterButtons(chapter: chapter)
                            .padding(.top, 18)
                            .padding(.bottom, max(80, readingHeight * 0.22 + 28))
                    }
                    .padding(.horizontal, settings.horizontalPadding)
                    .frame(minHeight: readingHeight, alignment: .top)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .global) { location in
                        let minY = geo.frame(in: .global).minY
                        handleReaderTap(globalY: location.y, viewportTopY: minY, viewportHeight: geo.size.height)
                    }
                }
                .frame(height: readingHeight)
                .clipped()
                .padding(.top, topGap)
                .padding(.bottom, bottomGap)
                .onChange(of: currentChapter?.chapterUrl) { _, newUrl in
                    if let newUrl, scrollHolder.hasPendingRestore(for: newUrl) {
                        DispatchQueue.main.async {
                            scrollHolder.tryApplyPendingRestore()
                        }
                        return
                    }
                    tailSpacerHeight = 0
                    if let sv = scrollHolder.scrollView {
                        sv.setContentOffset(CGPoint(x: 0, y: -sv.adjustedContentInset.top), animated: false)
                    }
                    proxy.scrollTo("top", anchor: .top)
                }
                .onChange(of: settings.fontSize) { _, _ in tailSpacerHeight = 0 }
                .onChange(of: settings.fontFamilyRaw) { _, _ in tailSpacerHeight = 0 }
                .onChange(of: speech.currentParagraphIndex) { _, newIdx in
                    guard speech.isSpeaking, newIdx >= 0,
                          speech.activeChapterTitle == chapter.chapterTitle else { return }
                    scrollToSpeechParagraph(index: newIdx)
                }
            }
        }
    }

    // 点击区域与 PWA 保持一致：上方 30% 上一屏/上一章，30%~50% 呼出菜单，下方 50% 向下翻屏（到章末不自动切下一章）
    private func handleReaderTap(globalY: CGFloat, viewportTopY: CGFloat, viewportHeight: CGFloat) {
        if showChrome {
            withAnimation(.easeInOut(duration: 0.18)) {
                showChrome = false
            }
            return
        }

        if !settings.tapToPage {
            withAnimation(.easeInOut(duration: 0.18)) {
                showChrome = true
            }
            return
        }

        let ratio = (globalY - viewportTopY) / max(1, viewportHeight)
        if ratio < 0.30 {
            pageScroll(direction: -1)
        } else if ratio <= 0.50 {
            withAnimation(.easeInOut(duration: 0.18)) {
                showChrome = true
            }
        } else {
            pageScroll(direction: 1)
        }
    }

    private func scrollToSpeechParagraph(index: Int) {
        guard let sv = scrollHolder.scrollView,
              let tv = scrollHolder.textView,
              index >= 0, index < scrollHolder.paragraphRanges.count else { return }
        let charRange = scrollHolder.paragraphRanges[index]
        tv.layoutManager.ensureLayout(for: tv.textContainer)
        let glyphRange = tv.layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        let rectInTV = tv.layoutManager.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer)
        let rectInSV = tv.convert(rectInTV, to: sv)
        let minY = -sv.adjustedContentInset.top
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        let targetY = min(maxY, max(minY, rectInSV.midY - sv.bounds.height * 0.45))
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: true)
    }

    private func collectVisibleLineRects(sv: UIScrollView, tv: UITextView) -> [(top: CGFloat, bottom: CGFloat)] {
        tv.layoutManager.ensureLayout(for: tv.textContainer)
        let glyphRange = tv.layoutManager.glyphRange(for: tv.textContainer)
        var rects: [(top: CGFloat, bottom: CGFloat)] = []
        let scrollY = sv.contentOffset.y
        tv.layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            guard usedRect.height > 2, usedRect.width > 0 else { return }
            let rectInTV = CGRect(
                x: usedRect.origin.x + tv.textContainerInset.left,
                y: usedRect.origin.y + tv.textContainerInset.top,
                width: usedRect.width,
                height: usedRect.height
            )
            let rectInSV = tv.convert(rectInTV, to: sv)
            rects.append((top: rectInSV.minY - scrollY, bottom: rectInSV.maxY - scrollY))
        }
        return rects
    }

    private func pageScroll(direction: Int) {
        guard let sv = scrollHolder.scrollView else {
            withAnimation(.easeInOut(duration: 0.18)) {
                showChrome.toggle()
            }
            return
        }

        let minY = -sv.adjustedContentInset.top
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        let visibleTop: CGFloat = 2
        let visibleBottom: CGFloat = max(visibleTop + 60, sv.bounds.height - 2)
        let fallbackStep = max(120, round(visibleBottom - visibleTop - 24))
        let lines = scrollHolder.textView.map { collectVisibleLineRects(sv: sv, tv: $0) } ?? []

        if direction < 0 {
            if sv.contentOffset.y <= minY + 4 {
                if (currentChapter?.prevCachedUrl ?? "").isEmpty {
                    showToast("已是第一章")
                } else {
                    Task { await goToPrevChapter() }
                }
                return
            }
            let firstLine = lines.first(where: { $0.top >= visibleTop - 5 && $0.bottom <= visibleBottom + 2 })
            let deltaUp = firstLine.map { -round(visibleBottom - $0.bottom) } ?? -fallbackStep
            let stepUp = deltaUp < -12 ? deltaUp : -fallbackStep
            let targetY = max(minY, sv.contentOffset.y + stepUp)
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: true)
            scrollHolder.recordTargetScroll(targetY, in: sv, chapterUrl: currentChapter?.chapterUrl ?? currentUrl)
        } else {
            if sv.contentOffset.y >= maxY - 16 {
                showToast((currentChapter?.nextCachedUrl ?? "").isEmpty ? "已到缓存末章" : "已到本章末尾")
                return
            }

            let lastLine = lines.last
            // 绝对上限：最后一行文字最多滚到首行位置，绝不能把所有文字都滚出顶部造成空白页
            let maxTextScrollY = lastLine.map { max(minY, sv.contentOffset.y + round($0.top - visibleTop)) } ?? maxY

            // 若末行文字已经完整出现在当前屏幕内，不再撑高空白区，仅平滑对齐到按钮区（或直接提示到末）
            if let lastLine, lastLine.bottom <= visibleBottom + 2 {
                let targetY = min(maxY, maxTextScrollY)
                if targetY > sv.contentOffset.y + 12 {
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: true)
                    scrollHolder.recordTargetScroll(targetY, in: sv, chapterUrl: currentChapter?.chapterUrl ?? currentUrl)
                } else {
                    showToast((currentChapter?.nextCachedUrl ?? "").isEmpty ? "已到缓存末章" : "已到本章末尾")
                }
                return
            }

            // 与 PWA 一致：优先把底部截断/贴边的那一行直接放到下一页第一行；否则取当前屏最后一行完整行作为衔接第一行
            var targetLine = lines.first(where: {
                $0.top > visibleTop + 12 && $0.top < visibleBottom && $0.bottom > visibleBottom - 2
            })
            if targetLine == nil {
                targetLine = lines.last(where: {
                    $0.top >= visibleTop && $0.bottom <= visibleBottom + 2
                })
            }
            var delta = targetLine.map { round($0.top - visibleTop) } ?? fallbackStep
            if delta <= 12 {
                delta = fallbackStep
            }

            let desiredY = min(maxTextScrollY, sv.contentOffset.y + delta)
            if desiredY <= sv.contentOffset.y + 8 {
                showToast((currentChapter?.nextCachedUrl ?? "").isEmpty ? "已到缓存末章" : "已到本章末尾")
                return
            }
            scrollHolder.recordTargetScroll(desiredY, in: sv, chapterUrl: currentChapter?.chapterUrl ?? currentUrl)
            if desiredY > maxY {
                let shortfall = ceil(desiredY - maxY)
                tailSpacerHeight += shortfall
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak sv] in
                    guard let sv else { return }
                    let newMaxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
                    let targetY = min(newMaxY, desiredY)
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: true)
                }
            } else {
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: desiredY), animated: true)
            }
        }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            toastText = text
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastText = ""
                }
            }
        }
    }

    @ViewBuilder
    private func speechHighlightBackground(for speechIdx: Int, chapter: ChapterContent) -> some View {
        if speech.isSpeaking &&
            speech.activeChapterTitle == chapter.chapterTitle &&
            speech.currentParagraphIndex == speechIdx {
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.readerAccent.opacity(0.16))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func chapterFooterButtons(chapter: ChapterContent) -> some View {
        VStack(spacing: 12) {
            Divider()
                .overlay(settings.theme.secondaryTextColor.opacity(0.22))
            if !prefetchStatus.isEmpty {
                Text(prefetchStatus)
                    .font(.caption2)
                    .foregroundStyle(settings.theme.secondaryTextColor)
            }
            HStack(spacing: 10) {
                Button {
                    Task { await goToNextChapter() }
                } label: {
                    Text(chapter.nextCachedUrl.isEmpty ? "已到末章" : "下一章")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(chapter.nextCachedUrl.isEmpty ? settings.theme.barBackgroundColor : AppTheme.readerAccent)
                        .foregroundStyle(chapter.nextCachedUrl.isEmpty ? settings.theme.secondaryTextColor : Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(chapter.nextCachedUrl.isEmpty)

                Button {
                    showTOC = true
                } label: {
                    Text("目录")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(settings.theme.barBackgroundColor)
                        .foregroundStyle(settings.theme.textColor)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Button {
                    Task { await goToPrevChapter() }
                } label: {
                    Text("上一章")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(settings.theme.barBackgroundColor)
                        .foregroundStyle(chapter.prevCachedUrl.isEmpty ? settings.theme.secondaryTextColor : settings.theme.textColor)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(chapter.prevCachedUrl.isEmpty)
            }
        }
    }

    private var chromeOverlay: some View {
        VStack {
            // 顶部栏
            HStack(spacing: 14) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentChapter?.chapterTitle ?? book.bookTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let ch = currentChapter {
                        Text("\(ch.bookTitle) · \(ch.chapterIndex)/\(ch.totalCached)")
                            .font(.caption2)
                            .foregroundStyle(settings.theme.secondaryTextColor)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    if speech.isSpeaking {
                        showSpeechSheet = true
                    } else if let ch = currentChapter {
                        speech.startReading(
                            chapter: ch,
                            fromParagraph: 0,
                            rate: Float(settings.speechRate),
                            voiceId: settings.speechVoiceIdentifier
                        )
                        showSpeechSheet = true
                    }
                } label: {
                    Image(systemName: speech.isSpeaking ? "headphones.circle.fill" : "headphones")
                        .font(.title3)
                }
            }
            .foregroundStyle(settings.theme.textColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(settings.theme.barBackgroundColor.opacity(0.96))

            Spacer()

            // 听书正在运行时的紧凑悬浮条
            if speech.isSpeaking {
                HStack(spacing: 14) {
                    Image(systemName: "waveform")
                        .foregroundStyle(AppTheme.readerAccent)
                    Text(speech.isPaused ? "听书已暂停" : "正在朗读第 \(max(1, speech.currentParagraphIndex)) 段")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(settings.theme.textColor)
                    if speech.remainingSeconds > 0 {
                        Text("\(speech.remainingSeconds / 60)m")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.readerAccent)
                    }
                    Spacer()
                    Button {
                        speech.isPaused ? speech.resume() : speech.pause()
                    } label: {
                        Image(systemName: speech.isPaused ? "play.fill" : "pause.fill")
                    }
                    Button {
                        speech.stop()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    Button("面板") {
                        showSpeechSheet = true
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            // 底部工具栏（与 PWA 一致：上一章 / 目录 / 听书 / 设置 / 下一章）
            HStack {
                Button {
                    Task { await goToPrevChapter() }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "backward.end")
                        Text("上一章").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled((currentChapter?.prevCachedUrl ?? "").isEmpty)

                Button {
                    showTOC = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }

                Button {
                    showSpeechSheet = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: speech.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                        Text("听书").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }

                Button {
                    showSettingsSheet = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "gearshape")
                        Text("设置").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }

                Button {
                    Task { await goToNextChapter() }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "forward.end")
                        Text("下一章").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled((currentChapter?.nextCachedUrl ?? "").isEmpty)
            }
            .foregroundStyle(settings.theme.textColor)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(settings.theme.barBackgroundColor.opacity(0.96))
        }
    }

    // MARK: - PWA 风格阅读设置面板

    private var readerSettingsSheet: some View {
        let localCount = localStore.cachedCountByBook[book.bookKey] ?? localStore.countLocalChapters(for: book.bookKey)
        let displayRate = (settings.speechRate / 0.50 * 10).rounded() / 10

        return ZStack {
            settings.theme.backgroundColor
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 标题栏
                    HStack {
                        Text("阅读设置")
                            .font(.headline)
                            .foregroundStyle(settings.theme.textColor)
                        Spacer()
                        sheetPillButton("完成", isActive: false) {
                            showSettingsSheet = false
                        }
                    }

                    // 主题配色
                    settingRow("主题配色") {
                        HStack(spacing: 8) {
                            ForEach(ReaderTheme.allCases) { theme in
                                sheetPillButton(theme.title, isActive: settings.theme == theme) {
                                    settings.theme = theme
                                }
                            }
                        }
                    }

                    // 字号大小
                    settingRow("字号大小") {
                        HStack(spacing: 10) {
                            sheetPillButton("A-", isActive: false) {
                                settings.fontSize = max(15, settings.fontSize - 1)
                            }
                            Text("\(Int(settings.fontSize))px")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(settings.theme.textColor)
                                .frame(minWidth: 42)
                            sheetPillButton("A+", isActive: false) {
                                settings.fontSize = min(28, settings.fontSize + 1)
                            }
                        }
                    }

                    // 字体风格
                    settingRow("字体风格") {
                        HStack(spacing: 8) {
                            ForEach(ReaderFontFamily.allCases) { fam in
                                sheetPillButton(fam.title, isActive: settings.fontFamily == fam) {
                                    settings.fontFamily = fam
                                }
                            }
                        }
                    }

                    // 预缓章数
                    settingRow("预缓章数") {
                        HStack(spacing: 8) {
                            ForEach([5, 10, 20, 30], id: \.self) { count in
                                sheetPillButton("\(count)章", isActive: settings.prefetchCount == count) {
                                    settings.prefetchCount = count
                                    triggerPrefetch(forceToast: true)
                                }
                            }
                        }
                    }

                    // 本地缓存
                    settingRow("本地缓存") {
                        HStack(spacing: 8) {
                            Text("共 \(localCount) 章")
                                .font(.caption)
                                .foregroundStyle(settings.theme.secondaryTextColor)
                                .lineLimit(1)
                            sheetPillButton(isPrefetching ? "缓存中..." : "补齐缓存", isActive: false) {
                                triggerPrefetch(forceToast: true)
                            }
                            .disabled(isPrefetching)
                            sheetPillButton("清空", isActive: false) {
                                prefetchTask?.cancel()
                                localStore.clearBookLocalCache(bookKey: book.bookKey)
                                prefetchStatus = ""
                                showToast("已清空本书本地章节缓存")
                            }
                        }
                    }

                    // 点击翻屏
                    settingRow("点击翻屏") {
                        sheetPillButton(settings.tapToPage ? "已开启" : "已关闭", isActive: settings.tapToPage) {
                            settings.tapToPage.toggle()
                        }
                    }

                    // 段首缩进
                    settingRow("段首缩进") {
                        sheetPillButton(settings.firstLineIndent ? "缩进两字" : "已关闭", isActive: settings.firstLineIndent) {
                            settings.firstLineIndent.toggle()
                        }
                    }

                    Divider()
                        .overlay(settings.theme.secondaryTextColor.opacity(0.25))

                    // 朗读语速
                    settingRow("朗读语速") {
                        HStack(spacing: 10) {
                            sheetPillButton("-", isActive: false) {
                                let next = max(0.7, ((displayRate - 0.1) * 10).rounded() / 10)
                                settings.speechRate = next * 0.50
                                speech.updateRateAndVoice(rate: Float(settings.speechRate), voiceId: settings.speechVoiceIdentifier)
                            }
                            Text(String(format: "%.1fx", displayRate))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(settings.theme.textColor)
                                .frame(minWidth: 40)
                            sheetPillButton("+", isActive: false) {
                                let next = min(2.0, ((displayRate + 0.1) * 10).rounded() / 10)
                                settings.speechRate = next * 0.50
                                speech.updateRateAndVoice(rate: Float(settings.speechRate), voiceId: settings.speechVoiceIdentifier)
                            }
                        }
                    }

                    // 朗读音色
                    settingRow("朗读音色") {
                        Picker("朗读音色", selection: $settings.speechVoiceIdentifier) {
                            Text("跟随系统中文（自动）").tag("")
                            ForEach(speech.availableChineseVoices(), id: \.identifier) { voice in
                                Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(settings.theme.textColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(settings.theme.barBackgroundColor)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onChange(of: settings.speechVoiceIdentifier) { _, newVal in
                            speech.updateRateAndVoice(rate: Float(settings.speechRate), voiceId: newVal)
                        }
                    }

                    // 定时停止
                    settingRow("定时停止") {
                        HStack(spacing: 6) {
                            ForEach(SleepTimerOption.allCases) { opt in
                                sheetPillButton(opt.title, isActive: speech.sleepTimerOption == opt) {
                                    speech.setSleepTimer(opt)
                                    let msg: String
                                    switch opt {
                                    case .off: msg = "已关闭定时停止"
                                    case .finishChapter: msg = "已设为本章末停止"
                                    case .min15, .min30, .min60: msg = "已设为 \(opt.rawValue) 分钟后停止"
                                    }
                                    showToast(msg)
                                }
                            }
                        }
                    }

                    if !toastText.isEmpty {
                        Text(toastText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.readerAccent)
                            .padding(.top, 2)
                    } else if !prefetchStatus.isEmpty {
                        Text(prefetchStatus)
                            .font(.caption)
                            .foregroundStyle(AppTheme.readerAccent)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
        }
    }

    @ViewBuilder
    private func settingRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(settings.theme.secondaryTextColor)
                .frame(width: 68, alignment: .leading)
                .lineLimit(1)
            Spacer(minLength: 4)
            content()
        }
    }

    @ViewBuilder
    private func sheetPillButton(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isActive ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(isActive ? AppTheme.readerAccent : settings.theme.barBackgroundColor)
                .foregroundStyle(isActive ? Color.white : settings.theme.textColor)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 熄屏听书控制面板

    private var speechControlSheet: some View {
        NavigationStack {
            Form {
                Section("播放控制") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(currentChapter?.chapterTitle ?? book.chapterTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(speech.isSpeaking ? (speech.isPaused ? "已暂停（支持锁屏继续）" : "后台听书中 · 支持熄屏连续播报") : "未开启听书")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if speech.isSpeaking {
                            Button {
                                speech.isPaused ? speech.resume() : speech.pause()
                            } label: {
                                Image(systemName: speech.isPaused ? "play.circle.fill" : "pause.circle.fill")
                                    .font(.system(size: 36))
                            }
                            .buttonStyle(.plain)
                        } else if let ch = currentChapter {
                            Button {
                                speech.startReading(
                                    chapter: ch,
                                    fromParagraph: 0,
                                    rate: Float(settings.speechRate),
                                    voiceId: settings.speechVoiceIdentifier
                                )
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 36))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if speech.isSpeaking {
                        Button("停止听书", role: .destructive) {
                            speech.stop()
                        }
                    }
                }

                Section("语速与音色") {
                    HStack {
                        Text("语速 \(String(format: "%.1fx", settings.speechRate / 0.50))")
                            .frame(width: 96, alignment: .leading)
                        Slider(value: $settings.speechRate, in: 0.35...1.0, step: 0.05) { editing in
                            if !editing {
                                speech.updateRateAndVoice(rate: Float(settings.speechRate), voiceId: settings.speechVoiceIdentifier)
                            }
                        }
                    }
                    Picker("中文发音人", selection: $settings.speechVoiceIdentifier) {
                        Text("系统默认").tag("")
                        ForEach(speech.availableChineseVoices(), id: \.identifier) { voice in
                            Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                        }
                    }
                    .onChange(of: settings.speechVoiceIdentifier) { _, newVal in
                        speech.updateRateAndVoice(rate: Float(settings.speechRate), voiceId: newVal)
                    }
                }

                Section("定时关闭") {
                    Picker("定时", selection: Binding(
                        get: { speech.sleepTimerOption },
                        set: { speech.setSleepTimer($0) }
                    )) {
                        ForEach(SleepTimerOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .pickerStyle(.segmented)

                    if speech.remainingSeconds > 0 {
                        let min = speech.remainingSeconds / 60
                        let sec = speech.remainingSeconds % 60
                        Text(String(format: "剩余时间：%02d:%02d", min, sec))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("后台听书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showSpeechSheet = false }
                }
            }
        }
    }

    // MARK: - 数据加载与切章

    private func setupSpeechCallbacks() {
        speech.onRequestNextChapter = { [self] in
            await goToNextChapter()
        }
        speech.onRequestPrevChapter = { [self] in
            await goToPrevChapter()
        }
    }

    private func applyLoadedChapter(_ chapter: ChapterContent) {
        tailSpacerHeight = 0
        if let savedY = localStore.loadScrollPosition(chapterUrl: chapter.chapterUrl) {
            scrollHolder.beginRestore(chapterUrl: chapter.chapterUrl, targetY: CGFloat(savedY))
        } else {
            scrollHolder.resetForNewChapter(chapterUrl: chapter.chapterUrl)
        }
        currentChapter = chapter
        errorMessage = ""
    }

    @discardableResult
    private func loadChapter(url: String, syncProgress: Bool) async -> ChapterContent? {
        guard !url.isEmpty else { return nil }
        if let oldUrl = currentChapter?.chapterUrl, oldUrl != url {
            scrollHolder.saveImmediately()
        }
        currentUrl = url

        // 1. 优先读取本地永久缓存，0ms 秒开
        if let cached = localStore.loadChapter(bookKey: book.bookKey, chapterUrl: url) {
            applyLoadedChapter(cached)
            if syncProgress {
                persistAndSyncProgress(chapter: cached)
            }
            triggerPrefetch(forceToast: false)
            return cached
        }

        // 2. 本机尚未缓存时，从 VPS /api/cache 拉取并落盘
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await APIClient.shared.fetchChapter(
                baseURL: settings.normalizedBaseURL,
                chapterUrl: url,
                sync: syncProgress
            )
            localStore.saveChapter(fetched)
            localStore.saveLocalProgress(bookKey: fetched.bookKey, chapterTitle: fetched.chapterTitle, chapterUrl: fetched.chapterUrl)
            applyLoadedChapter(fetched)
            triggerPrefetch(forceToast: false)
            return fetched
        } catch {
            errorMessage = "加载章节失败（离线时需先缓存本章）：\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    private func goToNextChapter() async -> ChapterContent? {
        guard let next = currentChapter?.nextCachedUrl, !next.isEmpty else { return nil }
        return await loadChapter(url: next, syncProgress: true)
    }

    @discardableResult
    private func goToPrevChapter() async -> ChapterContent? {
        guard let prev = currentChapter?.prevCachedUrl, !prev.isEmpty else { return nil }
        return await loadChapter(url: prev, syncProgress: true)
    }

    private func persistAndSyncProgress(chapter: ChapterContent) {
        localStore.saveLocalProgress(bookKey: chapter.bookKey, chapterTitle: chapter.chapterTitle, chapterUrl: chapter.chapterUrl)
        Task {
            do {
                try await APIClient.shared.syncProgress(
                    baseURL: settings.normalizedBaseURL,
                    bookKey: chapter.bookKey,
                    chapterTitle: chapter.chapterTitle,
                    chapterUrl: chapter.chapterUrl
                )
            } catch {
                localStore.queuePendingProgress(
                    bookKey: chapter.bookKey,
                    chapterTitle: chapter.chapterTitle,
                    chapterUrl: chapter.chapterUrl
                )
            }
        }
    }

    private func triggerPrefetch(forceToast: Bool) {
        guard let chapter = currentChapter else { return }
        prefetchTask?.cancel()
        prefetchTask = Task {
            await ensureAheadCached(from: chapter, forceToast: forceToast)
        }
    }

    private func ensureAheadCached(from chapter: ChapterContent, forceToast: Bool) async {
        let target = max(5, settings.prefetchCount)
        // 如果当前章自身（如被清空缓存后）也不在本地，先把当前章算进补齐起点
        if !localStore.hasChapter(bookKey: chapter.bookKey, chapterUrl: chapter.chapterUrl) {
            localStore.saveChapter(chapter)
        }

        let info = localStore.aheadCacheInfo(
            bookKey: chapter.bookKey,
            currentUrl: chapter.chapterUrl,
            firstNextUrl: chapter.nextCachedUrl,
            limit: target
        )

        if info.cachedAhead >= target || info.firstMissingUrl == nil {
            if forceToast {
                let msg = info.cachedAhead > 0 ? "后续 \(info.cachedAhead) 章已在本地缓存" : "已到缓存末章"
                prefetchStatus = msg
                showToast(msg)
            }
            return
        }

        guard let startUrl = info.firstMissingUrl else { return }
        let needed = max(1, target - info.cachedAhead)

        isPrefetching = true
        defer { isPrefetching = false }

        do {
            let batch = try await APIClient.shared.fetchChaptersBatch(
                baseURL: settings.normalizedBaseURL,
                startUrl: startUrl,
                count: needed,
                includeStart: true,
                sync: false
            )
            guard !Task.isCancelled else { return }
            if !batch.isEmpty {
                localStore.saveChapters(batch)
                let totalAhead = info.cachedAhead + batch.count
                let msg = "已预缓后续 \(totalAhead) 章"
                prefetchStatus = msg
                if forceToast {
                    showToast(msg)
                }
            } else if forceToast {
                let msg = "暂无更多可预缓章节"
                prefetchStatus = msg
                showToast(msg)
            }
        } catch {
            if forceToast {
                let msg = "补齐缓存失败：\(error.localizedDescription)"
                prefetchStatus = msg
                showToast(msg)
            }
        }
    }
}
