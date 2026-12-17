import SwiftUI
import UIKit

struct AgentMessageBubble: View {
    @Environment(\.colorScheme) private var colorScheme

    let message: AgentMessage
    var isStreaming: Bool = false
    var allowAutoCollapseReasoning: Bool = true
    var canRetry: Bool = false
    var onRetry: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil

    @State private var isReasoningExpanded: Bool = false
    @State private var hasUserToggledReasoning: Bool = false
    @State private var copied: Bool = false

    private var userBubbleBackground: Color {
        colorScheme == .dark ? AppTheme.softPillBackground : AppTheme.primaryText
    }

    private var userBubbleForeground: Color {
        colorScheme == .dark ? AppTheme.primaryText : Color.white
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(message.content)
                    .font(.subheadline)
                    .foregroundStyle(userBubbleForeground)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(userBubbleBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contextMenu {
                        if let onEdit {
                            Button(action: onEdit) {
                                Label("编辑并重新提问", systemImage: "pencil")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = message.content
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                    }
            }
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                if !message.reasoning.isEmpty {
                    reasoningSection
                }

                if !message.toolTraces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolTraces) { trace in
                            AgentToolTraceRow(trace: trace)
                        }
                    }
                }

                if !message.content.isEmpty {
                    AgentMarkdownView(text: message.content)
                } else if isStreaming && message.reasoning.isEmpty && message.toolTraces.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在连接模型...")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .padding(.vertical, 2)
                }

                if isStreaming {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(AppTheme.toggleTint)
                            .frame(width: 6, height: 6)
                        Text("生成中")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                } else {
                    footerBar
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.cardBorder, lineWidth: 1)
            )
        }
    }

    private var reasoningSection: some View {
        let isThinkingNow = isStreaming && message.content.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                hasUserToggledReasoning = true
                withAnimation(.easeInOut(duration: 0.16)) {
                    isReasoningExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.toggleTint)
                        .frame(width: 6, height: 6)
                    if isThinkingNow {
                        Text("思考中...")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    } else if let sec = message.reasoningDurationSeconds {
                        Text(String(format: "已思考 · %.1fs", sec))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    } else {
                        Text("思考过程")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: isReasoningExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isReasoningExpanded {
                Divider()
                    .overlay(AppTheme.cardBorder)
                Text(message.reasoning)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
        }
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
        .onAppear {
            syncInitialReasoningExpansion()
        }
        .onChange(of: isStreaming) { _, _ in
            hasUserToggledReasoning = false
            syncInitialReasoningExpansion()
        }
        .onChange(of: message.content.isEmpty) { _, isEmpty in
            if isStreaming && !isEmpty && !hasUserToggledReasoning && allowAutoCollapseReasoning {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isReasoningExpanded = false
                }
            }
        }
    }

    private func syncInitialReasoningExpansion() {
        guard !hasUserToggledReasoning else { return }
        if isStreaming && message.content.isEmpty && !message.reasoning.isEmpty {
            isReasoningExpanded = true
        }
    }

    private var footerBar: some View {
        VStack(spacing: 8) {
            Divider()
                .overlay(AppTheme.cardBorder)
            HStack(spacing: 12) {
                if let modelName = message.modelName, !modelName.isEmpty {
                    Text(modelName)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                }
                if let usage = message.usage {
                    Text("\(usage.totalTokens) tok")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if message.isIncomplete {
                    Text("已中断")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.lemonBadgeBackground)
                        .foregroundStyle(AppTheme.badgeText)
                        .clipShape(Capsule())
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = message.content
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(copied ? AppTheme.positiveText : AppTheme.secondaryText)
                }
                .buttonStyle(.plain)

                if canRetry, let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        Label(
                            message.isIncomplete ? "继续生成" : "重试",
                            systemImage: message.isIncomplete ? "play.fill" : "arrow.clockwise"
                        )
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(message.isIncomplete ? AppTheme.positiveText : AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct AgentToolTraceRow: View {
    let trace: AgentToolCallTrace
    @State private var expanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                    Text(trace.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    Spacer()
                    if let ms = trace.durationMs {
                        Text("\(ms)ms")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .buttonStyle(.plain)

            if expanded {
                Divider()
                    .overlay(AppTheme.cardBorder)
                VStack(alignment: .leading, spacing: 4) {
                    Text("参数：\(trace.arguments)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryText)
                    if !trace.resultPreview.isEmpty {
                        Text("结果：\(trace.resultPreview)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch trace.status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.positiveText)
        case .failed, .denied:
            Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

struct AgentApprovalCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    let approval: AgentPendingApproval
    let onChoice: (AgentUserApprovalChoice) -> Void

    private var primaryActionBg: Color {
        colorScheme == .dark ? AppTheme.softPillBackground : AppTheme.primaryText
    }

    private var primaryActionFg: Color {
        colorScheme == .dark ? AppTheme.primaryText : Color.white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(AppTheme.primaryText)
                Text("请求执行操作 · \(approval.displayName)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
            }

            if approval.toolName == AgentWebFetchTool.toolName {
                Text("手机将直接访问以下网址，网页正文将发送给当前模型。请核对域名及参数。")
                    .font(.caption)
                ScrollView {
                    Text(verbatim: approval.argumentsPreview)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 100)
            } else if !approval.argumentsPreview.isEmpty && approval.argumentsPreview != "{}" {
                Text("参数：\(approval.argumentsPreview)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(4)
            }

            HStack(spacing: 8) {
                Button {
                    onChoice(.allowOnce)
                } label: {
                    Text("允许一次")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(primaryActionBg)
                        .foregroundStyle(primaryActionFg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                if approval.toolName != AgentWebFetchTool.toolName {
                    Button {
                        onChoice(.allowForSession)
                    } label: {
                        Text("本会话允许")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(AppTheme.cardBackground)
                            .foregroundStyle(AppTheme.primaryText)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(AppTheme.cardBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onChoice(.deny)
                } label: {
                    Text("拒绝")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(AppTheme.softPillBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.softPillBorder, lineWidth: 1)
        )
    }
}

// MARK: - 轻量结构化 Markdown 渲染（保留换行与代码块）

struct AgentMarkdownView: View {
    let text: String

    private enum Block: Identifiable {
        case text(id: Int, content: String)
        case code(id: Int, language: String, content: String)

        var id: Int {
            switch self {
            case .text(let id, _): return id
            case .code(let id, _, _): return id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(parseBlocks()) { block in
                switch block {
                case .text(_, let content):
                    AgentMarkdownLinesView(text: content)
                case .code(_, let language, let code):
                    AgentCodeBlockView(language: language, code: code)
                }
            }
        }
    }

    private func parseBlocks() -> [Block] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [Block] = []
        var textBuffer: [String] = []
        var codeBuffer: [String] = []
        var codeLang = ""
        var inCode = false
        var nextId = 0

        func flushText() {
            guard !textBuffer.isEmpty else { return }
            blocks.append(.text(id: nextId, content: textBuffer.joined(separator: "\n")))
            nextId += 1
            textBuffer.removeAll()
        }

        func flushCode() {
            blocks.append(.code(id: nextId, language: codeLang, content: codeBuffer.joined(separator: "\n")))
            nextId += 1
            codeBuffer.removeAll()
            codeLang = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushText()
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else if inCode {
                codeBuffer.append(line)
            } else {
                textBuffer.append(line)
            }
        }

        if inCode {
            flushCode()
        } else {
            flushText()
        }
        return blocks
    }
}

private struct AgentMarkdownLinesView: View {
    let text: String

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                renderLine(rawLine)
            }
        }
    }

    @ViewBuilder
    private func renderLine(_ rawLine: String) -> some View {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer()
                .frame(height: 4)
        } else if trimmed.hasPrefix("### ") {
            inlineText(String(trimmed.dropFirst(4)))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.top, 2)
        } else if trimmed.hasPrefix("## ") {
            inlineText(String(trimmed.dropFirst(3)))
                .font(.headline.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.top, 4)
        } else if trimmed.hasPrefix("# ") {
            inlineText(String(trimmed.dropFirst(2)))
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.top, 4)
        } else if trimmed.hasPrefix("> ") {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(AppTheme.toggleTint)
                    .frame(width: 3)
                inlineText(String(trimmed.dropFirst(2)))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .padding(.vertical, 2)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AppTheme.secondaryText)
                inlineText(String(trimmed.dropFirst(2)))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
            }
        } else {
            inlineText(rawLine)
                .font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
        }
    }

    private func inlineText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attr = try? AttributedString(markdown: source, options: options) {
            return Text(attr)
        }
        return Text(source)
    }
}

private struct AgentCodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Text(copied ? "已复制" : "复制代码")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(copied ? AppTheme.positiveText : AppTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()
                .overlay(AppTheme.cardBorder)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(AppTheme.primaryText)
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(AppTheme.unselectedFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }
}
