import SwiftUI

private struct ReaderDestination: Identifiable, Hashable {
    let book: Book
    let chapterUrl: String
    var epubHref: String? = nil
    var epubFragment: String = ""
    var id: String { "\(book.bookKey)#\(epubHref ?? chapterUrl)#\(epubFragment)" }
}

private struct GroupRoute: Identifiable, Hashable {
    let tab: BookshelfTab
    let groupId: String
    let fallbackTitle: String
    var id: String { "\(tab.rawValue)::\(groupId)" }
}

struct BookshelfView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var epubStore: EpubLocalStore
    @EnvironmentObject private var speech: SpeechManager
    @EnvironmentObject private var notifier: NotificationManager

    @State private var books: [Book] = []
    @State private var selectedTab: BookshelfTab = .default
    @State private var searchText: String = ""
    @State private var isSearchExpanded: Bool = false
    @FocusState private var isSearchFocused: Bool
    @State private var isLoading: Bool = false
    @State private var isOnline: Bool = true
    @State private var toastMessage: String = ""
    @State private var activeDestination: ReaderDestination?
    @State private var activeGroup: GroupRoute?
    @State private var tocBook: Book?
    @State private var categoryBook: Book?
    @State private var bookToDelete: Book?
    @AppStorage("wpa_bookshelf_auto_classify") private var autoClassifyNewBooks: Bool = false
    @State private var isClassifying: Bool = false
    @ObservedObject var zlibService: ZLibraryWebService
    @State private var refreshID = UUID()

    private let gridColumns = [
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
    ]

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredBooks: [Book] {
        let q = trimmedSearchQuery
        guard !q.isEmpty else { return books }
        return books.filter {
            $0.bookTitle.localizedCaseInsensitiveContains(q) ||
            $0.chapterTitle.localizedCaseInsensitiveContains(q) ||
            $0.author.localizedCaseInsensitiveContains(q) ||
            $0.siteName.localizedCaseInsensitiveContains(q)
        }
    }

    private var offlineBookCount: Int {
        books.filter { isBookOfflineReady($0) }.count
    }

    private var unclassifiedBooks: [Book] {
        books.filter { $0.isUnclassified }
    }

    private var autoClassifiableBooks: [Book] {
        books.filter { $0.categorySource != "manual" }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isSearchExpanded {
                    BookshelfSearchBar(
                        searchText: $searchText,
                        isFocused: $isSearchFocused,
                        onSubmit: { triggerZLibrarySearch() },
                        onClear: {
                            searchText = ""
                            zlibService.resetSearch()
                        },
                        onCancel: { collapseSearch() }
                    )
                }

                // Keep BookshelfSearchBar outside the ScrollView/List conditional so
                // typing the first character never recreates the focused TextField.
                Group {
                    if trimmedSearchQuery.isEmpty {
                        bookshelfBrowseScrollView
                    } else {
                        searchResultsListView
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background { SeaSaltBackgroundView() }
            .navigationTitle("书架")
            .refreshable {
                await refreshBooks()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await refreshBooks() }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isOnline ? AppTheme.toggleTint : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(isOnline ? "在线" : "离线")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, AppTheme.Spacing.xxs)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .disabled(isLoading)
                    .accessibilityLabel(isOnline ? "Tailscale 在线，点击刷新" : "离线模式，点击重试")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        toggleSearch()
                    } label: {
                        Image(systemName: isSearchExpanded ? "xmark" : "magnifyingglass")
                    }
                    .accessibilityLabel(isSearchExpanded ? "收起搜索" : "搜索书架")

                    Button {
                        Task { await refreshBooks() }
                    } label: {
                        if isLoading || isClassifying {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("刷新书架")

                    Menu {
                        Button {
                            Task { await runAIClassify(targets: unclassifiedBooks, label: "未分类书籍") }
                        } label: {
                            Label(
                                unclassifiedBooks.isEmpty ? "AI 分类（无未分类）" : "AI 分类未分类书籍（\(unclassifiedBooks.count) 本）",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(isClassifying || unclassifiedBooks.isEmpty)

                        Toggle(isOn: $autoClassifyNewBooks) {
                            Label("新书导入后自动 AI 分类", systemImage: "wand.and.stars")
                        }

                        Divider()

                        Button {
                            Task { await runAIClassify(targets: autoClassifiableBooks, label: "非手动书籍") }
                        } label: {
                            Label("重分非手动书籍（保留手动）", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(isClassifying || autoClassifiableBooks.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("书架更多操作")
                }
            }
            .navigationDestination(item: $activeDestination) { dest in
                if dest.book.isEpub {
                    EpubReaderView(
                        book: dest.book,
                        initialHref: dest.epubHref,
                        initialFragment: dest.epubFragment
                    )
                } else {
                    ReaderView(book: dest.book, initialChapterUrl: dest.chapterUrl)
                }
            }
            .navigationDestination(item: $activeGroup) { route in
                let resolved = resolveGroup(for: route)
                BookshelfGroupDetailView(
                    title: resolved.title,
                    books: resolved.books,
                    onOpen: { openBookForReading($0) },
                    onShowTOC: { tocBook = $0 },
                    onDownload: { book in Task { await downloadBookOffline(book) } },
                    onTogglePin: { book in Task { await togglePin(book) } },
                    onEditCategory: { categoryBook = $0 },
                    onToggleReadFinished: { book in Task { await toggleReadFinished(book) } },
                    onDelete: { bookToDelete = $0 },
                    onAIClassify: { Task { await runAIClassify(targets: unclassifiedBooks, label: "未分类书籍") } },
                    isClassifying: isClassifying
                )
            }
            .onChange(of: activeDestination) { _, dest in
                notifier.isTabBarHidden = (dest != nil)
            }
            .sheet(item: $tocBook) { book in
                if book.isEpub {
                    EpubBookTOCSheet(book: book) { item in
                        activeDestination = ReaderDestination(
                            book: book,
                            chapterUrl: "",
                            epubHref: item.href,
                            epubFragment: item.fragment
                        )
                    }
                } else {
                    TOCView(book: book, currentChapterUrl: book.chapterUrl) { meta in
                        activeDestination = ReaderDestination(book: book, chapterUrl: meta.chapterUrl)
                    }
                }
            }
            .sheet(item: $categoryBook) { book in
                BookshelfCategorySheet(book: book) { newCat in
                    Task { await saveBookCategory(book, category: newCat) }
                }
            }
            .onChange(of: zlibService.agentImportID) { _, _ in
                Task { await refreshBooks() }
            }
            .onChange(of: notifier.returnToBookshelfToken) { _, token in
                if token != nil {
                    tocBook = nil
                    categoryBook = nil
                    activeGroup = nil
                    activeDestination = nil
                }
            }
            .confirmationDialog(
                "确认删除《\(bookToDelete?.bookTitle ?? "")》？",
                isPresented: Binding(
                    get: { bookToDelete != nil },
                    set: { if !$0 { bookToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("仅清理本机离线缓存") {
                    if let b = bookToDelete {
                        if b.isEpub {
                            epubStore.clearEpub(bookKey: b.bookKey)
                            BookshelfCoverCache.shared.invalidate(bookKey: b.bookKey)
                        } else {
                            localStore.clearBookLocalCache(bookKey: b.bookKey)
                        }
                        toastMessage = "已清理《\(b.bookTitle)》本机缓存"
                    }
                }
                Button("同时从 VPS 书架删除", role: .destructive) {
                    if let b = bookToDelete {
                        Task { await deleteFromServer(b) }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .task {
                if books.isEmpty {
                    let cached = localStore.loadBooksSnapshot()
                    if !cached.isEmpty {
                        books = cached
                        localStore.refreshCacheCounts(for: cached)
                        epubStore.refreshStats(for: cached)
                    }
                }
                await refreshBooks()
            }
        }
    }

    // MARK: - 常规浏览态（6 滑栏 + 3 列封面 / 三级叠层文件夹）

    private var bookshelfBrowseScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if !toastMessage.isEmpty {
                    BookshelfToastBanner(message: toastMessage)
                        .padding(.horizontal, AppTheme.Spacing.md)
                }

                if speech.isSpeaking {
                    BookshelfSpeechBanner(speech: speech)
                        .padding(.horizontal, AppTheme.Spacing.md)
                }

                BookshelfFilterBar(selectedTab: $selectedTab)

                if books.isEmpty && !isLoading {
                    BookshelfEmptyStateView()
                } else {
                    tabContentView
                        .padding(.horizontal, AppTheme.Spacing.md)

                    Text("\(books.count) 本书 · \(offlineBookCount) 本已离线")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, AppTheme.Spacing.md)
                }
            }
            .padding(.top, AppTheme.Spacing.xs)
            .padding(.bottom, AppTheme.Spacing.xxl)
        }
    }

    @ViewBuilder
    private var tabContentView: some View {
        switch selectedTab {
        case .default:
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(BookshelfGrouper.defaultBooks(books)) { book in
                    gridBookButton(book: book, subtitle: nil)
                }
            }

        case .updated:
            LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                ForEach(BookshelfGrouper.updatedSections(books)) { section in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)

                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                            ForEach(section.books) { book in
                                gridBookButton(book: book, subtitle: book.uploadOrPublishedText)
                            }
                        }
                    }
                }
            }

        case .progress, .title, .category, .wordCount:
            let groups = currentGroups(for: selectedTab)
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(groups) { group in
                    Button {
                        activeGroup = GroupRoute(
                            tab: selectedTab,
                            groupId: group.id,
                            fallbackTitle: group.title
                        )
                    } label: {
                        BookshelfFolderCard(group: group)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func gridBookButton(book: Book, subtitle: String?) -> some View {
        Button {
            openBookForReading(book)
        } label: {
            BookshelfGridBookCard(
                book: book,
                subtitle: subtitle,
                isOfflineReady: isBookOfflineReady(book),
                downloadText: localStore.downloadProgressByBook[book.bookKey]
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            BookshelfBookContextMenu(
                book: book,
                onOpen: { openBookForReading($0) },
                onShowTOC: { tocBook = $0 },
                onDownload: { b in Task { await downloadBookOffline(b) } },
                onTogglePin: { b in Task { await togglePin(b) } },
                onEditCategory: { categoryBook = $0 },
                onToggleReadFinished: { b in Task { await toggleReadFinished(b) } },
                onDelete: { bookToDelete = $0 }
            )
        }
    }

    // MARK: - 搜索态（保留 List 以完整复用 ZLibrarySearchSectionView）

    private var searchResultsListView: some View {
        List {
            if !toastMessage.isEmpty {
                Section {
                    Text(toastMessage)
                        .font(.caption)
                        .foregroundStyle(AppTheme.primaryText)
                }
                .listRowBackground(AppTheme.cardBackground)
            }

            Section("书架已有 (\(filteredBooks.count))") {
                if filteredBooks.isEmpty {
                    Text("当前书架暂无匹配书籍")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.vertical, AppTheme.Spacing.xxs + 2)
                        .listRowBackground(AppTheme.cardBackground)
                } else {
                    ForEach(filteredBooks) { book in
                        BookshelfSearchResultRow(book: book) {
                            openBookForReading(book)
                        }
                        .contextMenu { bookContextMenu(for: book) }
                        .listRowBackground(AppTheme.cardBackground)
                    }
                }
            }

            ZLibrarySearchSectionView(
                zlibService: zlibService,
                trimmedQuery: trimmedSearchQuery,
                isOnline: isOnline,
                existingBooks: books,
                onTriggerSearch: { triggerZLibrarySearch() },
                onDownload: { item in downloadZLibraryItem(item) },
                onOpenExistingBook: { book in openBookForReading(book) },
                onCopied: { message in toastMessage = message }
            )
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private func bookContextMenu(for book: Book) -> some View {
        BookshelfBookContextMenu(
            book: book,
            onOpen: { openBookForReading($0) },
            onShowTOC: { tocBook = $0 },
            onDownload: { b in Task { await downloadBookOffline(b) } },
            onTogglePin: { b in Task { await togglePin(b) } },
            onEditCategory: { categoryBook = $0 },
            onToggleReadFinished: { b in Task { await toggleReadFinished(b) } },
            onDelete: { bookToDelete = $0 }
        )
    }

    // MARK: - 分组辅助与动作

    private func currentGroups(for tab: BookshelfTab) -> [BookshelfGroup] {
        switch tab {
        case .progress:
            return BookshelfGrouper.progressGroups(books) { localProgressRatio(for: $0) }
        case .title:
            return BookshelfGrouper.titleGroups(books)
        case .category:
            return BookshelfGrouper.categoryGroups(books)
        case .wordCount:
            return BookshelfGrouper.wordCountGroups(books)
        case .default, .updated:
            return []
        }
    }

    private func resolveGroup(for route: GroupRoute) -> (title: String, books: [Book]) {
        if let hit = currentGroups(for: route.tab).first(where: { $0.id == route.groupId }) {
            return (hit.title, hit.books)
        }
        return (route.fallbackTitle, [])
    }

    private func localProgressRatio(for book: Book) -> Double? {
        guard book.isEpub, let prog = epubStore.loadProgress(bookKey: book.bookKey) else { return nil }
        let total = max(0, book.epubChapterCount > 0 ? book.epubChapterCount : book.cacheCount)
        guard total > 0 else { return prog.scrollRatio > 0 ? max(0.01, prog.scrollRatio) : nil }
        return min(max((Double(min(prog.spineIndex, total - 1)) + min(max(prog.scrollRatio, 0), 1)) / Double(total), 0.0), 0.999)
    }

    private func isBookOfflineReady(_ book: Book) -> Bool {
        BookshelfGrouper.isFullyOffline(
            book,
            localChapterCount: localStore.cachedCountByBook[book.bookKey] ?? 0,
            hasLocalEpub: epubStore.hasLocalEpub(bookKey: book.bookKey)
        )
    }

    private func toggleSearch() {
        if isSearchExpanded {
            collapseSearch()
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                isSearchExpanded = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isSearchFocused = true
            }
        }
    }

    private func collapseSearch() {
        isSearchFocused = false
        searchText = ""
        zlibService.resetSearch()
        withAnimation(.easeInOut(duration: 0.20)) {
            isSearchExpanded = false
        }
    }

    private func triggerZLibrarySearch() {
        isSearchFocused = false
        zlibService.search(query: trimmedSearchQuery, zLibraryBaseURL: settings.normalizedZLibraryURL)
    }

    private func downloadZLibraryItem(_ item: ZLibraryBookItem) {
        guard isOnline else {
            toastMessage = "当前 VPS 离线，请先连接 Tailscale 后再导入书籍"
            return
        }
        zlibService.downloadAndImport(
            item: item,
            zLibraryBaseURL: settings.normalizedZLibraryURL,
            serverBaseURL: settings.normalizedBaseURL
        ) { res in
            await refreshBooks()
            if res.bookFormat.lowercased() == "epub" {
                toastMessage = "已导入原版 EPUB《\(res.bookTitle)》（\(res.cacheCount) 章），本机已离线可读"
            } else {
                toastMessage = "已入库《\(res.bookTitle)》（\(res.cacheCount) 章），可长按离线缓存全本"
            }
            if autoClassifyNewBooks,
               let imported = books.first(where: { $0.bookKey == res.bookKey }),
               imported.isUnclassified {
                await runAIClassify(targets: [imported], label: "新导入书籍")
            }
        }
    }

    private func openBookForReading(_ book: Book) {
        if book.isEpub {
            activeDestination = ReaderDestination(book: book, chapterUrl: "")
            return
        }
        let localProg = localStore.loadLocalProgress(bookKey: book.bookKey)
        let targetUrl: String
        if let lp = localProg, localStore.hasChapter(bookKey: book.bookKey, chapterUrl: lp.chapterUrl) {
            targetUrl = lp.chapterUrl
        } else if !book.chapterUrl.isEmpty {
            targetUrl = book.chapterUrl
        } else {
            targetUrl = book.latestCachedUrl
        }
        activeDestination = ReaderDestination(book: book, chapterUrl: targetUrl)
    }

    private func refreshBooks() async {
        let id = UUID()
        refreshID = id
        isLoading = true
        defer { if refreshID == id { isLoading = false } }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let list = try await APIClient.shared.fetchBooks(baseURL: settings.normalizedBaseURL)
                guard refreshID == id else { return }
                books = list
                localStore.saveBooksSnapshot(list)
                localStore.refreshCacheCounts(for: list)
                epubStore.refreshStats(for: list)
                isOnline = true
                toastMessage = ""
                await localStore.flushPendingProgress(baseURL: settings.normalizedBaseURL)
                await epubStore.flushPendingProgress(baseURL: settings.normalizedBaseURL)
                return
            } catch {
                guard refreshID == id else { return }
                lastError = error
                if attempt == 0 && APIClient.isTransientNetworkError(error) {
                    let nsErr = error as NSError
                    DebugLogStore.log("BOOK", "刷新遇瞬时断连(\(nsErr.code))，1.2秒后自动重试一次")
                    try? await Task.sleep(for: .seconds(1.2))
                    continue
                }
                break
            }
        }
        isOnline = false
        if books.isEmpty, let lastError {
            toastMessage = "连接 VPS 失败（\(lastError.localizedDescription)）"
        }
    }

    private func downloadBookOffline(_ book: Book) async {
        if book.isEpub {
            do {
                let tempURL = try await APIClient.shared.downloadEpubFile(
                    baseURL: settings.normalizedBaseURL,
                    bookKey: book.bookKey
                )
                defer { try? FileManager.default.removeItem(at: tempURL) }
                try epubStore.saveImportedEpub(bookKey: book.bookKey, from: tempURL)
                BookshelfCoverCache.shared.invalidate(bookKey: book.bookKey)
                _ = try? await epubStore.ensureUnpacked(bookKey: book.bookKey)
                epubStore.refreshStats(for: books)
                toastMessage = "《\(book.bookTitle)》原版 EPUB 已离线保存到本机"
            } catch {
                toastMessage = "下载 EPUB 失败：\(error.localizedDescription)"
            }
            return
        }
        do {
            let count = try await localStore.downloadEntireBook(baseURL: settings.normalizedBaseURL, book: book)
            toastMessage = count > 0 ? "《\(book.bookTitle)》新增离线 \(count) 章（永久保留）" : "《\(book.bookTitle)》已全部在本机离线"
        } catch {
            toastMessage = "离线下载失败：\(error.localizedDescription)"
        }
    }

    private func runAIClassify(targets: [Book], label: String) async {
        guard !isClassifying else { return }
        guard !targets.isEmpty else {
            toastMessage = "当前没有需要分类的书籍"
            return
        }
        isClassifying = true
        toastMessage = "正在用 AI 分类 \(targets.count) 本\(label)…"
        defer { isClassifying = false }
        do {
            let summary = try await BookshelfAIClassifier.classifyBooks(
                targets,
                baseURL: settings.normalizedBaseURL
            )
            for updated in summary.updatedBooks {
                replaceBook(updated)
            }
            if summary.updatedCount > 0 {
                var msg = "AI 已分类 \(summary.updatedCount) 本"
                if summary.failedCount > 0 { msg += "，失败 \(summary.failedCount) 本" }
                if summary.skippedCount > 0 { msg += "，跳过 \(summary.skippedCount) 本" }
                toastMessage = msg
            } else {
                toastMessage = "AI 未识别出有效分类（跳过 \(summary.skippedCount) 本）"
            }
        } catch {
            toastMessage = "AI 分类失败：\(error.localizedDescription)"
        }
    }

    private func saveBookCategory(_ book: Book, category: String) async {
        do {
            if let updated = try await APIClient.shared.updateBookMeta(
                baseURL: settings.normalizedBaseURL,
                bookKey: book.bookKey,
                category: category
            ) {
                replaceBook(updated)
                toastMessage = category.isEmpty ? "已恢复自动识别分类" : "已将《\(book.bookTitle)》归入「\(category)」"
            }
        } catch {
            toastMessage = "修改分类失败：\(error.localizedDescription)"
        }
    }

    private func toggleReadFinished(_ book: Book) async {
        let nextValue = !book.isReadFinished
        do {
            if let updated = try await APIClient.shared.updateBookMeta(
                baseURL: settings.normalizedBaseURL,
                bookKey: book.bookKey,
                readFinished: nextValue
            ) {
                replaceBook(updated)
                toastMessage = nextValue ? "已标记《\(book.bookTitle)》为已读完" : "已取消已读完标记"
            }
        } catch {
            toastMessage = "更新状态失败：\(error.localizedDescription)"
        }
    }

    private func replaceBook(_ updated: Book) {
        if let idx = books.firstIndex(where: { $0.bookKey == updated.bookKey }) {
            books[idx] = updated
            localStore.saveBooksSnapshot(books)
        }
    }

    private func togglePin(_ book: Book) async {
        do {
            try await APIClient.shared.togglePin(baseURL: settings.normalizedBaseURL, bookKey: book.bookKey)
            await refreshBooks()
        } catch {
            toastMessage = "置顶操作失败：\(error.localizedDescription)"
        }
    }

    private func deleteFromServer(_ book: Book) async {
        do {
            try await APIClient.shared.deleteBook(baseURL: settings.normalizedBaseURL, bookKey: book.bookKey)
            localStore.clearBookLocalCache(bookKey: book.bookKey)
            epubStore.clearEpub(bookKey: book.bookKey)
            BookshelfCoverCache.shared.invalidate(bookKey: book.bookKey)
            await refreshBooks()
            toastMessage = "已删除《\(book.bookTitle)》"
        } catch {
            toastMessage = "删除失败：\(error.localizedDescription)"
        }
    }
}
