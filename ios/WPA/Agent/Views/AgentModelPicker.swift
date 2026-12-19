import SwiftUI

enum AgentModelSlot: String, Identifiable {
    case primary = "主模型"
    case fallback = "备用模型"
    var id: String { rawValue }
}

struct AgentModelPicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: AgentConfigStore
    let slot: AgentModelSlot
    @State private var query = ""
    @State private var errorText: String?
    @State private var refreshing = false
    @State private var refreshID = 0

    private var selected: String {
        slot == .primary ? store.config.trimmedModel : store.config.trimmedFallbackModel
    }

    private var input: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [AgentCatalogModel] {
        store.config.catalog.filter { input.isEmpty || $0.id.localizedCaseInsensitiveContains(input) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if !input.isEmpty {
                        Button("使用“\(input)”") { select(input) }
                    }
                    if slot == .fallback {
                        Button("不使用备用模型") { select("") }
                    }
                    if refreshing {
                        HStack { ProgressView(); Text("正在获取模型…") }
                    } else if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section(store.config.preset.displayName + " · \(matches.count) 个模型") {
                    ForEach(matches) { model in
                        Button {
                            select(model.id)
                        } label: {
                            HStack {
                                Text(model.id).foregroundStyle(.primary)
                                Spacer()
                                if selected == model.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .navigationTitle(slot.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索或输入模型 ID")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新", systemImage: "arrow.clockwise") { refreshID += 1 }
                        .disabled(refreshing)
                }
            }
            .task(id: refreshID) {
                if refreshID > 0 || store.config.catalog.isEmpty { await refresh() }
            }
        }
    }

    private func select(_ model: String) {
        if slot == .primary { store.config.model = model } else { store.config.fallbackModel = model }
        dismiss()
    }

    @MainActor private func refresh() async {
        let config = store.config
        refreshing = true
        errorText = nil
        defer { refreshing = false }
        do {
            let models = try await config.loadModels(key: store.currentAPIKey)
            guard !Task.isCancelled, config.preset == store.config.preset,
                  config.catalogRevision == store.config.catalogRevision else { return }
            store.config.replaceCatalog(models)
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription + (config.catalog.isEmpty ? "" : " 仍显示上次获取的列表。")
        }
    }
}
