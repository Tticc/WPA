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
        switch variant {
        case "A":
            // Known-bad baseline: BubbleNoFooter (no ScrollView, no footerBar)
            BubbleNoFooter(message: msg)
        case "B":
            // Drop @Environment(\.colorScheme) only
            BubbleNoEnv(message: msg)
        case "C":
            // Drop @State only
            BubbleNoState(message: msg)
        case "D":
            // Drop outer if/else if message.role only
            BubbleNoRoleIf(message: msg)
        case "E":
            // Drop all inner ifs only (keep @Environment, @State, outer role if)
            BubbleNoInnerIfs(message: msg)
        case "F":
            // Bare struct wrapper around card + AgentMarkdownView (no env, no state, no ifs)
            BareCard(content: lines)
        case "G":
            // Only inner `if !content.isEmpty` (no env, no state, no role if)
            OnlyIfContent(content: lines)
        default:
            // Only outer `if/else if message.role` (no env, no state, no inner ifs)
            OnlyRoleIf(message: msg)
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
