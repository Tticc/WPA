import SwiftUI
import UIKit

struct AgentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var isActive: Bool = true

    @StateObject private var configStore = AgentConfigStore()
    @StateObject private var sessionStore = AgentSessionStore()
    @StateObject private var runner: AgentRunner

    init(isActive: Bool, bookProvider: any AgentBookProvider) {
        self.isActive = isActive
        _runner = StateObject(wrappedValue: AgentRunner(bookProvider: bookProvider))
    }
    @StateObject private var voiceInput = AgentVoiceInputController()

    @State private var editingMessage: AgentMessage?
    @State private var showSessionsSheet: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showFrozenPromptSheet: Bool = false
    @FocusState private var isInputFocused: Bool
    @State private var isAutoScrollEnabled: Bool = true
    @State private var scrollTracker = AgentScrollTracker()

    private var isEditing: Bool {
        editingMessage != nil || runner.delivery.editingID != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SeaSaltBackgroundView()

                VStack(spacing: 0) {
                    mainBody
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if configStore.hasValidConfiguration || !sessionStore.currentSession.visibleMessages.isEmpty {
                        AgentComposerBar(
                            runner: runner,
                            sessionStore: sessionStore,
                            configStore: configStore,
                            voiceInput: voiceInput,
                            editingMessage: $editingMessage,
                            isAutoScrollEnabled: $isAutoScrollEnabled,
                            isInputFocused: $isInputFocused
                        )
                        .id(sessionStore.currentSession.id)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismissKeyboard()
                        showSessionsSheet = true
                    } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                }

                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(sessionStore.currentSession.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)

                        Button {
                            dismissKeyboard()
                            showSettingsSheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(configStore.hasValidConfiguration ? AppTheme.toggleTint : Color.orange)
                                    .frame(width: 6, height: 6)
                                Text(configStore.hasValidConfiguration ? configStore.config.trimmedModel : "未配置模型")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(AppTheme.badgeText)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(AppTheme.softPillBackground)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        sessionStore.createNewSession(using: configStore.resolvedDefaultPromptTemplate())
                        runner.bindSession(sessionStore.currentSession.id)
                    } label: {
                        Image(systemName: "plus")
                    }

                    Button {
                        dismissKeyboard()
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSessionsSheet) {
                AgentSessionListView(
                    sessionStore: sessionStore,
                    onCreateNew: {
                        sessionStore.createNewSession(using: configStore.resolvedDefaultPromptTemplate())
                        runner.bindSession(sessionStore.currentSession.id)
                    },
                    onSelectSession: { sessionId in
                        sessionStore.selectSession(id: sessionId)
                        runner.bindSession(sessionStore.currentSession.id)
                    }
                )
            }
            .sheet(isPresented: $showSettingsSheet) {
                AgentSettingsView(
                    configStore: configStore,
                    sessionStore: sessionStore,
                    toolRegistry: runner.toolRegistry,
                    promptBuilder: runner.promptBuilder,
                    onSyncTools: {
                        runner.syncTools(with: configStore)
                    }
                )
            }
            .sheet(isPresented: $showFrozenPromptSheet) {
                frozenPromptDetailSheet
            }
            .onAppear {
                runner.bindSession(sessionStore.currentSession.id)
                runner.syncTools(with: configStore)
                let currentRunner = runner
                sessionStore.onTitleInvalidated = { [weak currentRunner] id in currentRunner?.cancelTitleGeneration(for: id) }
            }
            .onDisappear {
                voiceInput.stopIfNeeded(keepTranscript: true)
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    voiceInput.stopIfNeeded(keepTranscript: true)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    voiceInput.stopIfNeeded(keepTranscript: true)
                }
            }
            .onChange(of: showSessionsSheet) { _, presented in
                if presented {
                    voiceInput.stopIfNeeded(keepTranscript: true)
                }
            }
            .onChange(of: showSettingsSheet) { _, presented in
                if presented {
                    voiceInput.stopIfNeeded(keepTranscript: true)
                }
            }
            .onChange(of: sessionStore.currentSession.id, initial: true) { oldID, newID in
                if sessionStore.summaries.isEmpty {
                    sessionStore.applyPromptTemplateToCurrentEmptySession(configStore.resolvedDefaultPromptTemplate())
                }
                guard oldID != newID else { return }
                voiceInput.stopIfNeeded(keepTranscript: true)
                runner.bindSession(sessionStore.currentSession.id)
                editingMessage = nil
                dismissKeyboard()
            }
            .onChange(of: configStore.config.toolSwitches) { _, _ in
                runner.syncTools(with: configStore)
            }
            .onChange(of: configStore.tavilyAPIKey) { _, _ in
                runner.syncTools(with: configStore)
            }
        }
    }

    @ViewBuilder
    private var mainBody: some View {
        let visible = sessionStore.currentSession.visibleMessages
        if visible.isEmpty && !runner.isRunning {
            if !configStore.hasValidConfiguration {
                unconfiguredStateView
            } else {
                welcomeEmptyStateView
            }
        } else {
            chatScrollView(messages: visible)
        }
    }

    private var unconfiguredStateView: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(AppTheme.softPillBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(AppTheme.softPillBorder, lineWidth: 1)
                        )
                        .frame(width: 64, height: 64)

                    Image(systemName: "sparkles")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                }

                Text("配置模型即可开始")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)

                Text("支持任意 OpenAI 兼容接口，API Key 仅保存在本机 iOS Keychain 中，与书架及学习模块完全独立。")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                Button {
                    showSettingsSheet = true
                } label: {
                    Text("前往配置模型接口")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 11)
                        .background(colorScheme == .dark ? AppTheme.softPillBackground : AppTheme.primaryText)
                        .foregroundStyle(colorScheme == .dark ? AppTheme.primaryText : Color.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.horizontal, 28)
            .padding(.top, 80)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var welcomeEmptyStateView: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(AppTheme.softPillBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
                            )
                            .frame(width: 60, height: 60)

                        Image(systemName: "sparkles")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(AppTheme.primaryText)
                    }

                    Text("你好，有什么可以帮你？")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                }
                .padding(.top, 44)

                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(configStore.allPromptTemplates) { tpl in
                                let selected = sessionStore.currentSession.systemPromptId == tpl.id
                                Button {
                                    sessionStore.applyPromptTemplateToCurrentEmptySession(tpl)
                                } label: {
                                    Text(tpl.name)
                                        .font(.caption.weight(selected ? .semibold : .medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(selected ? AppTheme.softPillBackground : AppTheme.cardBackground)
                                        .foregroundStyle(selected ? AppTheme.primaryText : AppTheme.secondaryText)
                                        .clipShape(Capsule())
                                        .overlay(
                                            Capsule()
                                                .stroke(selected ? AppTheme.softPillBorder : AppTheme.cardBorder, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    let currentText = sessionStore.currentSession.systemPromptText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(sessionStore.currentSession.systemPromptName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                            Spacer()
                            Text(sessionStore.currentSession.includeRuntimeContext ? "含日期与时区" : "无附加信息")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.lemonBadgeBackground)
                                .foregroundStyle(AppTheme.badgeText)
                                .clipShape(Capsule())
                        }
                        Text(currentText.isEmpty ? "（空系统提示词：不发送任何系统指令，保留模型原生回答）" : currentText)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(AppTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func chatScrollView(messages: [AgentMessage]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    Button {
                        showFrozenPromptSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                            Text("系统提示词：\(sessionStore.currentSession.systemPromptName)")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.unselectedFill)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    if sessionStore.currentSession.activeSummary != nil {
                        HStack(spacing: 6) {
                            Image(systemName: "archivebox")
                                .font(.caption2)
                            Text("较早对话已压缩为摘要，原文仍保留")
                                .font(.caption2)
                        }
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.unselectedFill)
                        .clipShape(Capsule())
                    }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, msg in
                        let isContinuingThis = runner.isRunning && runner.continuingMessageId == msg.id
                        let isLastAssistant = !runner.isRunning && !runner.pageExpired
                            && msg.role == .assistant
                            && index == messages.count - 1
                        let continuePartial = msg.isIncomplete && !sessionStore.currentSession.canResume
                        let renderedMsg: AgentMessage = {
                            guard isContinuingThis else { return msg }
                            var copy = msg
                            if !runner.streamingReasoning.isEmpty {
                                copy.reasoning = copy.reasoning.isEmpty
                                    ? runner.streamingReasoning
                                    : (copy.reasoning + "\n" + runner.streamingReasoning)
                            }
                            copy.content += runner.streamingContent
                            return copy
                        }()

                        AgentMessageBubble(
                            message: renderedMsg,
                            isStreaming: isContinuingThis,
                            allowAutoCollapseReasoning: isAutoScrollEnabled,
                            canRetry: isLastAssistant && !isEditing,
                            continuePartial: continuePartial,
                            onRetry: isLastAssistant ? {
                                if continuePartial {
                                    runner.continueLastTurn(sessionStore: sessionStore, configStore: configStore)
                                } else {
                                    runner.retryLastTurn(sessionStore: sessionStore, configStore: configStore)
                                }
                            } : nil,
                            onEdit: !runner.isRunning && !isEditing ? {
                                editingMessage = msg
                            } : nil
                        )
                        .id(msg.id)
                    }

                    if runner.isCompacting {
                        ProgressView(runner.compressionNotice.isEmpty ? "正在压缩上下文…" : runner.compressionNotice).font(.caption)
                    } else if runner.isRunning && runner.continuingMessageId == nil {
                        let liveMsg = AgentMessage(
                            id: "__streaming__",
                            role: .assistant,
                            content: runner.streamingContent,
                            reasoning: runner.streamingReasoning,
                            toolTraces: runner.activeToolTraces,
                            modelName: runner.streamingModelName
                        )
                        AgentMessageBubble(
                            message: liveMsg,
                            isStreaming: true,
                            allowAutoCollapseReasoning: isAutoScrollEnabled
                        )
                            .id("__streaming__")
                    }

                    if let approval = runner.pendingApproval {
                        AgentApprovalCardView(approval: approval) { choice in
                            guard runner.pendingApproval == approval else { return }
                            runner.resolveApproval(choice)
                        }
                        .id("__approval__")
                    }

                    if !runner.bannerError.isEmpty {
                        errorBanner
                            .id("__error__")
                    }

                    Color.clear
                        .frame(height: 4)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: AgentBottomAnchorMaxYKey.self,
                                    value: geo.frame(in: .named("agentChatScroll")).maxY
                                )
                            }
                        )
                        .id("__bottom__")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .coordinateSpace(name: "agentChatScroll")
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            scrollTracker.viewportHeight = geo.size.height
                        }
                        .onChange(of: geo.size.height) { _, newHeight in
                            scrollTracker.viewportHeight = newHeight
                        }
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        let dy = value.translation.height
                        let dx = value.translation.width
                        // Ignore predominantly horizontal drags (e.g. text selection handles).
                        guard abs(dy) > abs(dx) else { return }
                        scrollTracker.isUserDragging = true
                        scrollTracker.lastUserScrollGestureAt = Date()
                        if dy > 6 {
                            if isAutoScrollEnabled { isAutoScrollEnabled = false }
                            scrollTracker.lastManualScrollAwayAt = Date()
                        }
                    }
                    .onEnded { value in
                        let wasDragging = scrollTracker.isUserDragging
                        scrollTracker.isUserDragging = false
                        guard wasDragging || abs(value.translation.height) > abs(value.translation.width) else {
                            return
                        }
                        scrollTracker.lastUserScrollGestureAt = Date()
                        if value.predictedEndTranslation.height > 20 {
                            if isAutoScrollEnabled { isAutoScrollEnabled = false }
                            scrollTracker.lastManualScrollAwayAt = Date()
                        }
                    }
            )
            .onPreferenceChange(AgentBottomAnchorMaxYKey.self) { bottomMaxY in
                let viewportHeight = scrollTracker.viewportHeight
                guard viewportHeight > 0, bottomMaxY.isFinite else { return }
                scrollTracker.bottomAnchorMaxY = bottomMaxY
                let isNearBottom = bottomMaxY <= viewportHeight + 44
                let now = Date()
                if isNearBottom {
                    if !isAutoScrollEnabled,
                       !scrollTracker.isUserDragging,
                       now.timeIntervalSince(scrollTracker.lastManualScrollAwayAt) > 0.25 {
                        isAutoScrollEnabled = true
                    }
                    if isAutoScrollEnabled,
                       !scrollTracker.isUserDragging,
                       bottomMaxY > viewportHeight - 2,
                       now.timeIntervalSince(scrollTracker.lastManualScrollAwayAt) > 0.25,
                       now.timeIntervalSince(scrollTracker.lastUserScrollGestureAt) >= 0.4 {
                        scrollToBottom(proxy: proxy, animated: false, force: false)
                    }
                } else {
                    if isAutoScrollEnabled,
                       (scrollTracker.isUserDragging || now.timeIntervalSince(scrollTracker.lastUserScrollGestureAt) < 1.2) {
                        isAutoScrollEnabled = false
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if !isAutoScrollEnabled && !messages.isEmpty {
                        Button {
                            isAutoScrollEnabled = true
                            scrollToBottom(proxy: proxy, animated: true, force: true, onlyIfOverflowing: false)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.bold))
                                if runner.isRunning {
                                    Text("回到底部")
                                        .font(.caption2.weight(.semibold))
                                }
                            }
                            .foregroundStyle(AppTheme.primaryText)
                            .padding(.horizontal, runner.isRunning ? 11 : 10)
                            .padding(.vertical, 9)
                            .background(AppTheme.barGlassBackground)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(AppTheme.cardBorder, lineWidth: 1)
                            )
                            .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: isAutoScrollEnabled)
            }
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture {
                dismissKeyboard()
            }
            .onChange(of: sessionStore.currentSession.id) { _, _ in
                isAutoScrollEnabled = true
                scrollTracker.bottomAnchorMaxY = .infinity
                scrollToBottom(proxy: proxy, animated: false, force: true, onlyIfOverflowing: false)
            }
            .onChange(of: messages.count) { _, _ in
                if messages.last?.role == .user {
                    isAutoScrollEnabled = true
                    scrollToBottom(proxy: proxy, animated: true, force: true)
                } else if isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: true, force: true)
                }
            }
            .onChange(of: runner.streamingContent) { _, _ in
                if isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: false, force: false)
                }
            }
            .onChange(of: runner.streamingReasoning) { _, _ in
                if isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: false, force: false)
                }
            }
            .onChange(of: runner.isRunning) { _, isRunning in
                if !isRunning && isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: false, force: true)
                }
            }
            .onChange(of: runner.pendingApproval?.id) { _, _ in
                if runner.pendingApproval != nil && isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: true, force: true)
                }
            }
        }
    }

    private var errorBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(runner.bannerError)
                    .font(.caption)
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                Button {
                    runner.clearError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }

            if !runner.isRunning && !runner.pageExpired && !isEditing && sessionStore.currentSession.messages.contains(where: { $0.role == .user }) {
                if runner.contextOverflow && runner.canCompact(sessionStore.currentSession) {
                    Button("压缩并重试") {
                        runner.compress(sessionStore: sessionStore, configStore: configStore, retry: true)
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                }
                let canContinue = sessionStore.currentSession.messages.last?.isIncomplete == true
                Button {
                    if canContinue {
                        runner.continueLastTurn(sessionStore: sessionStore, configStore: configStore)
                    } else {
                        runner.retryLastTurn(sessionStore: sessionStore, configStore: configStore)
                    }
                } label: {
                    Label(
                        canContinue ? "从断点继续生成" : "重试本轮请求",
                        systemImage: canContinue ? "play.fill" : "arrow.clockwise"
                    )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.softPillBackground)
                        .foregroundStyle(AppTheme.primaryText)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.red.opacity(0.35), lineWidth: 1)
        )
    }

    private var frozenPromptDetailSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(AppTheme.toggleTint)
                        Text(sessionStore.currentSession.systemPromptName)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                    }

                    Text("已开启的会话会永久锁定当前系统提示词，不会受后续新建会话或设置变更影响。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)

                    let raw = sessionStore.currentSession.systemPromptText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(raw.isEmpty ? "（空系统提示词：本会话未发送任何 system 消息）" : raw)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(AppTheme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(AppTheme.cardBorder, lineWidth: 1)
                        )
                }
                .padding(16)
            }
            .background { SeaSaltBackgroundView() }
            .navigationTitle("当前会话系统提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        showFrozenPromptSheet = false
                    }
                }
            }
        }
    }

    private func scrollToBottom(
        proxy: ScrollViewProxy,
        animated: Bool,
        force: Bool = false,
        onlyIfOverflowing: Bool = true
    ) {
        if onlyIfOverflowing,
           scrollTracker.viewportHeight > 0,
           scrollTracker.bottomAnchorMaxY.isFinite,
           scrollTracker.bottomAnchorMaxY <= scrollTracker.viewportHeight - 2 {
            return
        }
        let now = Date()
        if !force && now.timeIntervalSince(scrollTracker.lastAutoScrollAt) < 0.06 {
            return
        }
        scrollTracker.lastAutoScrollAt = now
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("__bottom__", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("__bottom__", anchor: .bottom)
        }
    }

    private func dismissKeyboard() {
        isInputFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

@MainActor
private final class AgentScrollTracker {
    var viewportHeight: CGFloat = 0
    var bottomAnchorMaxY: CGFloat = .infinity
    var isUserDragging: Bool = false
    var lastUserScrollGestureAt: Date = .distantPast
    var lastManualScrollAwayAt: Date = .distantPast
    var lastAutoScrollAt: Date = .distantPast
}

private struct AgentBottomAnchorMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat = .infinity

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
