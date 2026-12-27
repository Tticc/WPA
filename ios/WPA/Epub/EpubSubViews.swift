import SwiftUI

// MARK: - EPUB 多级目录抽屉

struct EpubBookTOCSheet: View {
    let book: Book
    let onSelect: (EpubTOCItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var epubStore: EpubLocalStore
    @State private var toc: [EpubTOCItem] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String = ""

    var body: some View {
        let currentHref = epubStore.loadProgress(bookKey: book.bookKey)?.chapterHref ?? ""
        let convertToSimplified = epubStore.isTraditionalToSimplifiedEnabled(bookKey: book.bookKey)
        Group {
            if isLoading {
                NavigationStack {
                    ProgressView("正在加载目录…")
                        .navigationTitle(book.bookTitle)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("关闭") { dismiss() }
                            }
                        }
                }
            } else if !errorMessage.isEmpty && toc.isEmpty {
                NavigationStack {
                    VStack(spacing: AppTheme.Spacing.sm) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, AppTheme.Spacing.lg)
                    }
                    .navigationTitle(book.bookTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { dismiss() }
                        }
                    }
                }
            } else {
                EpubTOCView(
                    bookTitle: book.bookTitle,
                    toc: toc,
                    currentHref: currentHref,
                    convertToSimplified: convertToSimplified,
                    onSelect: onSelect
                )
            }
        }
        .task {
            if let local = epubStore.loadMeta(bookKey: book.bookKey) {
                toc = local.toc
                return
            }
            isLoading = true
            defer { isLoading = false }
            do {
                let remote = try await APIClient.shared.fetchEpubMeta(
                    baseURL: settings.normalizedBaseURL,
                    bookKey: book.bookKey
                )
                epubStore.saveMeta(remote, bookKey: book.bookKey)
                toc = remote.toc
            } catch {
                errorMessage = "加载目录失败：\(error.localizedDescription)"
            }
        }
    }
}

struct EpubTOCView: View {
    let bookTitle: String
    let toc: [EpubTOCItem]
    let currentHref: String
    var convertToSimplified: Bool = false
    let onSelect: (EpubTOCItem) -> Void
    @Environment(\.dismiss) private var dismiss

    private func displayText(_ text: String) -> String {
        convertToSimplified ? ChineseScriptConverter.shared.convert(text) : text
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(toc) { item in
                    let isCurrent = !currentHref.isEmpty && item.href == currentHref
                    Button {
                        onSelect(item)
                        dismiss()
                    } label: {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Text(displayText(item.title))
                                .font(item.level == 0 ? .subheadline.weight(.medium) : .footnote)
                                .foregroundStyle(isCurrent ? AppTheme.positiveText : AppTheme.primaryText)
                                .padding(.leading, CGFloat(min(item.level, 4)) * AppTheme.Spacing.md)
                                .lineLimit(2)
                            Spacer()
                            if isCurrent {
                                Image(systemName: "bookmark.fill")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.positiveText)
                            }
                        }
                        .frame(minHeight: AppTheme.ControlSize.compact)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(displayText(bookTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 图片点击缩放预览

struct EpubImagePreviewSheet: View {
    let imageURL: URL
    let unpackedRoot: URL
    let bookHash: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let img = loadImage() {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { scale = min(max($0, 1.0), 4.0) }
                            .onEnded { if $0 < 1.1 { withAnimation { scale = 1.0 } } }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1.2 ? 1.0 : 2.2 }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("无法加载图片")
                    .foregroundStyle(.white)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(AppTheme.Spacing.md)
            }
            .accessibilityLabel("关闭预览")
        }
    }

    private func loadImage() -> UIImage? {
        let prefix = bookHash + "/"
        let raw = imageURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard raw.hasPrefix(prefix),
              let safe = try? EpubZipExtractor.sanitizeRelativePath(String(raw.dropFirst(prefix.count))) else {
            return nil
        }
        let fileURL = unpackedRoot.appendingPathComponent(safe)
        return UIImage(contentsOfFile: fileURL.path)
    }
}
