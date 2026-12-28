import SafariServices
import SwiftUI
import UIKit

struct SafariPortalBookmark: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var urlString: String

    var resolvedURL: URL? {
        SafariPortalStore.normalizeURL(urlString)
    }

    static func displayName(for name: String, url: URL) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return url.absoluteString
    }
}

enum SafariPortalStore {
    static let storageKey = "wpa_safari_portal_bookmarks_v1"
    static let defaultURLString = "http://192.168.0.3:8000"
    static let defaultName = "常用网页"
    static let defaultBookmark = SafariPortalBookmark(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000008000")!,
        name: defaultName,
        urlString: defaultURLString
    )

    static func load(from raw: String) -> [SafariPortalBookmark] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return [defaultBookmark]
        }
        guard let decoded = try? JSONDecoder().decode([SafariPortalBookmark].self, from: data) else {
            return [defaultBookmark]
        }
        return decoded
    }

    static func encode(_ bookmarks: [SafariPortalBookmark]) -> String {
        guard let data = try? JSONEncoder().encode(bookmarks),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    static func normalizeURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }
}

private enum SafariPortalEditorTarget: Identifiable {
    case add
    case edit(SafariPortalBookmark)

    var id: String {
        switch self {
        case .add:
            return "add"
        case .edit(let bookmark):
            return "edit-\(bookmark.id.uuidString)"
        }
    }
}

private struct SafariPresentationItem: Identifiable {
    let id: UUID
    let url: URL
}

struct SafariPortalView: View {
    @Environment(\.openURL) private var openURL
    @AppStorage(SafariPortalStore.storageKey) private var rawBookmarks = ""

    @State private var bookmarks: [SafariPortalBookmark] = []
    @State private var hasLoaded = false
    @State private var presentationItem: SafariPresentationItem?
    @State private var editorTarget: SafariPortalEditorTarget?
    @State private var pendingDeleteBookmark: SafariPortalBookmark?
    @State private var copiedToastVisible = false
    @State private var toastResetTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            SeaSaltBackgroundView()

            VStack(spacing: 0) {
                headerBar

                if bookmarks.isEmpty {
                    emptyStateView
                } else {
                    bookmarkListView
                }
            }
            .frame(maxWidth: AppTheme.Layout.readableMaxWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if copiedToastVisible {
                toastPill
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .foregroundStyle(AppTheme.primaryText)
        .onAppear {
            if !hasLoaded {
                bookmarks = SafariPortalStore.load(from: rawBookmarks)
                hasLoaded = true
            }
        }
        .onDisappear {
            toastResetTask?.cancel()
            toastResetTask = nil
        }
        .fullScreenCover(item: $presentationItem) { item in
            SafariViewControllerWrapper(url: item.url) {
                presentationItem = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: $editorTarget) { target in
            SafariPortalEditorSheet(target: target) { saved in
                upsertBookmark(saved)
            }
        }
        .alert(
            "删除书签？",
            isPresented: Binding(
                get: { pendingDeleteBookmark != nil },
                set: { if !$0 { pendingDeleteBookmark = nil } }
            ),
            presenting: pendingDeleteBookmark
        ) { bookmark in
            Button("取消", role: .cancel) {
                pendingDeleteBookmark = nil
            }
            Button("删除", role: .destructive) {
                deleteBookmark(bookmark)
                pendingDeleteBookmark = nil
            }
        } message: { bookmark in
            Text("确定删除「\(bookmark.name)」？")
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.xs) {
            Text("网页书签")
                .font(.title2.bold())
                .foregroundStyle(AppTheme.primaryText)

            Spacer(minLength: AppTheme.Spacing.xs)

            Button {
                editorTarget = .add
            } label: {
                Label("添加", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .frame(minHeight: AppTheme.ControlSize.compact)
                    .background(AppTheme.softPillBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.softPillBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var bookmarkListView: some View {
        ScrollView {
            LazyVStack(spacing: AppTheme.Spacing.sm) {
                ForEach(bookmarks) { bookmark in
                    bookmarkCard(bookmark)
                }

                Text("点按卡片全屏打开，共享 Safari 登录态与自动填充")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.top, AppTheme.Spacing.xs)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.bottom, AppTheme.Spacing.xxl)
        }
    }

    private func bookmarkCard(_ bookmark: SafariPortalBookmark) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button {
                openInSafariView(bookmark)
            } label: {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                            .fill(AppTheme.softPillBackground)
                            .frame(width: AppTheme.ControlSize.regular, height: AppTheme.ControlSize.regular)
                        Image(systemName: "safari")
                            .font(.title3)
                            .foregroundStyle(AppTheme.positiveText)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text(bookmark.name)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)

                        Text(bookmark.urlString)
                            .font(.caption.monospaced())
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: AppTheme.Spacing.xxs)
                }
                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                bookmarkMenuItems(bookmark)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(minWidth: AppTheme.ControlSize.compact, minHeight: AppTheme.ControlSize.compact)
                    .background(AppTheme.unselectedFill, in: Circle())
                    .overlay(
                        Circle()
                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
        .contextMenu {
            bookmarkMenuItems(bookmark)
        }
    }

    @ViewBuilder
    private func bookmarkMenuItems(_ bookmark: SafariPortalBookmark) -> some View {
        Button {
            openInSafariView(bookmark)
        } label: {
            Label("打开", systemImage: "safari")
        }

        Button {
            editorTarget = .edit(bookmark)
        } label: {
            Label("编辑", systemImage: "pencil")
        }

        Button {
            copyURL(bookmark.urlString)
        } label: {
            Label("复制链接", systemImage: "doc.on.doc")
        }

        if let url = bookmark.resolvedURL {
            Button {
                openURL(url)
            } label: {
                Label("Safari 打开", systemImage: "arrow.up.right.square")
            }
        }

        Divider()

        Button(role: .destructive) {
            pendingDeleteBookmark = bookmark
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private var emptyStateView: some View {
        VStack {
            VStack(spacing: AppTheme.Spacing.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                        .fill(AppTheme.softPillBackground)
                        .frame(width: AppTheme.ControlSize.heroIcon, height: AppTheme.ControlSize.heroIcon)
                    Image(systemName: "safari")
                        .font(.title2)
                        .foregroundStyle(AppTheme.positiveText)
                }

                VStack(spacing: AppTheme.Spacing.xxs) {
                    Text("暂无网页书签")
                        .font(.title3.bold())
                        .foregroundStyle(AppTheme.primaryText)

                    Text("添加常用网址，点按即可用全屏 Safari 视图打开")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: AppTheme.Spacing.xs) {
                    Button {
                        editorTarget = .add
                    } label: {
                        Label("添加网址", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.touchTarget)
                            .background(AppTheme.softPillBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        restoreDefaultBookmark()
                    } label: {
                        Label("恢复默认地址", systemImage: "arrow.counterclockwise")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.regular)
                            .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                    .stroke(AppTheme.cardBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: AppTheme.Layout.narrowCardMaxWidth)
            .padding(AppTheme.Spacing.lg)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous)
                    .stroke(AppTheme.cardBorder, lineWidth: 1)
            )
            .padding(.horizontal, AppTheme.Spacing.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, AppTheme.Spacing.xxxl)
    }

    private var toastPill: some View {
        VStack {
            Spacer()
            Label("已复制链接", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.positiveText)
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.xs)
                .background(AppTheme.cardBackground, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                )
                .padding(.bottom, AppTheme.Spacing.md)
        }
        .allowsHitTesting(false)
    }

    private func openInSafariView(_ bookmark: SafariPortalBookmark) {
        guard let url = bookmark.resolvedURL else { return }
        presentationItem = SafariPresentationItem(id: bookmark.id, url: url)
    }

    private func upsertBookmark(_ bookmark: SafariPortalBookmark) {
        if let index = bookmarks.firstIndex(where: { $0.id == bookmark.id }) {
            bookmarks[index] = bookmark
        } else {
            bookmarks.append(bookmark)
        }
        persistBookmarks()
    }

    private func deleteBookmark(_ bookmark: SafariPortalBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        persistBookmarks()
    }

    private func restoreDefaultBookmark() {
        bookmarks = [SafariPortalStore.defaultBookmark]
        persistBookmarks()
    }

    private func persistBookmarks() {
        rawBookmarks = SafariPortalStore.encode(bookmarks)
    }

    private func copyURL(_ urlString: String) {
        UIPasteboard.general.string = urlString
        withAnimation(.easeInOut(duration: 0.16)) {
            copiedToastVisible = true
        }
        toastResetTask?.cancel()
        toastResetTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            withAnimation(.easeInOut(duration: 0.16)) {
                copiedToastVisible = false
            }
        }
    }
}

private struct SafariPortalEditorSheet: View {
    let target: SafariPortalEditorTarget
    let onSave: (SafariPortalBookmark) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var urlInput: String
    @State private var validationError: String?

    private var editingID: UUID? {
        if case .edit(let bookmark) = target {
            return bookmark.id
        }
        return nil
    }

    private var isEditing: Bool {
        editingID != nil
    }

    init(target: SafariPortalEditorTarget, onSave: @escaping (SafariPortalBookmark) -> Void) {
        self.target = target
        self.onSave = onSave
        switch target {
        case .add:
            _name = State(initialValue: "")
            _urlInput = State(initialValue: "")
        case .edit(let bookmark):
            _name = State(initialValue: bookmark.name)
            _urlInput = State(initialValue: bookmark.urlString)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SeaSaltBackgroundView()

                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                Text("名称（可选）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryText)

                                TextField("留空自动使用域名或 IP", text: $name)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.primaryText)
                                    .padding(.horizontal, AppTheme.Spacing.sm)
                                    .frame(minHeight: AppTheme.ControlSize.regular)
                                    .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                                    )
                            }

                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                Text("网址")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryText)

                                TextField(SafariPortalStore.defaultURLString, text: $urlInput)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(AppTheme.primaryText)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .padding(.horizontal, AppTheme.Spacing.sm)
                                    .frame(minHeight: AppTheme.ControlSize.regular)
                                    .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                            .stroke(validationError == nil ? AppTheme.cardBorder : Color.red.opacity(0.6), lineWidth: 1)
                                    )
                                    .onChange(of: urlInput) { _, _ in
                                        if validationError != nil {
                                            validationError = nil
                                        }
                                    }

                                if let validationError {
                                    Text(validationError)
                                        .font(.caption)
                                        .foregroundStyle(Color.red)
                                } else {
                                    Text("未填写协议时默认补全 http://")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondaryText)
                                }
                            }
                        }
                        .padding(AppTheme.Spacing.md)
                        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                                .stroke(AppTheme.cardBorder, lineWidth: 1)
                        )
                    }
                    .frame(maxWidth: AppTheme.Layout.readableMaxWidth)
                    .padding(AppTheme.Spacing.md)
                }
            }
            .navigationTitle(isEditing ? "编辑书签" : "新增书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .foregroundStyle(AppTheme.secondaryText)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.primaryText)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func save() {
        guard let normalizedURL = SafariPortalStore.normalizeURL(urlInput) else {
            validationError = "请输入有效的 http:// 或 https:// 网址"
            return
        }
        let displayName = SafariPortalBookmark.displayName(for: name, url: normalizedURL)
        let saved = SafariPortalBookmark(
            id: editingID ?? UUID(),
            name: displayName,
            urlString: normalizedURL.absoluteString
        )
        onSave(saved)
        dismiss()
    }
}

private struct SafariViewControllerWrapper: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: config)
        controller.dismissButtonStyle = .done
        controller.preferredControlTintColor = AppTheme.UI.primaryText
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onFinish()
        }
    }
}
