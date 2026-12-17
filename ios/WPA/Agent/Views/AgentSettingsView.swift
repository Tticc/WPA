import SwiftUI
import UIKit

struct AgentSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var configStore: AgentConfigStore
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var toolRegistry: AgentToolRegistry
    let promptBuilder: AgentPromptBuilder
    var onSyncTools: () -> Void = {}

    @State private var apiKeyInput: String = ""
    @State private var showAPIKey: Bool = false
    @State private var tavilyKeyInput: String = ""
    @State private var showTavilyKey: Bool = false
    @State private var isTesting: Bool = false
    @State private var testResultText: String = ""
    @State private var testSucceeded: Bool = false
    @State private var showPromptPreview: Bool = false
    @State private var isToolsExpanded: Bool = true
    @State private var showClearAlert: Bool = false
    @State private var storageSizeText: String = ""

    private let llmClient = AgentLLMClient()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        ForEach(AgentProviderPreset.allCases) { preset in
                            let selected = configStore.config.preset == preset
                            Button {
                                configStore.selectPreset(preset)
                                apiKeyInput = configStore.currentAPIKey
                                testResultText = ""
                            } label: {
                                Text(preset.displayName)
                                    .font(.caption.weight(selected ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(selected ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                                    .foregroundStyle(selected ? AppTheme.primaryText : AppTheme.secondaryText)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(selected ? AppTheme.softPillBorder : Color.clear, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Base URL")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                        TextField("https://api.deepseek.com/v1", text: $configStore.config.baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.done)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("API Key")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Text("Keychain 加密")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.lemonBadgeBackground)
                                .foregroundStyle(AppTheme.badgeText)
                                .clipShape(Capsule())
                        }
                        HStack(spacing: 8) {
                            Group {
                                if showAPIKey {
                                    TextField("sk-...", text: $apiKeyInput)
                                } else {
                                    SecureField("sk-...", text: $apiKeyInput)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)

                            Button {
                                showAPIKey.toggle()
                            } label: {
                                Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("主模型")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                        TextField("如 deepseek-chat / gpt-4o-mini", text: $configStore.config.model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("备用模型（Fallback，可选）")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                        TextField("主模型失败时自动切换", text: $configStore.config.fallbackModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }

                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        HStack {
                            Text("测试接口连通性")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            } else if !testResultText.isEmpty {
                                Text(testResultText)
                                    .font(.caption)
                                    .foregroundStyle(testSucceeded ? AppTheme.positiveText : .red)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    .disabled(isTesting)
                } header: {
                    Text("模型接口（OpenAI 兼容）")
                } footer: {
                    Text("支持任意 OpenAI Chat Completions 兼容服务。每个预设的 API Key 均独立保存在本机 Keychain。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Toggle("启用 Tavily 联网搜索", isOn: $configStore.config.tavilyEnabled)
                        .tint(AppTheme.toggleTint)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Tavily API Key")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Text("Keychain 加密")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.lemonBadgeBackground)
                                .foregroundStyle(AppTheme.badgeText)
                                .clipShape(Capsule())
                        }
                        HStack(spacing: 8) {
                            Group {
                                if showTavilyKey {
                                    TextField("tvly-...", text: $tavilyKeyInput)
                                } else {
                                    SecureField("tvly-...", text: $tavilyKeyInput)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)

                            Button {
                                showTavilyKey.toggle()
                            } label: {
                                Image(systemName: showTavilyKey ? "eye.slash" : "eye")
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    HStack {
                        Text("工具状态")
                        Spacer()
                        if configStore.isTavilyReady {
                            Text("已就绪 · web_search")
                                .font(.caption)
                                .foregroundStyle(AppTheme.positiveText)
                        } else if configStore.config.tavilyEnabled {
                            Text("请填写 Tavily API Key")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text("未启用")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                } header: {
                    Text("联网搜索（Tavily）")
                } footer: {
                    Text("开启且填写 Key 后将自动注册 web_search 只读工具（basic 深度，每次最多 5 条）；关闭或清空 Key 时自动卸载。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Toggle("流式打字机输出 (SSE)", isOn: $configStore.config.streamEnabled)
                        .tint(AppTheme.toggleTint)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("温度 (Temperature)")
                            Spacer()
                            Text(String(format: "%.1f", configStore.config.temperature))
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        Slider(value: $configStore.config.temperature, in: 0.0...1.5, step: 0.1)
                            .tint(AppTheme.toggleTint)
                    }

                    Stepper(
                        "最大循环轮数：\(configStore.config.maxLoopTurns)",
                        value: $configStore.config.maxLoopTurns,
                        in: 1...20
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isToolsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text("可用工具")
                                    .foregroundStyle(AppTheme.primaryText)
                                Spacer()
                                Text(toolRegistry.registeredCount > 0
                                     ? "\(toolRegistry.registeredCount)/2 个 · 已启用"
                                     : "0/2 个 · 未启用")
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(AppTheme.lemonBadgeBackground)
                                    .foregroundStyle(AppTheme.badgeText)
                                    .clipShape(Capsule())
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryText)
                                    .rotationEffect(.degrees(isToolsExpanded ? 90 : 0))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isToolsExpanded {
                            let searchDef = AgentWebSearchTool(apiKey: "").definition
                            let fetchDef = AgentWebFetchTool().definition
                            let extraDefs = toolRegistry.allDefinitions.filter {
                                $0.name != AgentWebSearchTool.toolName && $0.name != AgentWebFetchTool.toolName
                            }
                            VStack(spacing: 8) {
                                toolRowCard(
                                    definition: searchDef,
                                    isEnabled: $configStore.config.tavilyEnabled,
                                    note: configStore.config.tavilyEnabled && !configStore.isTavilyReady
                                        ? "需在上方填写 Tavily API Key 后生效"
                                        : (configStore.isTavilyReady ? nil : "未启用"),
                                    noteColor: configStore.config.tavilyEnabled && !configStore.isTavilyReady
                                        ? .orange
                                        : AppTheme.secondaryText
                                )
                                toolRowCard(
                                    definition: fetchDef,
                                    isEnabled: $configStore.config.webFetchEnabled,
                                    note: configStore.config.webFetchEnabled
                                        ? "每次确认网址后手机直接读取静态正文，不执行脚本或跟随重定向，无需搜索 Key。"
                                        : "未启用 · 开启后无需搜索 Key，按次确认读取静态网页。"
                                )
                                ForEach(extraDefs, id: \.name) { def in
                                    toolRowCard(definition: def, isEnabled: nil, note: nil)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("运行与 Harness 参数")
                } footer: {
                    Text(toolRegistry.registeredCount > 0
                        ? "当前已挂载 \(toolRegistry.registeredCount) 个工具，模型将按需自动调用。"
                        : "未启用任何工具时，发往模型的请求会自动省略 tools 字段。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Picker("新建会话默认提示词", selection: $configStore.config.defaultPromptTemplateId) {
                        ForEach(configStore.allPromptTemplates) { tpl in
                            Text(tpl.name).tag(tpl.id)
                        }
                    }

                    let selectedTemplate = configStore.resolvedDefaultPromptTemplate()
                    if selectedTemplate.id == AgentSystemPromptTemplate.customId {
                        Toggle("附带当前本地日期与时区", isOn: $configStore.config.includeRuntimeDateContext)
                            .tint(AppTheme.toggleTint)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("「自定义」提示词正文（可直接编辑）")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                            TextEditor(text: $configStore.config.systemPrompt)
                                .font(.caption)
                                .frame(minHeight: 130)
                        }

                        Button("恢复「自定义」为默认提示词") {
                            configStore.resetSystemPrompt()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("当前所选提示词正文")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Spacer()
                                Text(selectedTemplate.includeRuntimeDateContext ? "含日期与时区" : "不附带日期")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(AppTheme.lemonBadgeBackground)
                                    .foregroundStyle(AppTheme.badgeText)
                                    .clipShape(Capsule())
                            }

                            let bodyText = selectedTemplate.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            Text(bodyText.isEmpty ? "（空系统提示词：不发送任何 system 消息，保留模型原生输出）" : bodyText)
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(AppTheme.unselectedFill)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .padding(.vertical, 2)

                        if !selectedTemplate.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("复制到「自定义」并编辑") {
                                configStore.config.systemPrompt = selectedTemplate.prompt
                                configStore.config.includeRuntimeDateContext = selectedTemplate.includeRuntimeDateContext
                                configStore.config.defaultPromptTemplateId = AgentSystemPromptTemplate.customId
                            }
                        }
                    }

                    DisclosureGroup("查看完整拼装效果（含运行环境）", isExpanded: $showPromptPreview) {
                        Text(previewedSystemPrompt)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .textSelection(.enabled)
                            .padding(.vertical, 4)
                    }
                } header: {
                    Text("系统提示词")
                } footer: {
                    Text("仅对新开启或尚未发消息的会话生效；已开始对话的会话会永久保留创建时锁定的系统提示词。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    HStack {
                        Text("Agent 会话占用空间")
                        Spacer()
                        Text(storageSizeText)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Button("清空所有 Agent 会话", role: .destructive) {
                        showClearAlert = true
                    }
                } header: {
                    Text("独立存储管理")
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background {
                SeaSaltBackgroundView()
                FormTapToDismissKeyboardView()
            }
            .navigationTitle("Agent 独立配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") {
                        dismissKeyboard()
                    }
                }
            }
            .onAppear {
                apiKeyInput = configStore.currentAPIKey
                tavilyKeyInput = configStore.tavilyAPIKey
                storageSizeText = sessionStore.storageSizeText()
                onSyncTools()
            }
            .onChange(of: apiKeyInput) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != configStore.currentAPIKey {
                    configStore.updateAPIKey(newValue)
                }
            }
            .onChange(of: tavilyKeyInput) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != configStore.tavilyAPIKey {
                    configStore.updateTavilyAPIKey(newValue)
                    onSyncTools()
                }
            }
            .onChange(of: configStore.config.tavilyEnabled) { _, _ in
                onSyncTools()
            }
            .onChange(of: configStore.config.webFetchEnabled) { _, _ in
                onSyncTools()
            }
            .onChange(of: configStore.config.defaultPromptTemplateId) { _, _ in
                sessionStore.applyPromptTemplateToCurrentEmptySession(configStore.resolvedDefaultPromptTemplate())
            }
            .onChange(of: configStore.config.systemPrompt) { _, _ in
                if configStore.config.defaultPromptTemplateId == AgentSystemPromptTemplate.customId {
                    sessionStore.applyPromptTemplateToCurrentEmptySession(configStore.resolvedDefaultPromptTemplate())
                }
            }
            .onChange(of: configStore.config.includeRuntimeDateContext) { _, _ in
                if configStore.config.defaultPromptTemplateId == AgentSystemPromptTemplate.customId {
                    sessionStore.applyPromptTemplateToCurrentEmptySession(configStore.resolvedDefaultPromptTemplate())
                }
            }
            .alert("确定清空所有会话？", isPresented: $showClearAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    sessionStore.clearAllSessions(using: configStore.resolvedDefaultPromptTemplate())
                    storageSizeText = sessionStore.storageSizeText()
                }
            } message: {
                Text("这只会删除 Agent 独立存储的历史对话，不会影响书架、词本与翻译数据。")
            }
        }
    }

    private var previewedSystemPrompt: String {
        let tpl = configStore.resolvedDefaultPromptTemplate()
        let built = promptBuilder.buildPrompt(
            context: AgentPromptContext(
                basePrompt: tpl.prompt,
                includeRuntimeDateContext: tpl.includeRuntimeDateContext,
                toolsSnapshot: toolRegistry.makeSnapshot(),
                compactedSummary: nil
            )
        )
        return built.isEmpty ? "（空白：不发送任何系统提示词）" : built
    }

    @ViewBuilder
    private func toolRowCard(
        definition: AgentToolDefinition,
        isEnabled: Binding<Bool>?,
        note: String?,
        noteColor: Color = AppTheme.secondaryText
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(definition.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(definition.name)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(AppTheme.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.cardBackground)
                    .clipShape(Capsule())
                Text(definition.effect == .readOnly ? "只读" : "变更")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.softPillBackground)
                    .foregroundStyle(AppTheme.badgeText)
                    .clipShape(Capsule())
                Spacer()
                if let isEnabled {
                    Toggle("启用\(definition.displayName)", isOn: isEnabled)
                        .labelsHidden()
                        .tint(AppTheme.toggleTint)
                        .controlSize(.small)
                }
            }
            if !definition.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(definition.description)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(noteColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private func runConnectionTest() async {
        isTesting = true
        testResultText = ""
        defer { isTesting = false }

        do {
            let res = try await llmClient.testConnection(
                config: configStore.config,
                apiKey: apiKeyInput
            )
            testSucceeded = true
            testResultText = "✓ \(res.model) · \(res.latencyMs)ms"
        } catch {
            testSucceeded = false
            testResultText = error.localizedDescription
        }
    }
}

private struct FormTapToDismissKeyboardView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> KeyboardDismissProbeView {
        let view = KeyboardDismissProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttach = { [weak coordinator = context.coordinator] probe in
            coordinator?.attachIfNeeded(from: probe)
        }
        return view
    }

    func updateUIView(_ uiView: KeyboardDismissProbeView, context: Context) {
        uiView.onAttach = { [weak coordinator = context.coordinator] probe in
            coordinator?.attachIfNeeded(from: probe)
        }
        if uiView.window != nil {
            context.coordinator.attachIfNeeded(from: uiView)
        }
    }

    static func dismantleUIView(_ uiView: KeyboardDismissProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class KeyboardDismissProbeView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onAttach?(self)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var attachedView: UIView?
        private weak var tapRecognizer: UITapGestureRecognizer?

        func attachIfNeeded(from probeView: UIView) {
            guard let targetView = enclosingView(from: probeView) else { return }
            if attachedView === targetView, tapRecognizer != nil {
                return
            }
            detach()
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            targetView.addGestureRecognizer(tap)
            attachedView = targetView
            tapRecognizer = tap
        }

        func detach() {
            if let tap = tapRecognizer, let view = attachedView {
                view.removeGestureRecognizer(tap)
            }
            tapRecognizer = nil
            attachedView = nil
        }

        @objc private func handleTap() {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var current: UIView? = touch.view
            while let view = current {
                if view is UITextField || view is UITextView || view is UIControl {
                    return false
                }
                current = view.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private func enclosingView(from view: UIView) -> UIView? {
            var responder: UIResponder? = view
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    return vc.view
                }
                responder = next
            }
            return view.window
        }
    }
}
