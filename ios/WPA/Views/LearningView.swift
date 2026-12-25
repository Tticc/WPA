import SwiftUI
import UIKit

struct LearningView: View {
    let isActive: Bool
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var notifier: NotificationManager
    @State private var selectedChannel: LearningChannel = .vocab

    var body: some View {
        VStack(spacing: 0) {
            channelBar
            Divider()
                .overlay(AppTheme.cardBorder)

            ZStack {
                VocabView()
                    .opacity(selectedChannel == .vocab ? 1 : 0)
                    .allowsHitTesting(selectedChannel == .vocab)
                    .accessibilityHidden(selectedChannel != .vocab)
                    .zIndex(selectedChannel == .vocab ? 1 : 0)

                TranslateView(isActive: selectedChannel == .translate)
                    .opacity(selectedChannel == .translate ? 1 : 0)
                    .allowsHitTesting(selectedChannel == .translate)
                    .accessibilityHidden(selectedChannel != .translate)
                    .zIndex(selectedChannel == .translate ? 1 : 0)

                if isActive && selectedChannel == .vps {
                    VPSMonitorView(baseURL: settings.normalizedBaseURL)
                        .id(settings.normalizedBaseURL)
                        .zIndex(1)
                }

                if selectedChannel == .web {
                    SafariPortalView()
                        .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            consumePendingLearningRoute()
        }
        .onChange(of: selectedChannel) { _, _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onChange(of: notifier.pendingLearningChannel) { _, _ in
            consumePendingLearningRoute()
        }
        .onChange(of: notifier.pendingOpenWordId) { _, _ in
            consumePendingLearningRoute()
        }
        .onChange(of: notifier.pendingOpenWordSeq) { _, _ in
            consumePendingLearningRoute()
        }
    }

    private var channelBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(LearningChannel.allCases) { channel in
                    let isSelected = (selectedChannel == channel)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedChannel = channel
                        }
                    } label: {
                        Label(channel.title, systemImage: channel.systemImage)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .padding(.horizontal, AppTheme.Spacing.md)
                            .frame(minHeight: AppTheme.ControlSize.compact)
                            .background(isSelected ? AppTheme.softPillBackground : AppTheme.cardBackground)
                            .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? AppTheme.softPillBorder : AppTheme.cardBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.xs)
        }
        .background(AppTheme.barGlassBackground.ignoresSafeArea(edges: .top))
    }

    private func consumePendingLearningRoute() {
        if notifier.pendingOpenWordId != nil || notifier.pendingOpenWordSeq != nil {
            selectedChannel = .vocab
        }
        if let channel = notifier.pendingLearningChannel {
            selectedChannel = channel
            notifier.pendingLearningChannel = nil
        }
    }
}
