import SwiftUI

struct BookshelfGroupDetailView: View {
    let title: String
    let books: [Book]
    let onOpen: (Book) -> Void
    let onShowTOC: (Book) -> Void
    let onDownload: (Book) -> Void
    let onTogglePin: (Book) -> Void
    let onEditCategory: (Book) -> Void
    let onToggleReadFinished: (Book) -> Void
    let onDelete: (Book) -> Void
    var onAIClassify: (() -> Void)? = nil
    var isClassifying: Bool = false

    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var epubStore: EpubLocalStore

    private let columns = [
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if title == BookshelfGrouper.unclassifiedCategory, !books.isEmpty, let onAIClassify {
                    Button(action: onAIClassify) {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            if isClassifying {
                                ProgressView().scaleEffect(0.85)
                            } else {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(AppTheme.positiveText)
                            }
                            Text(isClassifying ? "AI 分类中…" : "AI 补全分类（\(books.count) 本）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                            Spacer()
                        }
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .frame(minHeight: AppTheme.ControlSize.regular)
                        .background(AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                .stroke(AppTheme.softPillBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isClassifying)
                    .padding(.horizontal, AppTheme.Spacing.md)
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(books) { book in
                    let isOffline = BookshelfGrouper.isFullyOffline(
                        book,
                        localChapterCount: localStore.cachedCountByBook[book.bookKey] ?? 0,
                        hasLocalEpub: epubStore.hasLocalEpub(bookKey: book.bookKey)
                    )
                    Button {
                        onOpen(book)
                    } label: {
                        BookshelfGridBookCard(
                            book: book,
                            subtitle: subtitle(for: book),
                            isOfflineReady: isOffline,
                            downloadText: localStore.downloadProgressByBook[book.bookKey]
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        BookshelfBookContextMenu(
                            book: book,
                            onOpen: onOpen,
                            onShowTOC: onShowTOC,
                            onDownload: onDownload,
                            onTogglePin: onTogglePin,
                            onEditCategory: onEditCategory,
                            onToggleReadFinished: onToggleReadFinished,
                            onDelete: onDelete
                        )
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            }
            .padding(.top, AppTheme.Spacing.sm)
            .padding(.bottom, AppTheme.Spacing.xxl)
        }
        .background { SeaSaltBackgroundView() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func subtitle(for book: Book) -> String {
        if book.isReadFinished { return "已读完" }
        if !book.author.isEmpty { return book.author }
        return book.effectiveWordCount > 0 ? book.formattedWords : book.relativeUpdatedText
    }
}

struct BookshelfBookContextMenu: View {
    let book: Book
    let onOpen: (Book) -> Void
    let onShowTOC: (Book) -> Void
    let onDownload: (Book) -> Void
    let onTogglePin: (Book) -> Void
    let onEditCategory: (Book) -> Void
    let onToggleReadFinished: (Book) -> Void
    let onDelete: (Book) -> Void

    var body: some View {
        Button {
            onOpen(book)
        } label: {
            Label("继续阅读", systemImage: "book")
        }
        Button {
            onShowTOC(book)
        } label: {
            Label("查看目录", systemImage: "list.bullet")
        }
        Button {
            onDownload(book)
        } label: {
            Label(book.isEpub ? "离线下载 EPUB" : "离线下载全部章节", systemImage: "arrow.down.circle")
        }
        Divider()
        Button {
            onEditCategory(book)
        } label: {
            Label("修改分类（\(book.effectiveCategory)）", systemImage: "folder")
        }
        Button {
            onToggleReadFinished(book)
        } label: {
            Label(book.isReadFinished ? "取消已读完标记" : "标记为已读完", systemImage: book.isReadFinished ? "arrow.uturn.backward.circle" : "checkmark.circle")
        }
        Button {
            onTogglePin(book)
        } label: {
            Label(book.isPinned ? "取消置顶" : "置顶本书", systemImage: book.isPinned ? "pin.slash" : "pin")
        }
        Divider()
        Button(role: .destructive) {
            onDelete(book)
        } label: {
            Label("删除 / 清理缓存", systemImage: "trash")
        }
    }
}
