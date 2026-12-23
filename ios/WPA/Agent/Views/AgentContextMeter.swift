import Combine
import SwiftUI

struct AgentContextMeter: View {
    @ObservedObject var runner: AgentRunner
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var configStore: AgentConfigStore
    let draft: String
    let editing: Bool

    @State private var showingDetails = false
    @State private var historyTokens = 0
    @State private var cumulative = ""

    private var used: Int {
        historyTokens + AgentSession.estimateTokens(for: draft) + AgentSession.estimateTokens(for: runner.streamingContent)
    }

    private var fraction: Double { Double(used) / Double(AgentContextCompactor.limit) }
    private var percentage: String { "\(Int(fraction * 100))%" }
    private var tint: Color {
        if fraction >= 0.8 { return .red }
        if fraction >= 0.75 { return .orange }
        if fraction >= 0.6 { return .yellow }
        return AppTheme.positiveText
    }

    private func ring(_ size: CGFloat) -> some View {
        ZStack {
            Circle().stroke(AppTheme.cardBorder, lineWidth: size / 9)
            Circle().trim(from: 0, to: CGFloat(min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: size / 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }

    var body: some View {
        HStack {
            Text(cumulative)
                .font(.system(size: 10.5, design: .monospaced))
                .lineLimit(1)
            Spacer()
            Button {
                showingDetails = true
            } label: {
                HStack(spacing: 6) {
                    ring(15)
                    if runner.compressionFailed {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Text("≈\(percentage)").font(.caption2.monospacedDigit())
                }
                .frame(minWidth: 64, minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上下文已用约 \(percentage)，查看详情")
            .sheet(isPresented: $showingDetails) { details }
        }
        .foregroundStyle(AppTheme.secondaryText)
        // 仅在历史或配置改变时重新统计长会话，不在每个流式片段到达时重算。
        .onChange(of: sessionStore.currentSession.updatedAt, initial: true) { _, _ in refresh() }
        .onChange(of: sessionStore.currentSession.compactedThroughID) { _, _ in refresh() }
        .onChange(of: sessionStore.currentSession.id) { _, _ in
            showingDetails = false
            refresh()
        }
        .onChange(of: configStore.config) { _, _ in refresh() }
        .onReceive(runner.toolRegistry.$registeredCount.removeDuplicates()) { _ in refresh() }
    }

    private func refresh() {
        let session = sessionStore.currentSession
        cumulative = session.tokenStats.formattedSummary
        historyTokens = runner.contextUsage(session, config: configStore.config)
    }

    private var details: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ring(78).overlay { Text(percentage).font(.headline.monospacedDigit()) }
                        .padding(.vertical, 8)
                    Text("约 \(used.formatted()) / \(AgentContextCompactor.limit.formatted()) tokens")
                        .font(.subheadline.monospacedDigit())
                    Divider()
                    LabeledContent("总预算剩余", value: "约 \(max(0, AgentContextCompactor.limit - used).formatted()) tokens")
                    LabeledContent("可追加输入", value: "约 \(max(0, AgentContextCompactor.inputLimit - used).formatted()) tokens")
                    if !draft.isEmpty {
                        LabeledContent("其中草稿", value: "约 \(AgentSession.estimateTokens(for: draft).formatted()) tokens")
                    }
                    LabeledContent("自动压缩", value: "达到 80% 时尝试降至 25%")
                    LabeledContent("已压缩次数", value: String(sessionStore.currentSession.compactionCount))
                    if !runner.compressionNotice.isEmpty {
                        Text(runner.compressionNotice)
                            .foregroundStyle(runner.compressionFailed ? Color.orange : AppTheme.primaryText)
                    }
                    Button {
                        runner.compress(sessionStore: sessionStore, configStore: configStore)
                    } label: {
                        Label(runner.isCompacting ? "正在压缩…" : (runner.compressionFailed ? "重新压缩" : "立即压缩上下文"),
                              systemImage: "arrow.down.right.and.arrow.up.left")
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(runner.isRunning || editing || !runner.canCompact(sessionStore.currentSession) || !configStore.hasValidConfiguration)
                    Text("WPA 在 128K 中预留 8K 用于输出。手动压缩目标为当前用量的 20%，不含草稿。保留最近一轮和全部原始记录。摘要最多请求 \(AgentSummaryBudget.limit) 次，可能产生费用。失败时保留原上下文。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
            }
            .navigationTitle("上下文使用情况")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingDetails = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
