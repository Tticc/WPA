import SwiftUI

struct AgentComposerBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var runner: AgentRunner
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var configStore: AgentConfigStore
    @ObservedObject var voiceInput: AgentVoiceInputController
    @Binding var editingMessage: AgentMessage?
    @Binding var isAutoScrollEnabled: Bool
    var isInputFocused: FocusState<Bool>.Binding
    @State private var inputText = ""
    @State private var editText = ""
    @State private var confirmTruncation = false

    private var isEditing: Bool { editingMessage != nil || runner.delivery.editingID != nil }
    private var text: Binding<String> { isEditing ? $editText : $inputText }
    private var canSend: Bool { !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showStop: Bool { runner.isRunning && !runner.isStopping && !canSend && !voiceInput.isActive }
    private var showResume: Bool {
        !runner.isRunning && !canSend && !isEditing && !voiceInput.isActive && sessionStore.currentSession.canResume
    }
    private var buttonIcon: String {
        if showStop { return "stop.fill" }
        if showResume { return "play.fill" }
        return runner.delivery.editingID == nil ? "arrow.up" : "checkmark"
    }
    private var sendButtonBackground: Color {
        if showStop { return .red }
        if showResume { return AppTheme.resumeAction }
        return colorScheme == .dark ? AppTheme.softPillBackground : AppTheme.primaryText
    }
    private var sendButtonForeground: Color {
        showStop || showResume || colorScheme == .light ? .white : AppTheme.primaryText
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
                            if voiceInput.isActive {
                                voiceInput.cancel()
                            }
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
                    .disabled(isEditing || voiceInput.isActive)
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

                if voiceInput.isActive {
                    AgentVoiceRecordingBanner(
                        statusLabel: voiceInput.statusLabel,
                        elapsedText: voiceInput.formattedElapsedTime,
                        waveformLevels: voiceInput.waveformLevels,
                        isFinalizing: voiceInput.phase == .finalizing,
                        onCancel: { voiceInput.cancel() },
                        onFinish: { voiceInput.finish() }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let issue = voiceInput.permissionIssue {
                    AgentVoicePermissionBanner(
                        issue: issue,
                        onOpenSettings: { voiceInput.openSystemSettings() },
                        onDismiss: { voiceInput.dismissPermissionIssue() }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let error = voiceInput.errorMessage {
                    AgentVoiceErrorBanner(
                        message: error,
                        onDismiss: { voiceInput.dismissError() }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                HStack(alignment: .bottom, spacing: AppTheme.Spacing.xs) {
                    TextField("给 Agent 发消息...", text: text, axis: .vertical)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1...5)
                        .focused(isInputFocused)
                        .disabled(voiceInput.isActive)
                        .padding(.vertical, 6)
                        .padding(.horizontal, AppTheme.Spacing.xxs)
                        .frame(minHeight: AppTheme.ControlSize.regular)

                    Button {
                        if voiceInput.isActive {
                            voiceInput.finish()
                        } else {
                            isInputFocused.wrappedValue = false
                            if isEditing {
                                voiceInput.start(initialText: editText) { editText = $0 }
                            } else {
                                voiceInput.start(initialText: inputText) { inputText = $0 }
                            }
                        }
                    } label: {
                        Image(systemName: voiceInput.isActive ? "mic.fill" : "mic")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: AppTheme.ControlSize.regular, height: AppTheme.ControlSize.regular)
                            .background(voiceInput.isActive ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                            .foregroundStyle(voiceInput.isActive ? AppTheme.toggleTint : AppTheme.secondaryText)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                    .stroke(voiceInput.isActive ? AppTheme.toggleTint.opacity(0.6) : .clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(voiceInput.phase == .finalizing)
                    .accessibilityLabel(voiceInput.isActive ? "完成语音输入" : "语音输入")

                    Button {
                        if showStop {
                            runner.stop(sessionStore: sessionStore)
                        } else if showResume {
                            isInputFocused.wrappedValue = false
                            isAutoScrollEnabled = true
                            runner.continueLastTurn(sessionStore: sessionStore, configStore: configStore)
                        } else {
                            if voiceInput.isActive {
                                let committed = voiceInput.stopImmediatelyAndCommit()
                                if isEditing {
                                    editText = committed
                                } else {
                                    inputText = committed
                                }
                                if committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    return
                                }
                            }
                            if let message = editingMessage,
                               sessionStore.currentSession.hasLaterQuestion(after: message.id) {
                                confirmTruncation = true
                            } else {
                                submit()
                            }
                        }
                    } label: {
                        Image(systemName: buttonIcon)
                            .font(.subheadline.weight(.semibold))
                            .frame(width: AppTheme.ControlSize.regular, height: AppTheme.ControlSize.regular)
                            .background(sendButtonBackground.opacity((showStop || showResume || canSend) ? 1.0 : 0.35))
                            .foregroundStyle(sendButtonForeground)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!showStop && !showResume && !canSend)
                    .accessibilityLabel(buttonLabel)
                }
                .padding(.horizontal, AppTheme.Spacing.xs)
                .padding(.vertical, AppTheme.Spacing.xs)
                .background(AppTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous)
                        .stroke(voiceInput.isActive ? AppTheme.toggleTint.opacity(0.75) : AppTheme.cardBorder, lineWidth: voiceInput.isActive ? 1.3 : 1)
                )

                if runner.compressionFailed && runner.bannerError.isEmpty {
                    Text(runner.compressionNotice)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                AgentContextMeter(runner: runner, sessionStore: sessionStore, configStore: configStore,
                                  draft: text.wrappedValue, editing: isEditing || voiceInput.isActive)
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.top, AppTheme.Spacing.xs)
            .padding(.bottom, AppTheme.Spacing.xxs)
            .background(AppTheme.barGlassBackground)
        }
        .animation(.easeInOut(duration: 0.2), value: voiceInput.phase)
        .animation(.easeInOut(duration: 0.2), value: voiceInput.permissionIssue)
        .animation(.easeInOut(duration: 0.2), value: voiceInput.errorMessage)
        .onChange(of: editingMessage?.id) { _, _ in
            if voiceInput.isActive {
                voiceInput.cancel()
            }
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
        if showResume { return "继续执行" }
        if runner.delivery.editingID != nil { return "保存修改" }
        if editingMessage != nil { return "重新提问" }
        return runner.isRunning && !runner.isStopping ? "加入待发送队列" : "发送"
    }

    private func endEditing() {
        if voiceInput.isActive {
            voiceInput.cancel()
        }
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
        let queued = runner.isRunning && !runner.isStopping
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
