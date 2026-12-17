import SwiftUI

struct AgentComposerBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var runner: AgentRunner
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var configStore: AgentConfigStore
    @Binding var editingMessage: AgentMessage?
    @Binding var isAutoScrollEnabled: Bool
    var isInputFocused: FocusState<Bool>.Binding
    @State private var inputText = ""
    @State private var editText = ""
    @State private var confirmTruncation = false

    private var isEditing: Bool { editingMessage != nil || runner.delivery.editingID != nil }
    private var text: Binding<String> { isEditing ? $editText : $inputText }
    private var canSend: Bool { !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showStop: Bool { runner.isRunning && !canSend }
    private var sendButtonBackground: Color {
        if showStop { return .red }
        return colorScheme == .dark ? AppTheme.softPillBackground : AppTheme.primaryText
    }
    private var sendButtonForeground: Color {
        showStop || colorScheme == .light ? .white : AppTheme.primaryText
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(AppTheme.cardBorder)

            VStack(spacing: 4) {
                if !sessionStore.currentSession.queuedMessages.isEmpty {
                    AgentMessageQueueView(
                        messages: sessionStore.currentSession.queuedMessages,
                        running: runner.isRunning,
                        delivery: runner.delivery,
                        onSend: { ids in
                            isAutoScrollEnabled = true
                            runner.sendQueued(ids, sessionStore: sessionStore, configStore: configStore)
                        },
                        onEdit: { item in
                            editText = item.content
                            runner.delivery.editingID = item.id
                            isInputFocused.wrappedValue = true
                        },
                        onDelete: { id in
                            runner.delivery.automatic.remove(id)
                            sessionStore.currentSession.queuedMessages.removeAll { $0.id == id }
                            sessionStore.saveCurrentSession()
                        }
                    )
                    .disabled(isEditing)
                }

                if isEditing {
                    HStack {
                        Label(editingMessage == nil ? "编辑待发送消息" : "编辑并重新提问", systemImage: "pencil")
                        Spacer()
                        Button("取消", action: endEditing)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("给 Agent 发消息...", text: text, axis: .vertical)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1...5)
                        .focused(isInputFocused)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)

                    Button {
                        if showStop {
                            runner.stop()
                        } else if let message = editingMessage,
                                  sessionStore.currentSession.hasLaterQuestion(after: message.id) {
                            confirmTruncation = true
                        } else {
                            submit()
                        }
                    } label: {
                        Image(systemName: showStop ? "stop.fill" : (runner.delivery.editingID == nil ? "arrow.up" : "checkmark"))
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(sendButtonBackground.opacity((showStop || canSend) ? 1.0 : 0.35))
                            .foregroundStyle(sendButtonForeground)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!showStop && !canSend)
                    .accessibilityLabel(buttonLabel)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(AppTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                )

                Text(sessionStore.currentSession.tokenStats.formattedSummary)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.secondaryText.opacity(0.85))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 5)
            .background(AppTheme.barGlassBackground)
        }
        .onChange(of: editingMessage?.id) { _, _ in
            guard let message = editingMessage else { return }
            editText = message.content
            isInputFocused.wrappedValue = true
        }
        .alert("替换问题并移除后续对话？", isPresented: $confirmTruncation) {
            Button("取消", role: .cancel) {}
            Button("重新提问", role: .destructive, action: submit)
        } message: {
            Text("原回答和之后的所有问答将被移除，无法撤销。待发送消息会保留。")
        }
    }

    private var buttonLabel: String {
        if showStop { return "停止生成" }
        if runner.delivery.editingID != nil { return "保存修改" }
        if editingMessage != nil { return "重新提问" }
        return runner.isRunning ? "加入待发送队列" : "发送"
    }

    private func endEditing() {
        editingMessage = nil
        runner.delivery.editingID = nil
        editText = ""
    }

    private func submit() {
        if let id = runner.delivery.editingID {
            if let index = sessionStore.currentSession.queuedMessages.firstIndex(where: { $0.id == id }) {
                sessionStore.currentSession.queuedMessages[index].content = editText.trimmingCharacters(in: .whitespacesAndNewlines)
                sessionStore.saveCurrentSession()
            }
            endEditing()
            return
        }
        let queued = runner.isRunning
        guard runner.sendMessage(text.wrappedValue, replacing: editingMessage?.id,
                                 sessionStore: sessionStore, configStore: configStore) else { return }
        if editingMessage != nil {
            endEditing()
        } else {
            inputText = ""
        }
        if !queued {
            isInputFocused.wrappedValue = false
            isAutoScrollEnabled = true
        }
    }
}
