import SwiftUI
import WebKit

struct EpubReaderView: View {
    let book: Book
    var initialHref: String? = nil
    var initialFragment: String = ""

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var epubStore: EpubLocalStore

    @State private var meta: EpubMeta?
    @State private var unpackedRoot: URL?
    @State private var currentSpineIndex: Int = 0
    @State private var currentScrollRatio: Double = 0
    @State private var pendingFragment: String = ""
    @State private var pendingRestoreRatio: Double = 0

    @State private var isLoading: Bool = true
    @State private var statusText: String = "正在准备书籍…"
    @State private var errorMessage: String = ""
    @State private var showBars: Bool = true
    @State private var showTOC: Bool = false
    @State private var showSettings: Bool = false
    @State private var previewImageURL: URL?
    @State private var scrollForwardToken: Int = 0
    @State private var userInteracted: Bool = false
    @State private var convertToSimplified: Bool = false

    @State private var syncTask: Task<Void, Never>?

    private func displayText(_ text: String) -> String {
        convertToSimplified ? ChineseScriptConverter.shared.convert(text) : text
    }

    private var theme: ReaderTheme { settings.theme }
    private var currentSpine: EpubSpineItem? {
        guard let meta, currentSpineIndex >= 0, currentSpineIndex < meta.spine.count else { return nil }
        return meta.spine[currentSpineIndex]
    }
    private var styleConfig: EpubStyleConfig {
        EpubStyleConfig.make(
            theme: theme,
            fontSize: settings.fontSize,
            lineSpacing: settings.lineSpacing / 12.0 + 1.35,
            horizontalPadding: settings.horizontalPadding
        )
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            if isLoading {
                VStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView()
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryTextColor)
                }
            } else if !errorMessage.isEmpty {
                VStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(theme.textColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, AppTheme.Spacing.xl)
                    Button("重试") {
                        Task { await prepareAndOpen() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .frame(height: AppTheme.ControlSize.regular)
                    .background(AppTheme.softPillBackground)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
                }
            } else if let unpackedRoot, let spine = currentSpine {
                EpubWebView(
                    unpackedRoot: unpackedRoot,
                    bookHash: epubStore.bookHash(for: book.bookKey),
                    chapterHref: spine.href,
                    style: styleConfig,
                    initialRatio: pendingRestoreRatio,
                    initialFragment: pendingFragment,
                    hasPrev: currentSpineIndex > 0,
                    hasNext: meta.map { currentSpineIndex < $0.spine.count - 1 } ?? false,
                    convertToSimplified: convertToSimplified,
                    scrollForwardToken: scrollForwardToken,
                    onTap: { ratioY in
                        ReadingTimeTracker.shared.noteActivity()
                        handleReaderTap(ratioY: ratioY)
                    },
                    onProgress: { ratio in
                        userInteracted = true
                        currentScrollRatio = ratio
                        ReadingTimeTracker.shared.noteActivity()
                        scheduleProgressSave()
                    },
                    onImageTap: { url in
                        ReadingTimeTracker.shared.noteActivity()
                        previewImageURL = url
                    },
                    onLinkTap: { targetURL in
                        ReadingTimeTracker.shared.noteActivity()
                        handleInternalLink(targetURL)
                    },
                    onNav: { action in
                        ReadingTimeTracker.shared.noteActivity()
                        switch action {
                        case "prev":
                            moveChapter(delta: -1)
                        case "next":
                            moveChapter(delta: 1)
                        case "toc":
                            showTOC = true
                        default:
                            break
                        }
                    }
                )
                .ignoresSafeArea(edges: .bottom)
            }

            if showBars && !isLoading && errorMessage.isEmpty {
                VStack {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(theme.colorScheme)
        .task {
            await prepareAndOpen()
        }
        .onDisappear {
            flushProgressNow()
            ReadingTimeTracker.shared.endReading(bookKey: book.bookKey, source: .iosEpub)
        }
        .sheet(isPresented: $showTOC) {
            if let meta {
                EpubTOCView(
                    bookTitle: book.bookTitle,
                    toc: meta.toc,
                    currentHref: currentSpine?.href ?? "",
                    convertToSimplified: convertToSimplified
                ) { item in
                    jumpTo(href: item.href, fragment: item.fragment)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .presentationDetents([.height(440), .large])
        }
        .fullScreenCover(isPresented: Binding(
            get: { previewImageURL != nil },
            set: { if !$0 { previewImageURL = nil } }
        )) {
            if let url = previewImageURL, let unpackedRoot {
                EpubImagePreviewSheet(
                    imageURL: url,
                    unpackedRoot: unpackedRoot,
                    bookHash: epubStore.bookHash(for: book.bookKey)
                )
            }
        }
    }

    // MARK: - 顶部 / 底部工具栏

    private var topBar: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                flushProgressNow()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundStyle(theme.textColor)
                    .frame(width: AppTheme.ControlSize.regular, height: AppTheme.ControlSize.regular)
            }
            .accessibilityLabel("返回书架")

            VStack(alignment: .leading, spacing: 2) {
                Text(displayText(currentSpine?.title ?? book.bookTitle))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textColor)
                    .lineLimit(1)
                if let meta {
                    Text("\(displayText(book.bookTitle)) · \(currentSpineIndex + 1)/\(meta.spine.count)")
                        .font(.caption2)
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text("EPUB")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.secondaryTextColor)
                .padding(.horizontal, AppTheme.Spacing.xs)
                .padding(.vertical, AppTheme.Spacing.xxs)
                .background(theme.textColor.opacity(0.08))
                .clipShape(Capsule())
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs)
        .background(theme.barBackgroundColor)
        .overlay(alignment: .bottom) {
            Divider().overlay(theme.secondaryTextColor.opacity(0.18))
        }
    }

    private var bottomBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button {
                moveChapter(delta: -1)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                    Text("上一章").font(.caption2)
                }
                .foregroundStyle(currentSpineIndex > 0 ? theme.textColor : theme.secondaryTextColor.opacity(0.4))
                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget)
            }
            .disabled(currentSpineIndex <= 0)

            Button {
                showTOC = true
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "list.bullet")
                    Text("目录").font(.caption2)
                }
                .foregroundStyle(theme.textColor)
                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget)
            }

            Button {
                showSettings = true
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "gearshape")
                    Text("设置").font(.caption2)
                }
                .foregroundStyle(theme.textColor)
                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget)
            }

            Button {
                moveChapter(delta: 1)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.right")
                    Text("下一章").font(.caption2)
                }
                .foregroundStyle((meta.map { currentSpineIndex < $0.spine.count - 1 } ?? false) ? theme.textColor : theme.secondaryTextColor.opacity(0.4))
                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget)
            }
            .disabled(!(meta.map { currentSpineIndex < $0.spine.count - 1 } ?? false))
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.top, AppTheme.Spacing.xs)
        .padding(.bottom, AppTheme.Spacing.xs)
        .background(theme.barBackgroundColor)
        .overlay(alignment: .top) {
            Divider().overlay(theme.secondaryTextColor.opacity(0.18))
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            List {
                Section("护眼主题") {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ForEach(ReaderTheme.allCases) { item in
                            Button {
                                settings.themeRaw = item.rawValue
                            } label: {
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.textColor)
                                    .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.compact)
                                    .background(item.backgroundColor)
                                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                            .stroke(theme == item ? AppTheme.readerAccent : Color.gray.opacity(0.3), lineWidth: theme == item ? 2 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, AppTheme.Spacing.xxs)
                }

                Section("字体与排版") {
                    HStack {
                        Text("字号")
                        Spacer()
                        Text("\(Int(settings.fontSize))px")
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Slider(value: $settings.fontSize, in: 14...30, step: 1)

                    HStack {
                        Text("页边距")
                        Spacer()
                        Text("\(Int(settings.horizontalPadding))px")
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Slider(value: $settings.horizontalPadding, in: 12...36, step: 2)

                    Toggle("点击下半屏向下翻页", isOn: $settings.tapToPage)
                }

                Section {
                    Toggle("繁体转简体", isOn: Binding(
                        get: { convertToSimplified },
                        set: { toggleTraditionalToSimplified($0) }
                    ))
                } header: {
                    Text("繁简转换")
                } footer: {
                    Text("按本书记忆（OpenCC t2s），仅转换显示文字，不修改原书；自动回退系统简体字体以防缺字。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .navigationTitle("EPUB 排版设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showSettings = false }
                }
            }
        }
    }

    // MARK: - 加载与导航

    private func prepareAndOpen() async {
        errorMessage = ""
        do {
            if !epubStore.hasLocalEpub(bookKey: book.bookKey) {
                isLoading = true
                statusText = "正在从 VPS 下载 EPUB…"
                let tempURL = try await APIClient.shared.downloadEpubFile(
                    baseURL: settings.normalizedBaseURL,
                    bookKey: book.bookKey
                )
                defer { try? FileManager.default.removeItem(at: tempURL) }
                try epubStore.saveImportedEpub(bookKey: book.bookKey, from: tempURL)
            }

            let unpacked: URL
            if epubStore.hasUnpackedReady(bookKey: book.bookKey) {
                unpacked = epubStore.unpackedDirURL(for: book.bookKey)
            } else {
                isLoading = true
                statusText = "正在解包章节资源…"
                unpacked = try await epubStore.ensureUnpacked(bookKey: book.bookKey)
            }

            var loadedMeta = epubStore.loadMeta(bookKey: book.bookKey)
            if loadedMeta == nil {
                isLoading = true
                statusText = "正在读取目录…"
                let remoteMeta = try await APIClient.shared.fetchEpubMeta(
                    baseURL: settings.normalizedBaseURL,
                    bookKey: book.bookKey
                )
                epubStore.saveMeta(remoteMeta, bookKey: book.bookKey)
                loadedMeta = remoteMeta
            }
            guard let finalMeta = loadedMeta, !finalMeta.spine.isEmpty else {
                throw EpubZipError.invalidArchive("目录为空")
            }

            let localProg = epubStore.loadProgress(bookKey: book.bookKey)
            self.convertToSimplified = epubStore.isTraditionalToSimplifiedEnabled(bookKey: book.bookKey)
            self.meta = finalMeta
            self.unpackedRoot = unpacked
            applyInitialPosition(meta: finalMeta, progress: localProg)
            isLoading = false
            ReadingTimeTracker.shared.beginReading(bookKey: book.bookKey, source: .iosEpub)

            // 后台静默核对云端进度，不阻塞本地秒开
            let baseURL = settings.normalizedBaseURL
            let bookKey = book.bookKey
            let hasExplicitTarget = !(initialHref ?? "").isEmpty
            Task {
                guard let remoteProg = try? await APIClient.shared.fetchEpubProgress(
                    baseURL: baseURL,
                    bookKey: bookKey
                ) else { return }
                let localUpdated = localProg?.updatedAt ?? 0
                if remoteProg.updatedAt > localUpdated {
                    epubStore.saveProgress(remoteProg)
                    if !userInteracted && !hasExplicitTarget && remoteProg.spineIndex < finalMeta.spine.count {
                        currentSpineIndex = remoteProg.spineIndex
                        pendingFragment = ""
                        pendingRestoreRatio = remoteProg.scrollRatio
                        currentScrollRatio = remoteProg.scrollRatio
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func applyInitialPosition(meta: EpubMeta, progress: EpubProgress?) {
        if let href = initialHref, !href.isEmpty,
           let idx = meta.spine.firstIndex(where: { $0.href == href }) {
            currentSpineIndex = idx
            pendingFragment = initialFragment
            pendingRestoreRatio = 0
            currentScrollRatio = 0
        } else if let progress, progress.spineIndex < meta.spine.count {
            currentSpineIndex = progress.spineIndex
            pendingFragment = ""
            pendingRestoreRatio = progress.scrollRatio
            currentScrollRatio = progress.scrollRatio
        } else {
            currentSpineIndex = 0
            pendingFragment = ""
            pendingRestoreRatio = 0
            currentScrollRatio = 0
        }
    }

    private func toggleTraditionalToSimplified(_ enabled: Bool) {
        guard enabled != convertToSimplified else { return }
        pendingFragment = ""
        pendingRestoreRatio = currentScrollRatio
        epubStore.setTraditionalToSimplified(enabled, bookKey: book.bookKey)
        convertToSimplified = enabled
    }

    private func handleReaderTap(ratioY: Double) {
        if showBars {
            withAnimation(.easeInOut(duration: 0.18)) {
                showBars = false
            }
            return
        }
        if !settings.tapToPage || ratioY < 0.40 {
            withAnimation(.easeInOut(duration: 0.18)) {
                showBars = true
            }
            return
        }
        userInteracted = true
        scrollForwardToken &+= 1
    }

    private func moveChapter(delta: Int) {
        guard let meta else { return }
        let next = currentSpineIndex + delta
        guard next >= 0 && next < meta.spine.count else { return }
        userInteracted = true
        pendingFragment = ""
        pendingRestoreRatio = 0
        currentScrollRatio = 0
        currentSpineIndex = next
        flushProgressNow()
    }

    private func jumpTo(href: String, fragment: String) {
        guard let meta else { return }
        if let idx = meta.spine.firstIndex(where: { $0.href == href }) {
            userInteracted = true
            pendingFragment = fragment
            pendingRestoreRatio = 0
            currentScrollRatio = 0
            currentSpineIndex = idx
            flushProgressNow()
        }
    }

    private func handleInternalLink(_ url: URL) {
        guard let meta else { return }
        let hash = epubStore.bookHash(for: book.bookKey)
        if url.scheme?.lowercased() == EpubSchemeHandler.scheme, url.host?.lowercased() == "local" {
            let prefix = hash + "/"
            let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if raw.hasPrefix(prefix) {
                let rel = String(raw.dropFirst(prefix.count))
                let frag = url.fragment ?? ""
                if let idx = meta.spine.firstIndex(where: { $0.href == rel || $0.href.lowercased() == rel.lowercased() }) {
                    userInteracted = true
                    pendingFragment = frag
                    pendingRestoreRatio = 0
                    currentScrollRatio = 0
                    currentSpineIndex = idx
                    flushProgressNow()
                    return
                }
            }
        }
    }

    private func scheduleProgressSave() {
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            flushProgressNow()
        }
    }

    private func flushProgressNow() {
        guard let spine = currentSpine else { return }
        let prog = EpubProgress(
            bookKey: book.bookKey,
            spineIndex: currentSpineIndex,
            chapterHref: spine.href,
            chapterTitle: spine.title,
            scrollRatio: currentScrollRatio
        )
        epubStore.saveProgress(prog)
        let baseURL = settings.normalizedBaseURL
        Task {
            do {
                try await APIClient.shared.syncEpubProgress(baseURL: baseURL, progress: prog)
            } catch {
                epubStore.queuePendingProgress(prog)
            }
        }
    }
}

// MARK: - WKWebView 宿主

private struct EpubWebView: UIViewRepresentable {
    let unpackedRoot: URL
    let bookHash: String
    let chapterHref: String
    let style: EpubStyleConfig
    let initialRatio: Double
    let initialFragment: String
    let hasPrev: Bool
    let hasNext: Bool
    let convertToSimplified: Bool
    let scrollForwardToken: Int
    let onTap: (Double) -> Void
    let onProgress: (Double) -> Void
    let onImageTap: (URL) -> Void
    let onLinkTap: (URL) -> Void
    let onNav: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "wpaEpub")
        let handler = EpubSchemeHandler(
            unpackedRoot: unpackedRoot,
            bookHash: bookHash,
            styleProvider: { context.coordinator.parent.style },
            initialScrollProvider: {
                (context.coordinator.parent.initialRatio, context.coordinator.parent.initialFragment)
            },
            navStateProvider: {
                (context.coordinator.parent.hasPrev, context.coordinator.parent.hasNext)
            },
            convertProvider: {
                context.coordinator.parent.convertToSimplified
            }
        )
        config.setURLSchemeHandler(handler, forURLScheme: EpubSchemeHandler.scheme)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        context.coordinator.schemeHandler = handler
        context.coordinator.loadedHref = chapterHref
        if let url = EpubSchemeHandler.chapterURL(bookHash: bookHash, href: chapterHref) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedHref != chapterHref || context.coordinator.loadedConvertToSimplified != convertToSimplified {
            context.coordinator.loadedHref = chapterHref
            context.coordinator.loadedConvertToSimplified = convertToSimplified
            context.coordinator.lastStyle = style
            if let url = EpubSchemeHandler.chapterURL(bookHash: bookHash, href: chapterHref) {
                webView.load(URLRequest(url: url))
            }
        } else if context.coordinator.lastStyle != style {
            context.coordinator.lastStyle = style
            webView.evaluateJavaScript("window.__wpaApplyStyle && window.__wpaApplyStyle(\(style.cssVariablesJSArgument));")
        }
        if context.coordinator.lastScrollToken != scrollForwardToken {
            context.coordinator.lastScrollToken = scrollForwardToken
            webView.evaluateJavaScript("window.__wpaScrollPageForward && window.__wpaScrollPageForward();")
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "wpaEpub")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: EpubWebView
        var schemeHandler: EpubSchemeHandler?
        var loadedHref: String = ""
        var loadedConvertToSimplified: Bool
        var lastStyle: EpubStyleConfig?
        var lastScrollToken: Int

        init(parent: EpubWebView) {
            self.parent = parent
            self.loadedConvertToSimplified = parent.convertToSimplified
            self.lastStyle = parent.style
            self.lastScrollToken = parent.scrollForwardToken
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "wpaEpub", let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "tap":
                let ratioY = (body["ratioY"] as? NSNumber)?.doubleValue ?? 0.5
                parent.onTap(ratioY)
            case "progress":
                if let ratio = (body["ratio"] as? NSNumber)?.doubleValue {
                    parent.onProgress(ratio)
                }
            case "image":
                if let src = body["src"] as? String, let url = URL(string: src) {
                    parent.onImageTap(url)
                }
            case "link":
                if let href = body["href"] as? String, let url = URL(string: href) {
                    parent.onLinkTap(url)
                }
            case "nav":
                if let action = body["action"] as? String {
                    parent.onNav(action)
                }
            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if url.scheme?.lowercased() == EpubSchemeHandler.scheme {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}

