import SwiftUI

/// Agent 设置页的「可用工具」折叠面板（拆分自 AgentSettingsView 以控制单文件体积）。
struct AgentSettingsToolsSection: View {
    @ObservedObject var configStore: AgentConfigStore
    @ObservedObject var toolRegistry: AgentToolRegistry
    @Binding var isExpanded: Bool

    private static let builtInToolNames: Set<String> = [
        AgentWebSearchTool.toolName,
        AgentWebFetchTool.toolName,
        AgentListAlarmsTool.toolName,
        AgentSetAlarmTool.toolName,
        AgentCancelAlarmTool.toolName,
        AgentZLibrarySearchTool.toolName,
        AgentZLibraryDownloadTool.toolName,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("可用工具")
                        .foregroundStyle(AppTheme.primaryText)
                    Spacer()
                    let totalCount = Self.builtInToolNames.count
                    Text(toolRegistry.registeredCount > 0
                         ? "\(toolRegistry.registeredCount)/\(totalCount) 个 · 已启用"
                         : "0/\(totalCount) 个 · 未启用")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.lemonBadgeBackground)
                        .foregroundStyle(AppTheme.badgeText)
                        .clipShape(Capsule())
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                let searchDef = AgentWebSearchTool(apiKey: "").definition
                let fetchDef = AgentWebFetchTool().definition
                let extraDefs = toolRegistry.allDefinitions.filter {
                    !Self.builtInToolNames.contains($0.name)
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
                    alarmToolGroupCard
                    toolRowCard(
                        definition: AgentZLibrarySearchTool.spec,
                        isEnabled: $configStore.config.zLibrarySearchEnabled,
                        note: "使用应用设置中的 Z-Library 地址和书架登录状态。书目信息会发送给当前模型。"
                    )
                    toolRowCard(
                        definition: AgentZLibraryDownloadTool.spec,
                        isEnabled: $configStore.config.zLibraryDownloadEnabled,
                        note: "需先在本会话搜书。导入私人书架，不会自动缓存到手机。"
                    )
                    if configStore.config.zLibraryDownloadEnabled {
                        Toggle("下载免确认（所有会话）", isOn: alwaysAllowedBinding([AgentZLibraryDownloadTool.toolName]))
                            .font(.caption)
                            .tint(AppTheme.toggleTint)
                    }
                    ForEach(extraDefs, id: \.name) { def in
                        toolRowCard(definition: def, isEnabled: nil, note: nil)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var alarmToolGroupCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("系统闹钟（AlarmKit）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text("3 个")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(AppTheme.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.cardBackground)
                    .clipShape(Capsule())
                Text("读/变更")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.softPillBackground)
                    .foregroundStyle(AppTheme.badgeText)
                    .clipShape(Capsule())
                Spacer()
                Toggle("启用系统闹钟", isOn: $configStore.config.alarmEnabled)
                    .labelsHidden()
                    .tint(AppTheme.toggleTint)
                    .controlSize(.small)
            }
            Text("提供 list_alarms（只读）、set_alarm 与 cancel_alarm（创建和取消需确认），可设延时、指定日期及每日/每周重复闹钟。")
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(alarmStatusNote)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if configStore.config.alarmEnabled {
                Divider()
                    .padding(.vertical, 2)
                Toggle("免确认直接执行（所有会话）", isOn: alwaysAllowedBinding([
                    AgentSetAlarmTool.toolName, AgentCancelAlarmTool.toolName
                ]))
                    .font(.caption)
                    .tint(AppTheme.toggleTint)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func alwaysAllowedBinding(_ names: [String]) -> Binding<Bool> {
        return Binding(
            get: {
                names.allSatisfy { configStore.config.alwaysAllowedTools.contains($0) }
            },
            set: { enabled in
                if enabled {
                    for name in names where !configStore.config.alwaysAllowedTools.contains(name) {
                        configStore.config.alwaysAllowedTools.append(name)
                    }
                } else {
                    configStore.config.alwaysAllowedTools.removeAll { names.contains($0) }
                }
            }
        )
    }

    private var alarmStatusNote: String {
        if configStore.config.alarmEnabled {
            return "已启用 · 需 iOS 26+，首次调用将申请系统闹钟权限；仅管理 WPA 自身创建的闹钟，不含苹果「时钟」App 原有闹钟。"
        }
        return "未启用 · 开启后需 iOS 26+，首次调用将申请系统闹钟权限。"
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
}
