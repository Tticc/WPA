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
        switch variant {
        case "A":
            // Baseline reproducing reversal: ScrollView + LazyVStack + AgentMessageBubble
            ScrollView {
                LazyVStack(alignment: .leading) {
                    AgentMessageBubble(message: AgentMessage(role: .assistant, content: lines))
                }.padding(.top, 100)
            }
        case "B":
            // Swap LazyVStack -> VStack (keep ScrollView + AgentMessageBubble)
            ScrollView {
                VStack(alignment: .leading) {
                    AgentMessageBubble(message: AgentMessage(role: .assistant, content: lines))
                }.padding(.top, 100)
            }
        case "C":
            // Drop ScrollView and LazyVStack (keep AgentMessageBubble only)
            AgentMessageBubble(message: AgentMessage(role: .assistant, content: lines))
        case "D":
            // Keep ScrollView + LazyVStack, drop AgentMessageBubble wrapper
            ScrollView {
                LazyVStack(alignment: .leading) {
                    AgentMarkdownView(text: lines)
                }.padding(.top, 100)
            }
        case "E":
            // Minimal ScrollView + LazyVStack + plain Text
            ScrollView {
                LazyVStack(alignment: .leading) {
                    Text(verbatim: sentence).textSelection(.enabled)
                }.padding(.top, 100)
            }
        case "F":
            // Minimal ScrollView + VStack + plain Text
            ScrollView {
                VStack(alignment: .leading) {
                    Text(verbatim: sentence).textSelection(.enabled)
                }.padding(.top, 100)
            }
        case "G":
            // Bubble card styling without ScrollView or footerBar
            VStack(alignment: .leading, spacing: 10) {
                AgentMarkdownView(text: lines)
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
            // Known-good baseline: bare AgentMarkdownView
            AgentMarkdownView(text: lines)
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
