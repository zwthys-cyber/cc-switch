import SwiftUI

private struct ModelsDevPricingConfig: Decodable, Equatable {
    var autoSyncEnabled: Bool
    var includeCommonModels: Bool
    var selectedModelKeys: Set<String>
    var excludedCommonModelKeys: Set<String>
    var lastSyncAt: Int64?
    var lastSyncError: String?

    var options: [String: Any] {
        [
            "autoSyncEnabled": autoSyncEnabled,
            "includeCommonModels": includeCommonModels,
            "selectedModelKeys": selectedModelKeys.sorted(),
            "excludedCommonModelKeys": excludedCommonModelKeys.sorted(),
        ]
    }

    func includes(_ item: ModelsDevCatalogEntry) -> Bool {
        selectedModelKeys.contains(item.key)
            || (includeCommonModels && item.common && !excludedCommonModelKeys.contains(item.key))
    }

    mutating func toggle(_ item: ModelsDevCatalogEntry) {
        if includes(item) {
            selectedModelKeys.remove(item.key)
            if includeCommonModels && item.common { excludedCommonModelKeys.insert(item.key) }
        } else {
            selectedModelKeys.insert(item.key)
            excludedCommonModelKeys.remove(item.key)
        }
    }
}

private struct ModelsDevCatalogEntry: Decodable, Identifiable {
    let key: String
    let providerName: String
    let displayName: String
    let inputCostPerMillion: String
    let outputCostPerMillion: String
    let common: Bool
    var id: String { key }
}

struct WorkspaceModelsDevPricing: View {
    private struct StateReply: Decodable { let config: ModelsDevPricingConfig }
    private struct SyncReply: Decodable {
        let imported: Int
        let changed: Int
    }

    let api: NativeWorkspaceAPI
    let onSync: () async -> Void
    @State private var saved: ModelsDevPricingConfig?
    @State private var draft: ModelsDevPricingConfig?
    @State private var working = false
    @State private var confirmsSync = false
    @State private var error: String?
    @State private var message: String?
    @State private var syncFeedback = 0

    var body: some View {
        Form {
            if let saved, let draft {
                Section {
                    Toggle("自动同步", isOn: option(\.autoSyncEnabled))
                    Toggle("包含常用模型", isOn: option(\.includeCommonModels))
                    NavigationLink {
                        ModelsDevCatalogPicker(api: api, selection: self.$draft)
                    } label: {
                        Label("选择模型", systemImage: "list.bullet")
                    }
                    if draft != saved {
                        Button("保存同步设置") { Task { await save() } }
                            .accessibilityIdentifier("models-dev-save")
                    }
                } footer: {
                    Text("主机启动 CC Switch 时检查定价。上次同步少于 6 小时会跳过。")
                }
                Section("同步状态") {
                    if let lastSyncAt = saved.lastSyncAt {
                        let date = Date(timeIntervalSince1970: Double(lastSyncAt) / 1000)
                        LabeledContent("上次成功", value: date.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text("尚未同步").foregroundStyle(.secondary)
                    }
                    if let failure = saved.lastSyncError {
                        Text(failure).font(.footnote).foregroundStyle(.red)
                    }
                    Button("立即同步", systemImage: "arrow.clockwise") { confirmsSync = true }
                        .disabled(draft != saved)
                        .accessibilityIdentifier("models-dev-sync")
                }
            } else if error == nil {
                ProgressView("正在读取同步设置")
            }
            if working { ProgressView("正在更新") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if let error {
                if saved == nil {
                    WorkspaceLoadError(message: error, retry: load)
                } else {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .disabled(working)
        .navigationTitle("models.dev 定价")
        .navigationBarTitleDisplayMode(.inline)
        .task { if saved == nil { await load() } }
        .sensoryFeedback(.success, trigger: syncFeedback)
        .confirmationDialog("同步模型定价？", isPresented: $confirmsSync, titleVisibility: .visible) {
            Button("同步定价") { Task { await sync() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所选模型在主机上的定价会更新为 models.dev 的价格。")
        }
    }

    private func option(_ key: WritableKeyPath<ModelsDevPricingConfig, Bool>) -> Binding<Bool> {
        Binding(get: { draft?[keyPath: key] ?? false }, set: { draft?[keyPath: key] = $0 })
    }

    private func load() async {
        do {
            let reply: StateReply = try await api.invoke("get_models_dev_sync_config")
            guard !Task.isCancelled else { return }
            saved = reply.config
            draft = reply.config
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        guard let draft, !working else { return }
        working = true
        message = nil
        error = nil
        defer { working = false }
        do {
            let _: HostEmptyResult = try await api.invoke("save_models_dev_sync_config", args: ["config": draft.options])
            saved = draft
            message = "同步设置已保存。"
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sync() async {
        guard !working, draft == saved else { return }
        working = true
        message = nil
        error = nil
        defer { working = false }
        do {
            let reply: SyncReply = try await api.invoke("sync_models_dev_pricing")
            await load()
            await onSync()
            message = "已同步 \(reply.imported) 个模型，更新 \(reply.changed) 条定价。"
            syncFeedback += 1
        } catch {
            await load()
            self.error = error.localizedDescription
        }
    }
}

private struct ModelsDevCatalogPicker: View {
    let api: NativeWorkspaceAPI
    @Binding var selection: ModelsDevPricingConfig?
    @State private var entries: [ModelsDevCatalogEntry]?
    @State private var query = ""
    @State private var onlySelected = false
    @State private var limit = 100
    @State private var error: String?

    var body: some View {
        List {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let entries, let selection {
                Toggle("仅显示已选模型", isOn: $onlySelected)
                let matches = entries.filter { item in
                    (!onlySelected || selection.includes(item))
                        && (query.isEmpty || [item.key, item.displayName, item.providerName].contains {
                            $0.localizedStandardContains(query)
                        })
                }
                if matches.isEmpty {
                    ContentUnavailableView("没有匹配的模型", systemImage: "magnifyingglass")
                }
                ForEach(matches.prefix(limit)) { item in
                    let selected = selection.includes(item)
                    Button {
                        self.selection?.toggle(item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.displayName).foregroundStyle(.primary)
                                Text(item.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text("输入 \(item.inputCostPerMillion) · 输出 \(item.outputCostPerMillion) USD / 百万 Token")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("models-dev-model-\(item.key)")
                }
                if matches.count > limit {
                    Button("显示更多模型") { limit += 100 }
                }
            } else if error == nil {
                ProgressView("正在读取模型目录")
            }
        }
        .navigationTitle("选择模型")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索模型或供应商")
        .onChange(of: query) { limit = 100 }
        .onChange(of: onlySelected) { limit = 100 }
        .task { if entries == nil { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        error = nil
        do {
            let catalog: [ModelsDevCatalogEntry] = try await api.invoke("get_models_dev_pricing_catalog")
            if !Task.isCancelled { entries = catalog }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
