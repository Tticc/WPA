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
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(AppTheme.softPillBackground)
                            .frame(width: 56, height: 56)
                        Image(systemName: "safari")
                            .font(.system(size: 28, weight: .regular))
                            .foregroundStyle(AppTheme.positiveText)
                    }

                    VStack(spacing: 6) {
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
                            .padding(.top, 2)
                    }

                    VStack(spacing: 10) {
                        Button {
                            isPresentingSafari = true
                        } label: {
                            Label("打开网页", systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(AppTheme.softPillBackground, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(AppTheme.softPillBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 10) {
                            Button {
                                copyPortalURL()
                            } label: {
                                Label(copiedLink ? "已复制" : "复制链接", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(copiedLink ? AppTheme.positiveText : AppTheme.primaryText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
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
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(AppTheme.unselectedFill, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                )
                .padding(.horizontal, 20)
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
