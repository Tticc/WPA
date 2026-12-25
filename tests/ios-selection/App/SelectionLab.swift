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

    @ViewBuilder private func cardBox<Footer: View>(@ViewBuilder footer: () -> Footer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentMarkdownView(text: lines)
            footer()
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

    private var footerBarClone: some View {
        VStack(spacing: 8) {
            Divider()
                .overlay(AppTheme.cardBorder)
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

    @ViewBuilder private var sample: some View {
        switch variant {
        case "A":
            // Known-bad baseline: production AgentMessageBubble (no ScrollView)
            AgentMessageBubble(message: AgentMessage(role: .assistant, content: lines))
        case "B":
            // Exact AgentMessageBubble assistant branch minus footerBar
            BubbleNoFooter(message: AgentMessage(role: .assistant, content: lines))
        case "C":
            // Card + Divider only
            cardBox { Divider().overlay(AppTheme.cardBorder) }
        case "D":
            // Card + sibling Text only
            cardBox { Text("footer").font(.caption2).foregroundStyle(AppTheme.secondaryText) }
        case "E":
            // Card + HStack + Spacer + Text (no Button, no Divider)
            cardBox {
                HStack(spacing: 12) {
                    Spacer()
                    Text("footer").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
            }
        case "F":
            // Card + plain Button("复制") (default style, no Label, no Divider)
            cardBox { Button("复制") {} }
        case "G":
            // Card + Button(Label) with .buttonStyle(.plain) (no Divider, no HStack/Spacer)
            cardBox {
                Button {} label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }
        default:
            // Card + exact footerBar clone
            cardBox { footerBarClone }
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
