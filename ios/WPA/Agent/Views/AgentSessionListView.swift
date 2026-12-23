import SwiftUI

struct AgentSessionListView: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var sessionStore: AgentSessionStore
    var onCreateNew: () -> Void
    var onSelectSession: (String) -> Void

    @State private var renameTarget: AgentSessionSummary?
    @State private var renameText: String = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(sessionStore.listedSessions) { item in
                    let isCurrent = item.id == sessionStore.currentSession.id
                    let isTemporary = isCurrent && sessionStore.isTemporary
                    Button {
                        onSelectSession(item.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)

                                    if isCurrent {
                                        Text("当前")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(AppTheme.lemonBadgeBackground)
                                            .foregroundStyle(AppTheme.badgeText)
                                            .clipShape(Capsule())
                                    }
                                }

                                Text(isTemporary ? "尚未发送消息" : "\(item.relativeTimeText) · \(item.messageCount) 条消息")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondaryText)

                                if !item.preview.isEmpty {
                                    Text(item.preview)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(isCurrent ? AppTheme.softPillBackground : AppTheme.cardBackground)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !isTemporary {
                            Button(role: .destructive) {
                                sessionStore.deleteSession(id: item.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }

                            Button {
                                renameTarget = item
                                renameText = item.title
                            } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                            .tint(AppTheme.toggleTint)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { SeaSaltBackgroundView() }
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onCreateNew()
                        dismiss()
                    } label: {
                        Label("新对话", systemImage: "plus")
                    }
                }
            }
            .alert("重命名会话", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("会话标题", text: $renameText)
                Button("取消", role: .cancel) {
                    renameTarget = nil
                }
                Button("保存") {
                    if let target = renameTarget {
                        sessionStore.renameSession(id: target.id, title: renameText)
                    }
                    renameTarget = nil
                }
            }
        }
    }
}
