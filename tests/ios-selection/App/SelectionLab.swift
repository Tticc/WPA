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
        case "A": Text(verbatim: sentence).textSelection(.enabled)
        case "B": Text(AttributedString(sentence)).textSelection(.enabled)
        case "C":
            Text((try? AttributedString(markdown: sentence)) ?? AttributedString(sentence))
                .textSelection(.enabled)
        case "D": AgentMarkdownView(text: sentence)
        case "E":
            Text(AgentMarkdownView.makeInlineAttributedString(sentence))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        case "F":
            Text(AgentMarkdownView.makeInlineAttributedString(lines)).textSelection(.enabled)
        case "G":
            ScrollView {
                LazyVStack(alignment: .leading) {
                    AgentMessageBubble(message: AgentMessage(role: .assistant, content: lines))
                }.padding(.top, 100)
            }
        default: AgentMarkdownView(text: lines)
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
