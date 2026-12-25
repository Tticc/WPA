import SafariServices
import SwiftUI
import UIKit

struct SafariPortalView: View {
    static let portalURLString = "http://100.73.31.5:8000"
    static let portalURL = URL(string: portalURLString)!

    @Environment(\.openURL) private var openURL
    @State private var isPresentingSafari = false
    @State private var copiedLink = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            SeaSaltBackgroundView()

            VStack {
                VStack(spacing: AppTheme.Spacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous)
                            .fill(AppTheme.softPillBackground)
                            .frame(width: AppTheme.ControlSize.heroIcon, height: AppTheme.ControlSize.heroIcon)
                        Image(systemName: "safari")
                            .font(.system(size: 28, weight: .regular))
                            .foregroundStyle(AppTheme.positiveText)
                    }

                    VStack(spacing: AppTheme.Spacing.xxs) {
                        Text("网页入口")
                            .font(.title3.bold())
                            .foregroundStyle(AppTheme.primaryText)

                        Text(Self.portalURLString)
                            .font(.caption.monospaced())
                            .foregroundStyle(AppTheme.secondaryText)
                            .textSelection(.enabled)

                        Text("共享 Safari 登录态、密码自动填充与内容拦截器")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.top, AppTheme.Spacing.xxs)
                    }

                    VStack(spacing: AppTheme.Spacing.xs) {
                        Button {
                            isPresentingSafari = true
                        } label: {
                            Label("打开网页", systemImage: "safari")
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

                        HStack(spacing: AppTheme.Spacing.xs) {
                            Button {
                                copyPortalURL()
                            } label: {
                                Label(copiedLink ? "已复制" : "复制链接", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(copiedLink ? AppTheme.positiveText : AppTheme.primaryText)
                                    .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.regular)
                                    .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                openURL(Self.portalURL)
                            } label: {
                                Label("Safari 打开", systemImage: "arrow.up.right.square")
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
        }
        .foregroundStyle(AppTheme.primaryText)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .fullScreenCover(isPresented: $isPresentingSafari) {
            SafariViewControllerWrapper(url: Self.portalURL) {
                isPresentingSafari = false
            }
            .ignoresSafeArea()
        }
    }

    private func copyPortalURL() {
        UIPasteboard.general.string = Self.portalURLString
        copiedLink = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            copiedLink = false
        }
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
        controller.preferredControlTintColor = UIColor(AppTheme.primaryText)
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
