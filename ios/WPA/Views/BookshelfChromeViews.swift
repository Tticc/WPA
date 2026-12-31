import SwiftUI

struct BookshelfEmptyStateView: View {
    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "books.vertical")
                .font(.largeTitle)
                .foregroundStyle(AppTheme.secondaryText)
            Text("书架暂无书籍\n请在 Safari 用净读脚本存书，或右上角搜索导入")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppTheme.Spacing.xxxl)
    }
}

struct BookshelfToastBanner: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(AppTheme.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xs)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                    .stroke(AppTheme.cardBorder, lineWidth: 1)
            )
    }
}

struct BookshelfSpeechBanner: View {
    @ObservedObject var speech: SpeechManager

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "headphones.circle.fill")
                .font(.title2)
                .foregroundStyle(AppTheme.toggleTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(speech.activeBookTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text(speech.activeChapterTitle)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: AppTheme.Spacing.xs)
            Button {
                speech.isPaused ? speech.resume() : speech.pause()
            } label: {
                Image(systemName: speech.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: AppTheme.ControlSize.compact, height: AppTheme.ControlSize.compact)
            }
            .buttonStyle(.bordered)
            Button {
                speech.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .frame(width: AppTheme.ControlSize.compact, height: AppTheme.ControlSize.compact)
            }
            .buttonStyle(.bordered)
        }
        .padding(AppTheme.Spacing.sm)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }
}

struct BookshelfSearchBar: View {
    @Binding var searchText: String
    var isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onClear: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xxs + 2) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                TextField("搜索书名 / 作者 / 来源", text: $searchText)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
                    .focused(isFocused)
                    .submitLabel(.search)
                    .onSubmit(onSubmit)
                if !searchText.isEmpty {
                    Button(action: onClear) {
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

            Button("取消", action: onCancel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.positiveText)
                .frame(minHeight: AppTheme.ControlSize.regular)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.xxs)
        .padding(.bottom, AppTheme.Spacing.xs)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct BookshelfSearchResultRow: View {
    let book: Book
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: AppTheme.Spacing.sm) {
                BookCoverView(book: book, cornerRadius: AppTheme.Radius.xs)
                    .frame(width: 44)

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(book.bookTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)

                    HStack(spacing: AppTheme.Spacing.xxs + 2) {
                        if !book.author.isEmpty {
                            Text(book.author)
                        }
                        Text(book.effectiveCategory)
                        if book.effectiveWordCount > 0 {
                            Text(book.formattedWords)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
                }
                Spacer(minLength: AppTheme.Spacing.xs)
            }
            .padding(.vertical, AppTheme.Spacing.xxs)
        }
        .buttonStyle(.plain)
    }
}

struct BookshelfStatusButton: View {
    let isOnline: Bool
    let isLoading: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
}

struct BookshelfMoreMenu: View {
    let unclassifiedCount: Int
    let autoClassifiableCount: Int
    let isClassifying: Bool
    @Binding var autoClassifyNewBooks: Bool
    let onClassifyUnclassified: () -> Void
    let onReclassifyAuto: () -> Void

    var body: some View {
        Menu {
            Button(action: onClassifyUnclassified) {
                Label(
                    unclassifiedCount == 0 ? "AI 分类（无未分类）" : "AI 分类未分类书籍（\(unclassifiedCount) 本）",
                    systemImage: "sparkles"
                )
            }
            .disabled(isClassifying || unclassifiedCount == 0)

            Toggle(isOn: $autoClassifyNewBooks) {
                Label("新书导入后自动 AI 分类", systemImage: "wand.and.stars")
            }

            Divider()

            Button(action: onReclassifyAuto) {
                Label("重分非手动书籍（保留手动）", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(isClassifying || autoClassifiableCount == 0)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("书架更多操作")
    }
}
