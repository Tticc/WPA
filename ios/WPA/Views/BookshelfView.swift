import SwiftUI

private struct ReaderDestination: Identifiable, Hashable {
    let book: Book
    let chapterUrl: String
    var epubHref: String? = nil
    var epubFragment: String = ""
    var id: String { "\(book.bookKey)#\(epubHref ?? chapterUrl)#\(epubFragment)" }
}

struct BookshelfView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var epubStore: EpubLocalStore
    @EnvironmentObject private var speech: SpeechManager
    @EnvironmentObject private var notifier: NotificationManager

    @State private var books: [Book] = []
    @State private var searchText: String = ""
    @State private var isSearchExpanded: Bool = false
    @FocusState private var isSearchFocused: Bool
    @State private var isLoading: Bool = false
    @State private var isOnline: Bool = true
    @State private var toastMessage: String = ""
    @State private var activeDestination: ReaderDestination?
    @State private var tocBook: Book?
    @State private var bookToDelete: Book?
    @ObservedObject var zlibService: ZLibraryWebService
    @State private var refreshID = UUID()

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredBooks: [Book] {
        let q = trimmedSearchQuery
        guard !q.isEmpty else { return books }
        return books.filter {
            $0.bookTitle.localizedCaseInsensitiveContains(q) ||
            $0.chapterTitle.localizedCaseInsensitiveContains(q) ||
            $0.siteName.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !toastMessage.isEmpty {
                    Section {
                        Text(toastMessage)
                            .font(.caption)
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                if speech.isSpeaking {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "headphones.circle.fill")
                                .font(.title2)
                                .foregroundStyle(AppTheme.toggleTint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(speech.activeBookTitle)
                                    .font(.caption.weight(.semibold))
                                Text(speech.activeChapterTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                speech.isPaused ? speech.resume() : speech.pause()
                            } label: {
                                Image(systemName: speech.isPaused ? "play.fill" : "pause.fill")
                            }
                            .buttonStyle(.bordered)
                            Button {
                                speech.stop()
                            } label: {
                                Image(systemName: "stop.fill")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                if trimmedSearchQuery.isEmpty {
                    if filteredBooks.isEmpty && !isLoading {
                        VStack(spacing: 12) {
                            Image(systemName: "books.vertical")
                                .font(.largeTitle)
                                .foregroundStyle(AppTheme.secondaryText)
                            Text(books.isEmpty ? "书架暂无书籍\n请先在 iPhone Safari 用净读脚本存书到 VPS" : "没有匹配的书籍")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryText)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    ForEach(filteredBooks) { book in
                        bookCardRow(book: book)
                            .listRowBackground(AppTheme.cardBackground)
                    }
                } else {
                    Section("书架已有 (\(filteredBooks.count))") {
                        if filteredBooks.isEmpty {
                            Text("当前书架暂无匹配书籍")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryText)
                                .padding(.vertical, 6)
                                .listRowBackground(AppTheme.cardBackground)
                        } else {
                            ForEach(filteredBooks) { book in
                                bookCardRow(book: book)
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
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { SeaSaltBackgroundView() }
            .navigationTitle("小说书架")
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                if isSearchExpanded {
                    topSearchBar
                }
            }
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
                        .padding(.horizontal, 4)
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
                        if isLoading {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("刷新书架")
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
            .onChange(of: zlibService.agentImportID) { _, _ in
                Task { await refreshBooks() }
            }
            .onChange(of: notifier.returnToBookshelfToken) { _, token in
                if token != nil {
                    tocBook = nil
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
                // 0ms 启动：先读本地快照，同时后台拉 VPS 更新与同步进度队列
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

    @ViewBuilder
    private func bookCardRow(book: Book) -> some View {
        let localCount = localStore.cachedCountByBook[book.bookKey] ?? 0
        let dlText = localStore.downloadProgressByBook[book.bookKey]
        let localProg = localStore.loadLocalProgress(bookKey: book.bookKey)
        let epubLocalReady = book.isEpub && epubStore.hasLocalEpub(bookKey: book.bookKey)
        let epubProg = book.isEpub ? epubStore.loadProgress(bookKey: book.bookKey) : nil

        VStack(alignment: .leading, spacing: 8) {
            Text(book.bookTitle)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .center, spacing: 6) {
                if book.isPinned {
                    Text("置顶")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.softPillBackground)
                        .foregroundStyle(AppTheme.primaryText)
                        .overlay(Capsule().stroke(AppTheme.softPillBorder, lineWidth: 1))
                        .clipShape(Capsule())
                        .fixedSize()
                }
                if book.isEpub {
                    Text("EPUB")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.softPillBackground)
                        .foregroundStyle(AppTheme.positiveText)
                        .overlay(Capsule().stroke(AppTheme.softPillBorder, lineWidth: 1))
                        .clipShape(Capsule())
                        .fixedSize()
                }
                if book.isFinished && !book.isEpub {
                    Text("已完结")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.lemonBadgeBackground)
                        .foregroundStyle(AppTheme.badgeText)
                        .clipShape(Capsule())
                        .fixedSize()
                }
                Text(book.isEpub
                     ? (epubProg?.chapterTitle.isEmpty == false ? epubProg!.chapterTitle : (book.chapterTitle.isEmpty ? "尚未阅读" : book.chapterTitle))
                     : (localProg?.chapterTitle ?? (book.chapterTitle.isEmpty ? "尚未阅读" : book.chapterTitle)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(book.relativeUpdatedText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    if !book.siteName.isEmpty {
                        Text(book.siteName)
                        Text("·")
                    }
                    Text("\(book.cacheCount) 章")
                    Text("·")
                    Text(book.isEpub
                         ? (book.formattedEpubSize.isEmpty ? "原版" : book.formattedEpubSize)
                         : book.formattedWords)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)

                Spacer(minLength: 8)

                Text(book.isEpub ? (epubLocalReady ? "本机已离线" : "未下载本机") : "本机 \(localCount) 章")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle((book.isEpub ? epubLocalReady : localCount > 0) ? AppTheme.badgeText : AppTheme.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((book.isEpub ? epubLocalReady : localCount > 0) ? AppTheme.lemonBadgeBackground : AppTheme.unselectedFill)
                    .clipShape(Capsule())
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.caption)
            .foregroundStyle(AppTheme.secondaryText)

            if let dlText {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.75)
                    Text(dlText)
                        .font(.caption)
                        .foregroundStyle(AppTheme.positiveText)
                }
            }

            HStack(spacing: 8) {
                Button {
                    openBookForReading(book)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "book.fill")
                        Text("离线续读")
                    }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(AppTheme.softPillBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(AppTheme.softPillBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    tocBook = book
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录")
                    }
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(AppTheme.unselectedFill)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    Task { await downloadBookOffline(book) }
                } label: {
                    let isAllCached = book.isEpub ? epubLocalReady : (localCount >= book.cacheCount && book.cacheCount > 0)
                    HStack(spacing: 4) {
                        Image(systemName: isAllCached ? "checkmark.circle.fill" : "arrow.down.circle")
                        Text(book.isEpub ? (isAllCached ? "已离线" : "下载") : (isAllCached ? "已全本" : "全本"))
                    }
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(isAllCached ? AppTheme.positiveText : AppTheme.secondaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(isAllCached ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(book.isEpub ? epubLocalReady : (dlText != nil || book.cacheCount == 0))
            }
        }
        .padding(.vertical, 6)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                bookToDelete = book
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                Task { await togglePin(book) }
            } label: {
                Label(book.isPinned ? "取消置顶" : "置顶", systemImage: book.isPinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                openBookForReading(book)
            } label: {
                Label("继续阅读", systemImage: "book")
            }
            Button {
                tocBook = book
            } label: {
                Label("查看目录", systemImage: "list.bullet")
            }
            Button {
                Task { await downloadBookOffline(book) }
            } label: {
                Label("离线下载全部已囤章节", systemImage: "arrow.down.circle")
            }
            Button {
                Task { await togglePin(book) }
            } label: {
                Label(book.isPinned ? "取消置顶" : "置顶本书", systemImage: book.isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(role: .destructive) {
                bookToDelete = book
            } label: {
                Label("删除 / 清理缓存", systemImage: "trash")
            }
        }
    }

    private var topSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                TextField("搜索书名 / 章节 / 来源", text: $searchText)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .onSubmit {
                        triggerZLibrarySearch()
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        zlibService.resetSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
            )

            Button("取消") {
                collapseSearch()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.positiveText)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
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
                toastMessage = "已入库《\(res.bookTitle)》（\(res.cacheCount) 章），可点击「全本」按需离线缓存"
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
                epubStore.refreshStats(for: list)
                isOnline = true
                toastMessage = ""
                await localStore.flushPendingProgress(baseURL: settings.normalizedBaseURL)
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
            await refreshBooks()
            toastMessage = "已删除《\(book.bookTitle)》"
        } catch {
            toastMessage = "删除失败：\(error.localizedDescription)"
        }
    }
}
