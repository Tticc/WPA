import SwiftUI
import UIKit

struct ZLibrarySearchSectionView: View {
    @ObservedObject var zlibService: ZLibraryWebService
    let trimmedQuery: String
    let isOnline: Bool
    let existingBooks: [Book]
    let onTriggerSearch: () -> Void
    let onDownload: (ZLibraryBookItem) -> Void
    let onOpenExistingBook: (Book) -> Void
    var onCopied: ((String) -> Void)? = nil

    var body: some View {
        Section {
            if !isOnline {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("VPS 当前离线，连接 Tailscale 后可将搜索到的书籍上传入库")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            if let item = zlibService.manualTransfer, zlibService.lastSubmittedQuery != trimmedQuery {
                Text("当前书籍处理完成或取消后，可重新搜索。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                resultRow(item)
            } else if zlibService.lastSubmittedQuery != trimmedQuery {
                HStack(spacing: 10) {
                    Text("按键盘右下角「搜索」键检索 Z-Library")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Button("搜 Z-Library") {
                        onTriggerSearch()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(AppTheme.softPillBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(AppTheme.softPillBorder, lineWidth: 1)
                    )
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
            } else if zlibService.isSearching {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在检索 Z-Library…")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Button("打开验证页") {
                        zlibService.openVerificationSheet(reason: "如遇 DiamWall 验证，完成后返回或等待自动加载")
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.positiveText)
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 6)
            } else if !zlibService.searchError.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(zlibService.searchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                    HStack(spacing: 10) {
                        Button("重试搜索") {
                            onTriggerSearch()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)

                        Button("打开验证页") {
                            zlibService.openVerificationSheet(reason: "请在内置浏览器中完成验证或查看当前页面")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.unselectedFill)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            } else if zlibService.searchResults.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Z-Library 未找到相关书籍")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                    HStack(spacing: 10) {
                        Button("重试搜索") {
                            onTriggerSearch()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)

                        Button("打开验证页") {
                            zlibService.openVerificationSheet(reason: "查看 Z-Library 实际加载页面")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.unselectedFill)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(zlibService.searchResults) { item in
                    resultRow(item)
                }
            }
        } header: {
            HStack {
                Text("Z-Library 搜索结果")
                Spacer()
                if zlibService.lastSubmittedQuery == trimmedQuery && !zlibService.searchResults.isEmpty {
                    Text("\(zlibService.searchResults.count) 本")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    @ViewBuilder
    private func resultRow(_ item: ZLibraryBookItem) -> some View {
        let existing = existingBooks.first { !item.expectedBookKey.isEmpty && $0.bookKey == item.expectedBookKey }
        let phase = zlibService.downloadPhaseByBookId[item.id] ?? .idle

        VStack(alignment: .leading, spacing: 6) {
            Text(item.title)
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            let metaParts = [item.author, item.publisher, item.year, item.language]
                .filter { !$0.isEmpty }
            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                let extLabel = item.normalizedExtension.isEmpty ? "自动匹配 EPUB" : item.normalizedExtension
                Text(item.fileSize.isEmpty ? extLabel : "\(extLabel) · \(item.fileSize)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(item.isDirectlyImportable ? AppTheme.lemonBadgeBackground : AppTheme.unselectedFill)
                    .foregroundStyle(item.isDirectlyImportable ? AppTheme.badgeText : AppTheme.secondaryText)
                    .clipShape(Capsule())

                Spacer()

                actionControl(item: item, existing: existing, phase: phase)
            }

            if case .downloading(let progress) = phase {
                ProgressView(value: progress)
                    .tint(AppTheme.toggleTint)
            } else if case .uploading(let progress) = phase {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ProgressView(value: progress)
                        .tint(AppTheme.toggleTint)
                    Button(progress >= 1 ? "停止等待" : "取消上传") {
                        zlibService.cancelManualUpload(for: item.id)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(minHeight: AppTheme.ControlSize.regular)
                    .buttonStyle(.plain)
                }
            } else if case .failed(let message) = phase {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                copyToPasteboard(item.title, label: "书名")
            } label: {
                Label("复制书名", systemImage: "doc.on.doc")
            }

            let trimmedAuthor = item.author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAuthor.isEmpty {
                Button {
                    copyToPasteboard(trimmedAuthor, label: "作者")
                } label: {
                    Label("复制作者", systemImage: "person")
                }
            }

            Button {
                copyToPasteboard(formattedBookInfo(for: item), label: "书目信息")
            } label: {
                Label("复制书目信息", systemImage: "doc.on.clipboard")
            }

            if let detailURL = validDetailURLString(for: item) {
                Divider()
                Button {
                    copyToPasteboard(detailURL, label: "详情链接")
                } label: {
                    Label("复制详情链接", systemImage: "link")
                }
            }
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UIPasteboard.general.string = trimmed
        onCopied?("已复制\(label)")
    }

    private func formattedBookInfo(for item: ZLibraryBookItem) -> String {
        var lines: [String] = []
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            lines.append(title)
        }
        let metaParts = [item.author, item.publisher, item.year, item.language]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !metaParts.isEmpty {
            lines.append(metaParts.joined(separator: " · "))
        }
        let ext = item.normalizedExtension
        let size = item.fileSize.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileParts = [ext, size].filter { !$0.isEmpty }
        if !fileParts.isEmpty {
            lines.append(fileParts.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    private func validDetailURLString(for item: ZLibraryBookItem) -> String? {
        let trimmed = item.detailURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return trimmed
    }

    @ViewBuilder
    private func actionControl(
        item: ZLibraryBookItem,
        existing: Book?,
        phase: ZLibraryDownloadPhase
    ) -> some View {
        if let existing, !phase.isBusy {
            Button {
                onOpenExistingBook(existing)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("已在书架 · 阅读")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.positiveText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(AppTheme.softPillBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        } else {
            switch phase {
            case .fetchingDetail:
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.8)
                    Text("解析详情…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            case .downloading(let progress):
                Text("下载 \(Int(progress * 100))%")
                    .monospacedDigit()
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.positiveText)
            case .uploading(let progress):
                if progress >= 1 {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.8)
                        Text("入库中…")
                            .font(.caption)
                            .foregroundStyle(AppTheme.positiveText)
                    }
                } else {
                    Text("上传 \(Int(progress * 100))%")
                        .monospacedDigit()
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.positiveText)
                }
            case .done:
                Text("已入库")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.positiveText)
            case .failed:
                let canRetryUpload = zlibService.hasPendingUpload(for: item.id)
                Button {
                    onDownload(item)
                } label: {
                    Text(canRetryUpload ? "重试上传" : "重新下载")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(AppTheme.softPillBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isOnline || zlibService.downloadFilesBusy)
            case .idle:
                if !item.isDirectlyImportable {
                    Text("暂不支持 \(item.normalizedExtension)")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                } else {
                    Button {
                        onDownload(item)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.to.line")
                            Text("下载到 VPS")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(AppTheme.softPillBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isOnline || zlibService.downloadFilesBusy)
                }
            }
        }
    }
}

struct ZLibraryVerificationSheet: View {
    @ObservedObject var zlibService: ZLibraryWebService

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !zlibService.verificationReason.isEmpty {
                    Text(zlibService.verificationReason)
                        .font(.caption)
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(AppTheme.lemonBadgeBackground)
                }
                ZLibraryWebViewHost(webView: zlibService.webView)
            }
            .navigationTitle("Z-Library 验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        zlibService.dismissVerificationSheetByUser()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        zlibService.reloadCurrentPage()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新页面")
                }
            }
        }
    }
}
