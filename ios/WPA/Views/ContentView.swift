import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var notifier: NotificationManager
    @EnvironmentObject private var settings: ReaderSettings
    @StateObject private var zlibService = ZLibraryWebService()
    @State private var selectedTab: AppTab = .agent
    @State private var isKeyboardVisible: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                AgentView(isActive: selectedTab == .agent,
                          bookProvider: ZLibraryAgentBridge(service: zlibService, settings: settings))
                    .opacity(selectedTab == .agent ? 1 : 0)
                    .allowsHitTesting(selectedTab == .agent)
                    .accessibilityHidden(selectedTab != .agent)
                    .zIndex(selectedTab == .agent ? 1 : 0)

                BookshelfView(zlibService: zlibService)
                    .opacity(selectedTab == .bookshelf ? 1 : 0)
                    .allowsHitTesting(selectedTab == .bookshelf)
                    .accessibilityHidden(selectedTab != .bookshelf)
                    .zIndex(selectedTab == .bookshelf ? 1 : 0)

                LearningView(isActive: selectedTab == .learning)
                    .opacity(selectedTab == .learning ? 1 : 0)
                    .allowsHitTesting(selectedTab == .learning)
                    .accessibilityHidden(selectedTab != .learning)
                    .zIndex(selectedTab == .learning ? 1 : 0)

                SettingsView(zlibService: zlibService)
                    .opacity(selectedTab == .settings ? 1 : 0)
                    .allowsHitTesting(selectedTab == .settings)
                    .accessibilityHidden(selectedTab != .settings)
                    .zIndex(selectedTab == .settings ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !notifier.isTabBarHidden && !isKeyboardVisible {
                flatBottomTabBar
            }
        }
        .background {
            if !zlibService.needsUserVerification {
                ZLibraryWebViewHost(webView: zlibService.webView)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { zlibService.needsUserVerification },
            set: { if !$0 && zlibService.needsUserVerification { zlibService.dismissVerificationSheetByUser() } }
        )) {
            ZLibraryVerificationSheet(zlibService: zlibService)
        }
        .tint(AppTheme.primaryText)
        .onAppear {
            applyInitialPendingRoute()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .onChange(of: selectedTab) { _, newTab in
            if newTab != .bookshelf && notifier.isTabBarHidden {
                notifier.isTabBarHidden = false
            }
        }
        .onChange(of: notifier.pendingTab) { _, tab in
            if let tab {
                selectedTab = tab
                notifier.pendingTab = nil
            }
        }
        .onChange(of: notifier.returnToBookshelfToken) { _, token in
            if token != nil {
                selectedTab = .bookshelf
            }
        }
        .onChange(of: notifier.pendingLearningChannel) { _, channel in
            if channel != nil {
                selectedTab = .learning
            }
        }
        .onChange(of: notifier.pendingOpenWordId) { _, wordId in
            if wordId != nil {
                selectedTab = .learning
            }
        }
        .onChange(of: notifier.pendingOpenWordSeq) { _, seq in
            if seq != nil {
                selectedTab = .learning
            }
        }
    }

    private var flatBottomTabBar: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(AppTheme.cardBorder)

            HStack(spacing: 0) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                        }
                        .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: AppTheme.ControlSize.touchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xs)
        }
        .background(
            AppTheme.barGlassBackground
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func applyInitialPendingRoute() {
        if let tab = notifier.pendingTab {
            selectedTab = tab
            notifier.pendingTab = nil
        } else if notifier.pendingLearningChannel != nil
            || notifier.pendingOpenWordId != nil
            || notifier.pendingOpenWordSeq != nil {
            selectedTab = .learning
        } else if notifier.returnToBookshelfToken != nil {
            selectedTab = .bookshelf
        }
    }
}
