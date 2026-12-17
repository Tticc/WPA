import SwiftUI

struct TOCView: View {
    let book: Book
    let currentChapterUrl: String
    let onSelectChapter: (CachedChapterMeta) -> Void

    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @Environment(\.dismiss) private var dismiss

    @State private var chapters: [CachedChapterMeta] = []
    @State private var searchText: String = ""
    @State private var isDescending: Bool = false
    @State private var isLoading: Bool = false
    @State private var errorText: String = ""

    private var filteredChapters: [CachedChapterMeta] {
        let ordered = isDescending ? Array(chapters.reversed()) : chapters
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ordered }
        return ordered.filter { $0.chapterTitle.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && chapters.isEmpty {
                    ProgressView("正在加载目录...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if chapters.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(errorText.isEmpty ? "暂无目录数据" : errorText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("重试") {
                            Task { await loadChapters() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        List(filteredChapters) { item in
                            let isCurrent = item.chapterUrl == currentChapterUrl
                            let isCached = localStore.hasChapter(bookKey: book.bookKey, chapterUrl: item.chapterUrl)
                            Button {
                                onSelectChapter(item)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.chapterTitle)
                                            .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                            .foregroundStyle(isCurrent ? AppTheme.readerAccent : Color.primary)
                                            .lineLimit(2)
                                        Text("第 \(item.seq > 0 ? item.seq : 1) 节 · \(item.charCount) 字")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Text("当前")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(AppTheme.readerAccent.opacity(0.15))
                                            .foregroundStyle(AppTheme.readerAccent)
                                            .clipShape(Capsule())
                                    }
                                    Image(systemName: isCached ? "checkmark.circle.fill" : "icloud.and.arrow.down")
                                        .font(.caption)
                                        .foregroundStyle(isCached ? .green : .secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .id(item.chapterUrl)
                        }
                        .listStyle(.plain)
                        .onAppear {
                            if !currentChapterUrl.isEmpty {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    proxy.scrollTo(currentChapterUrl, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(book.bookTitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索章节名")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isDescending.toggle()
                    } label: {
                        Label(isDescending ? "倒序" : "正序", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
            .task {
                await loadChapters()
            }
        }
    }

    private func loadChapters() async {
        // 先读取本地缓存目录，做到 0ms 打开
        let local = localStore.loadTOC(bookKey: book.bookKey)
        if !local.isEmpty {
            chapters = local
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let detail = try await APIClient.shared.fetchBookDetail(
                baseURL: settings.normalizedBaseURL,
                bookKey: book.bookKey
            )
            chapters = detail.chapters
            localStore.saveTOC(bookKey: book.bookKey, chapters: detail.chapters)
            errorText = ""
        } catch {
            if chapters.isEmpty {
                errorText = "无法连接服务器且本机暂无离线目录：\(error.localizedDescription)"
            }
        }
    }
}
