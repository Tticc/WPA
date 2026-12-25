import SwiftUI

@main
struct SelectionLab: App {
    var body: some Scene { WindowGroup { Sample() } }
}

private struct Sample: View {
    let variant = ProcessInfo.processInfo.environment["VARIANT"] ?? "A"
    let sentence = "母乳亲喂按需喂养，不必强求奶量。"
    @State private var copied = "waiting"

    private var lines: String { "上方正文\n\n" + sentence + "\n\n下方正文" }

    @ViewBuilder private var sample: some View {
        let msg = AgentMessage(role: .assistant, content: lines)
        let richMsg = AgentMessage(
            role: .assistant,
            content: lines,
            reasoning: "思考内容",
            toolTraces: [
                AgentToolCallTrace(
                    id: "t1",
                    name: "web_search",
                    displayName: "网页搜索",
                    arguments: "{}",
                    resultPreview: "ok",
                    status: .succeeded,
                    durationMs: 12
                )
            ]
        )
        switch variant {
        case "A":
            // Plain Text inside `if !content.isEmpty` inside BareCard
            VStack(alignment: .leading, spacing: 10) {
                if !lines.isEmpty {
                    Text(verbatim: sentence).textSelection(.enabled)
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
        case "B":
            // Explicit `else { EmptyView() }` around AgentMarkdownView
            VStack(alignment: .leading, spacing: 10) {
                if !lines.isEmpty {
                    AgentMarkdownView(text: lines)
                } else {
                    EmptyView()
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
        case "C":
            // `if !content.isEmpty` with NO outer VStack (Group only)
            Group {
                if !lines.isEmpty {
                    AgentMarkdownView(text: lines)
                }
            }
        case "D":
            // `if !content.isEmpty` inside bare VStack (no card padding/bg/clip/overlay)
            VStack(alignment: .leading, spacing: 10) {
                if !lines.isEmpty {
                    AgentMarkdownView(text: lines)
                }
            }
        case "E":
            // Proposed production fix inside ScrollView + LazyVStack (no `if` wrapping AgentMarkdownView)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    BubbleFixed(message: msg)
                }.padding(.top, 100)
            }
        case "F":
            // Proposed production fix with reasoning + toolTraces siblings above content
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    BubbleFixed(message: richMsg)
                }.padding(.top, 60)
            }
        case "G":
            // Known-bad OnlyIfContent with `.fixedSize(horizontal: false, vertical: true)`
            VStack(alignment: .leading, spacing: 10) {
                if !lines.isEmpty {
                    AgentMarkdownView(text: lines)
                        .fixedSize(horizontal: false, vertical: true)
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
        default:
            // Proposed production fix with `if !content.isEmpty` replaced by `opacity` / direct AgentMarkdownView AND user sibling message in ForEach
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach([AgentMessage(role: .user, content: "提问"), msg]) { item in
                        BubbleFixed(message: item)
                    }
                }.padding(.top, 40)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("Selection " + variant)
            sample.font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
                .frame(maxWidth: .infinity, minHeight: 320, maxHeight: 320, alignment: .leading)
            Spacer()
            Button("Read clipboard") {
                let value = UIPasteboard.general.string ?? ""
                copied = !value.isEmpty && lines.contains(value) ? value : "missing"
            }
            Text(copied).accessibilityIdentifier("result")
        }
        .padding(24)
        .tint(AppTheme.primaryText)
        .preferredColorScheme(.light)
        .onAppear { UIPasteboard.general.string = "" }
    }
}

private struct BubbleFixed: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: AgentMessage
    var isStreaming: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                if !message.reasoning.isEmpty {
                    Text(message.reasoning)
                }
                if !message.toolTraces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolTraces) { trace in
                            Text(trace.displayName)
                        }
                    }
                }
                AgentMarkdownView(text: message.content)
                if message.content.isEmpty && isStreaming && message.reasoning.isEmpty && message.toolTraces.isEmpty {
                    ProgressView()
                }
                if isStreaming {
                    Text("生成中")
                } else {
                    VStack(spacing: 8) {
                        Divider().overlay(AppTheme.cardBorder)
                        HStack(spacing: 12) {
                            Spacer()
                            Button {} label: {
                                Label("复制", systemImage: "doc.on.doc")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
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
}

private struct BubbleNoFooter: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: AgentMessage
    var isStreaming: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                if !message.reasoning.isEmpty {
                    Text(message.reasoning)
                }
                if !message.toolTraces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolTraces) { trace in
                            Text(trace.displayName)
                        }
                    }
                }
                if !message.content.isEmpty {
                    AgentMarkdownView(text: message.content)
                } else if isStreaming {
                    ProgressView()
                }
                if isStreaming {
                    Text("生成中")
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
}

private struct BubbleNoEnv: View {
    let message: AgentMessage
    var isStreaming: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                if !message.reasoning.isEmpty {
                    Text(message.reasoning)
                }
                if !message.toolTraces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolTraces) { trace in
                            Text(trace.displayName)
                        }
                    }
                }
                if !message.content.isEmpty {
                    AgentMarkdownView(text: message.content)
                } else if isStreaming {
                    ProgressView()
                }
                if isStreaming {
                    Text("生成中")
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
}

private struct BubbleNoState: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: AgentMessage
    var isStreaming: Bool = false

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                if !message.reasoning.isEmpty {
                    Text(message.reasoning)
                }
                if !message.toolTraces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolTraces) { trace in
                            Text(trace.displayName)
                        }
                    }
                }
                if !message.content.isEmpty {
                    AgentMarkdownView(text: message.content)
                } else if isStreaming {
                    ProgressView()
                }
                if isStreaming {
                    Text("生成中")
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
}

private struct BubbleNoRoleIf: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: AgentMessage
    var isStreaming: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !message.reasoning.isEmpty {
                Text(message.reasoning)
            }
            if !message.toolTraces.isEmpty {
                VStack(spacing: 6) {
                    ForEach(message.toolTraces) { trace in
                        Text(trace.displayName)
                    }
                }
            }
            if !message.content.isEmpty {
                AgentMarkdownView(text: message.content)
            } else if isStreaming {
                ProgressView()
            }
            if isStreaming {
                Text("生成中")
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

private struct BubbleNoInnerIfs: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: AgentMessage
    var isStreaming: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                AgentMarkdownView(text: message.content)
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
}

private struct BareCard: View {
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentMarkdownView(text: content)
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

private struct OnlyIfContent: View {
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !content.isEmpty {
                AgentMarkdownView(text: content)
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

private struct OnlyRoleIf: View {
    let message: AgentMessage

    var body: some View {
        if message.role == .user {
            Text(message.content)
        } else if message.role == .assistant {
            VStack(alignment: .leading, spacing: 10) {
                AgentMarkdownView(text: message.content)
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
}
