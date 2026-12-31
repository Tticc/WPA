import SwiftUI

struct MyReadingView: View {
    let books: [Book]
    let localProgressRatio: (Book) -> Double?
    let onOpen: (Book) -> Void
    let onToggleReadFinished: (Book) -> Void
    let onRefresh: () async -> Void

    @EnvironmentObject private var readingTracker: ReadingTimeTracker
    @State private var searchText: String = ""
    @State private var isSearchExpanded: Bool = false
    @FocusState private var isSearchFocused: Bool

    private var booksByKey: [String: Book] {
        Dictionary(books.map { ($0.bookKey, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var sections: [MyReadingYearSection] {
        let snapshots = books.map { book in
            readingTracker.snapshot(for: book, localProgressRatio: localProgressRatio(book))
        }
        return MyReadingLogic.groupByYear(
            snapshots: snapshots,
            pendingSessions: readingTracker.pendingSessions,
            query: searchText
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if isSearchExpanded {
                searchBar
            }

            ScrollView {
                if sections.isEmpty {
                    emptyStateView
                } else {
                    LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                        ForEach(sections) { section in
                            yearSectionView(section)
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.sm)
                    .padding(.bottom, AppTheme.Spacing.xxl)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background { SeaSaltBackgroundView() }
        .navigationTitle("我的阅读")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await onRefresh()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    toggleSearch()
                } label: {
                    Image(systemName: isSearchExpanded ? "xmark" : "magnifyingglass")
                }
                .accessibilityLabel(isSearchExpanded ? "收起搜索" : "搜索阅读记录")
            }
        }
        .task {
            await onRefresh()
        }
    }

    private var searchBar: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xxs + 2) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                TextField("搜索书名 / 作者", text: $searchText)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .frame(minHeight: AppTheme.ControlSize.regular)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
            )

            Button("取消") {
                collapseSearch()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.primaryText)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xs)
    }

    private func yearSectionView(_ section: MyReadingYearSection) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(section.title) (\(section.items.count))")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer(minLength: AppTheme.Spacing.xs)
                if section.totalReadSeconds > 0 {
                    Text("累计 \(MyReadingLogic.formatDurationInline(seconds: section.totalReadSeconds, spaced: true))")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xxs)

            LazyVStack(spacing: AppTheme.Spacing.sm) {
                ForEach(section.items) { item in
                    if let book = booksByKey[item.bookKey] {
                        Button {
                            onOpen(book)
                        } label: {
                            MyReadingCardRow(book: book, item: item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                onOpen(book)
                            } label: {
                                Label("继续阅读", systemImage: "book")
                            }
                            Button {
                                onToggleReadFinished(book)
                            } label: {
                                Label(
                                    book.isReadFinished ? "取消已读完标记" : "标记为已读完",
                                    systemImage: book.isReadFinished ? "arrow.uturn.backward.circle" : "checkmark.circle"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "book.closed" : "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(AppTheme.secondaryText)
            Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无阅读记录\n打开一本书开始阅读吧" : "未找到匹配的阅读记录")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppTheme.Spacing.xxxl)
    }

    private func toggleSearch() {
        if isSearchExpanded {
            collapseSearch()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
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
        withAnimation(.easeInOut(duration: 0.18)) {
            isSearchExpanded = false
        }
    }
}

private struct MyReadingCardRow: View {
    let book: Book
    let item: MyReadingBookItem

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs + 2) {
                primaryMetricView
                Text("《\(book.bookTitle)》")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText.opacity(0.85))
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            BookCoverView(
                book: book,
                cornerRadius: AppTheme.Radius.xs,
                showBadges: false
            )
            .frame(width: AppTheme.ControlSize.heroIcon + 2)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm + 2)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var primaryMetricView: some View {
        if item.isReadFinished {
            if item.effectiveReadSeconds >= 60 {
                let parts = MyReadingLogic.formatDurationParts(seconds: item.effectiveReadSeconds)
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.xxs) {
                    if parts.hours > 0 {
                        Text("\(parts.hours)")
                            .font(.title2.bold().monospacedDigit())
                            .foregroundStyle(AppTheme.primaryText)
                        Text("小时")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    if parts.minutes > 0 || parts.hours == 0 {
                        Text("\(parts.minutes)")
                            .font(.title2.bold().monospacedDigit())
                            .foregroundStyle(AppTheme.primaryText)
                        Text("分钟")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                    }
                }
            } else {
                Text("已读完")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.xxs) {
                Text("读到")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text("\(item.progressPercent)")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(AppTheme.primaryText)
                Text("%")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
            }
        }
    }
}
