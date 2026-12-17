import SwiftUI

struct AgentMessageQueueView: View {
    let messages: [AgentQueuedMessage]
    let running: Bool
    let delivery: AgentDelivery
    let onSend: (Set<String>) -> Void
    let onEdit: (AgentQueuedMessage) -> Void
    let onDelete: (String) -> Void
    @State private var collapsed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    collapsed.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        Text("待发送 \(messages.count)").fontWeight(.semibold)
                    }
                    .frame(minHeight: 36)
                }
                Spacer()
                if !delivery.inserting.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("等待插入").foregroundStyle(AppTheme.secondaryText)
                } else {
                    if !delivery.automatic.isEmpty && delivery.editingID == nil {
                        Text(delivery.automatic.count > 1 ? "回答后合并发送" : "回答后自动发送")
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Button {
                        onSend(Set(messages.map(\.id)))
                    } label: {
                        Label(running ? "全部插入" : "全部发送", systemImage: "arrow.up")
                            .frame(minHeight: 36)
                    }
                }
            }
            .font(.caption)
            if !collapsed {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(messages) { item in
                            HStack(spacing: 0) {
                                if running && !delivery.automatic.contains(item.id) && !delivery.inserting.contains(item.id) {
                                    Image(systemName: "pause.circle")
                                        .foregroundStyle(AppTheme.secondaryText)
                                        .accessibilityLabel("保留，需手动发送")
                                        .padding(.trailing, 4)
                                }
                                Text(item.content)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if delivery.inserting.contains(item.id) {
                                    Image(systemName: "clock").frame(width: 36, height: 40)
                                } else {
                                    Button { onSend([item.id]) } label: {
                                        Image(systemName: "arrow.right").frame(width: 36, height: 40)
                                    }
                                    .accessibilityLabel(running ? "插入此条" : "发送此条")
                                    .disabled(!delivery.inserting.isEmpty)
                                    Button { onEdit(item) } label: {
                                        Image(systemName: "pencil").frame(width: 36, height: 40)
                                    }
                                    .accessibilityLabel("编辑")
                                    .disabled(!delivery.inserting.isEmpty)
                                    Button(role: .destructive) { onDelete(item.id) } label: {
                                        Image(systemName: "trash").frame(width: 36, height: 40)
                                    }
                                    .accessibilityLabel("删除")
                                }
                            }
                            .font(.footnote)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(messages.count, 3)) * 40)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.primaryText)
        .padding(.horizontal, 12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.cardBorder))
    }
}
