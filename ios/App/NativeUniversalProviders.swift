import CryptoKit
import SwiftUI

struct WorkspaceUniversalProviders: View {
    private struct Provider: Decodable, Identifiable {
        let id: String
        let name: String
        let baseUrl: String
        let apps: [String: Bool]
        let notes: String?
        let sortIndex: Int?

        var tools: [WorkspaceTool] { UniversalProviderDraft.tools.filter { apps[$0.id] == true } }
    }

    private enum Action {
        case sync(Provider), delete(Provider)

        var provider: Provider {
            switch self {
            case let .sync(item), let .delete(item): item
            }
        }

        var isDelete: Bool { if case .delete = self { true } else { false } }
        var title: String { isDelete ? "删除统一供应商？" : "同步统一供应商？" }

        var message: String {
            if isDelete { return "将从主机删除「\(provider.name)」及其生成的供应商条目。" }
            if provider.tools.isEmpty { return "没有为「\(provider.name)」选中应用。同步会移除之前生成的条目。" }
            let names = provider.tools.map(\.title).joined(separator: "、")
            return "将「\(provider.name)」同步到 \(names) 的供应商列表。"
        }
    }

    let api: NativeWorkspaceAPI
    @State private var providers: [Provider]?
    @State private var search = ""
    @State private var draft: UniversalProviderDraft?
    @State private var pending: Action?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        List {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working { ProgressView("正在更新主机") }
            if let providers {
                let results = providers.filter {
                    search.isEmpty || $0.name.localizedStandardContains(search) || $0.baseUrl.localizedStandardContains(search)
                }
                if results.isEmpty, error == nil {
                    ContentUnavailableView(search.isEmpty ? "暂无统一供应商" : "找不到供应商",
                                           systemImage: "square.stack.3d.up")
                }
                ForEach(results) { provider in
                    providerRow(provider)
                }
            } else if error == nil {
                ProgressView("正在读取统一供应商")
            }
        }
        .searchable(text: $search, prompt: "搜索名称或地址")
        .navigationTitle("统一供应商")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("新建统一供应商", systemImage: "plus") { draft = UniversalProviderDraft() }
                    .disabled(working)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $draft) { provider in
            UniversalProviderEditor(api: api, draft: provider, onSaved: {
                message = "配置已保存。"
                await load()
            })
        }
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button(action.isDelete ? "删除" : "同步", role: action.isDelete ? .destructive : nil) {
                Task { await change(action) }
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
    }

    private func providerRow(_ provider: Provider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await edit(provider) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label(provider.name, systemImage: "square.stack.3d.up")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(provider.baseUrl).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .buttonStyle(.borderless)
            if let notes = provider.notes, !notes.isEmpty {
                Text(notes).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            if !provider.tools.isEmpty {
                Text(provider.tools.map(\.title).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.indigo)
            }
            Button("同步到应用", systemImage: "arrow.triangle.2.circlepath") { pending = .sync(provider) }
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 5)
        .disabled(working)
        .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { pending = .delete(provider) }.disabled(working)
        }
    }

    private func load() async {
        do {
            let items: [String: Provider] = try await api.invoke("get_universal_providers")
            guard !Task.isCancelled else { return }
            providers = items.values.sorted {
                let left = $0.sortIndex ?? Int.max
                let right = $1.sortIndex ?? Int.max
                if left != right { return left < right }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func edit(_ provider: Provider) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let record = try await api.record(provider.id, in: "get_universal_providers")
            draft = try UniversalProviderDraft(record: record)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func change(_ action: Action) async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let command = action.isDelete ? "delete_universal_provider" : "sync_universal_provider"
            let success: Bool = try await api.invoke(command, args: ["id": action.provider.id])
            guard success else { throw NativeWorkspaceError.commandFailed }
            await load()
            message = action.isDelete ? "已删除统一供应商。" : "已同步到应用。"
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }
}

private struct UniversalProviderDraft: Identifiable {
    static let tools: [WorkspaceTool] = [.claude, .codex, .gemini]

    var id = UUID().uuidString.lowercased()
    var name = ""
    var baseUrl = ""
    var website = ""
    var notes = ""
    var providerType = "newapi"
    var apps = ["claude": true, "codex": true, "gemini": true]
    var models = [String: [String: String]]()
    var fingerprint: SHA256.Digest?
    var originalURL = ""

    init() {}

    init(record: [String: Any]) throws {
        guard let id = record["id"] as? String, let name = record["name"] as? String,
              let baseUrl = record["baseUrl"] as? String, let providerType = record["providerType"] as? String else {
            throw NativeWorkspaceError.invalidResponse
        }
        self.id = id
        self.name = name
        self.baseUrl = baseUrl
        self.providerType = providerType
        website = record["websiteUrl"] as? String ?? ""
        notes = record["notes"] as? String ?? ""
        apps = record["apps"] as? [String: Bool] ?? [:]
        let modelSections = record["models"] as? [String: [String: Any]] ?? [:]
        models = modelSections.mapValues { section in section.compactMapValues { $0 as? String } }
        fingerprint = try Self.fingerprint(record)
        originalURL = baseUrl
    }

    static func fingerprint(_ record: [String: Any]) throws -> SHA256.Digest {
        SHA256.hash(data: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
    }
}

private struct UniversalProviderEditor: View {
    let api: NativeWorkspaceAPI
    @State var draft: UniversalProviderDraft
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var working = false
    @State private var error: String?

    private var trim: CharacterSet { .whitespacesAndNewlines }
    private var requiresKey: Bool { draft.fingerprint == nil || draft.baseUrl.trimmingCharacters(in: trim) != draft.originalURL }

    var body: some View {
        NavigationStack {
            Form {
                Section("网关") {
                    if draft.fingerprint == nil {
                        Picker("类型", selection: $draft.providerType) {
                            Text("NewAPI").tag("newapi")
                            Text("自定义网关").tag("custom_gateway")
                        }
                    }
                    TextField("名称", text: $draft.name)
                    TextField("API 地址", text: $draft.baseUrl)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(requiresKey ? "API Key" : "API Key（留空保留）", text: $apiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("网站（可选）", text: $draft.website)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("备注", text: $draft.notes, axis: .vertical)
                }
                ForEach(UniversalProviderDraft.tools) { tool in
                    Section(tool.title) {
                        Toggle("同步到此应用", isOn: Binding(
                            get: { draft.apps[tool.id] == true },
                            set: { draft.apps[tool.id] = $0 }
                        ))
                        if draft.apps[tool.id] == true {
                            TextField("默认模型", text: model(tool, "model"))
                            if tool == .claude {
                                TextField("Haiku 模型", text: model(tool, "haikuModel"))
                                TextField("Sonnet 模型", text: model(tool, "sonnetModel"))
                                TextField("Opus 模型", text: model(tool, "opusModel"))
                            } else if tool == .codex {
                                TextField("推理强度（可选）", text: model(tool, "reasoningEffort"))
                            }
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .disabled(working)
            .navigationTitle(draft.fingerprint == nil ? "新建统一供应商" : "编辑统一供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(working || (requiresKey && apiKey.trimmingCharacters(in: trim).isEmpty))
                }
            }
            .interactiveDismissDisabled(working)
        }
    }

    private func model(_ tool: WorkspaceTool, _ field: String) -> Binding<String> {
        Binding(get: { draft.models[tool.id]?[field] ?? "" }, set: { draft.models[tool.id, default: [:]][field] = $0 })
    }

    private func save() async {
        guard !working else { return }
        let name = draft.name.trimmingCharacters(in: trim)
        let baseUrl = draft.baseUrl.trimmingCharacters(in: trim)
        let key = apiKey.trimmingCharacters(in: trim)
        guard !requiresKey || !key.isEmpty else {
            error = "请输入该网关的 API Key。"
            return
        }
        guard !name.isEmpty, let url = URLComponents(string: baseUrl),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil else {
            error = "请输入名称和有效的 HTTP 或 HTTPS 地址。"
            return
        }
        working = true
        error = nil
        defer { working = false }
        do {
            var record: [String: Any] = ["id": draft.id, "createdAt": Int64(Date().timeIntervalSince1970 * 1000)]
            if let fingerprint = draft.fingerprint {
                record = try await api.record(draft.id, in: "get_universal_providers")
                guard try UniversalProviderDraft.fingerprint(record) == fingerprint else {
                    error = "主机上的配置已更新，请重新打开编辑页。"
                    return
                }
            }
            if !key.isEmpty { record["apiKey"] = key }
            guard let savedKey = record["apiKey"] as? String, !savedKey.isEmpty else {
                error = "请输入 API Key。"
                return
            }
            record["name"] = name
            record["baseUrl"] = baseUrl
            record["providerType"] = draft.providerType
            record["apps"] = Dictionary(uniqueKeysWithValues: UniversalProviderDraft.tools.map { ($0.id, draft.apps[$0.id] == true) })
            record["websiteUrl"] = draft.website.trimmingCharacters(in: trim)
            record["notes"] = draft.notes.trimmingCharacters(in: trim)
            var models = record["models"] as? [String: [String: Any]] ?? [:]
            for tool in UniversalProviderDraft.tools {
                var existing = models[tool.id] ?? [:]
                let changes = draft.models[tool.id] ?? [:]
                for (field, value) in changes {
                    let clean = value.trimmingCharacters(in: trim)
                    if clean.isEmpty { existing.removeValue(forKey: field) }
                    else { existing[field] = clean }
                }
                if !existing.isEmpty { models[tool.id] = existing }
                else { models.removeValue(forKey: tool.id) }
            }
            record["models"] = models
            let saved: Bool = try await api.invoke("upsert_universal_provider", args: ["provider": record])
            guard saved else { throw NativeWorkspaceError.commandFailed }
            await onSaved()
            dismiss()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
