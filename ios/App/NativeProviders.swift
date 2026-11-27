import SwiftUI

struct NativeProviders: View {
    private enum Mode: String, CaseIterable, Decodable, Identifiable {
        case direct, route, stack

        var id: String { rawValue }
        var title: String {
            switch self {
            case .direct: "直连"
            case .route: "路由"
            case .stack: "聚合"
            }
        }
    }

    private struct ModeStatus: Decodable {
        let mode: Mode
        let routeProviderId: String?
        let directProviderId: String?
    }

    private struct Entry: Decodable, Identifiable {
        struct Meta: Decodable { let liveConfigManaged: Bool? }
        let id: String
        let name: String
        let category: String?
        let notes: String?
        let sortIndex: Int?
        let meta: Meta?
    }

    private enum Change {
        case add(Entry), remove(Entry), delete(Entry), importCurrent

        var title: String {
            switch self {
            case .add: "添加到主机配置？"
            case .remove: "从主机配置移除？"
            case .delete: "删除供应商？"
            case .importCurrent: "导入主机当前配置？"
            }
        }

        var destructive: Bool {
            switch self {
            case .remove, .delete: true
            default: false
            }
        }

        var message: String {
            switch self {
            case let .add(entry): "将「\(entry.name)」加入主机应用的供应商配置。"
            case let .remove(entry): "主机应用将移除「\(entry.name)」。它仍会保留在供应商列表中。"
            case let .delete(entry): "将从主机的 CC Switch 供应商列表中删除「\(entry.name)」。"
            case .importCurrent: "将主机应用当前使用的配置导入供应商列表。"
            }
        }
    }

    private struct PiState: Decodable { let enabledProviderIds: [String] }

    private struct Routes: Decodable {
        let warnings: [String]
    }

    let api: NativeWorkspaceAPI
    @State private var tool = WorkspaceTool.codex
    @State private var loadedTool: WorkspaceTool?
    @State private var rows = [Entry]()
    @State private var directID: String?
    @State private var mode: ModeStatus?
    @State private var liveIDs: Set<String>?
    @State private var selected: Entry?
    @State private var modeChange: Mode?
    @State private var editing: ProviderDraft?
    @State private var choosingProvider = false
    @State private var chosenDraft: ProviderDraft?
    @State private var search = ""
    @State private var updating = false
    @State private var error: String?
    @State private var warnings = [String]()
    @State private var pending: Change?

    private var routingTools: [WorkspaceTool] { [.codex, .claude, .claudeDesktop, .gemini, .grokbuild] }
    private var stackTools: [WorkspaceTool] { [.codex, .claude, .claudeDesktop] }
    private var activeID: String? { (mode?.mode ?? .direct) == .direct ? directID : mode?.routeProviderId }

    var body: some View {
        List {
            Section {
                Picker("编程工具", selection: $tool) {
                    ForEach(WorkspaceTool.allCases) { app in
                        Text(app.title).tag(app)
                    }
                }
                .disabled(updating)
                if loadedTool == tool, let mode {
                    Picker("连接模式", selection: Binding(
                        get: { mode.mode },
                        set: { if mode.mode != $0 { modeChange = $0 } }
                    )) {
                        ForEach(Mode.allCases.filter { $0 != .stack || stackTools.contains(tool) }) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .disabled(updating)
                }
            }
            if let error, loadedTool == tool { WorkspaceLoadError(message: error, retry: load) }
            if loadedTool == tool {
                ForEach(warnings, id: \.self) { Text($0).font(.footnote) }
                providerRows
                Section {
                    Button("导入主机当前配置", systemImage: "square.and.arrow.down") {
                        pending = .importCurrent
                    }
                    .disabled(updating)
                }
            } else {
                ProgressView("正在加载供应商")
            }
        }
        .navigationTitle("供应商")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("添加供应商", systemImage: "plus") { choosingProvider = true }
                    .disabled(updating || loadedTool != tool)
            }
        }
        .searchable(text: $search, prompt: "搜索供应商")
        .task(id: tool) { await load() }
        .refreshable { await load() }
        .alert("切换供应商？", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { entry in
            Button("切换") { Task { await switchProvider(entry) } }
            Button("取消", role: .cancel) {}
        } message: { entry in
            Text("将主机上的 \(tool.title) 切换到 \(entry.name)。")
        }
        .alert("更改连接模式？", isPresented: Binding(
            get: { modeChange != nil }, set: { if !$0 { modeChange = nil } }
        ), presenting: modeChange) { option in
            Button("确认") { Task { await setMode(option) } }
            Button("取消", role: .cancel) {}
        } message: { option in
            Text("将主机上的 \(tool.title) 切换为\(option.title)模式。")
        }
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button("确认", role: action.destructive ? .destructive : nil) { Task { await apply(action) } }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
        .sheet(item: $editing) { draft in
            NativeProviderEditor(api: api, draft: draft, onSaved: load)
        }
        .sheet(isPresented: $choosingProvider, onDismiss: {
            editing = chosenDraft
            chosenDraft = nil
        }) {
            NativeProviderPresetPicker(tool: tool) { preset in
                chosenDraft = .new(app: tool.id, preset: preset)
                choosingProvider = false
            }
        }
    }

    private var providerRows: some View {
        Section(tool.title) {
            let filtered = rows.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
            if filtered.isEmpty, error == nil {
                ContentUnavailableView(search.isEmpty ? "暂无供应商" : "找不到供应商", systemImage: "square.stack.3d.up")
            }
            ForEach(filtered) { entry in
                Button { selected = entry } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: entry.category == "official" ? "checkmark.shield" : "bolt.horizontal.circle")
                            .font(.title3)
                            .foregroundStyle(Color.indigo)
                            .frame(width: 34, height: 34)
                            .background(.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.name).foregroundStyle(.primary).font(.body.weight(.medium))
                            if let notes = entry.notes, !notes.isEmpty {
                                Text(notes).foregroundStyle(.secondary).font(.caption).lineLimit(2)
                            }
                        }
                        Spacer()
                        if activeID == entry.id {
                            Label("使用中", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Color.indigo).font(.caption.weight(.semibold))
                        } else if liveIDs?.contains(entry.id) == true {
                            Label("已添加", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(updating || activeID == entry.id || (routingTools.contains(tool) && mode == nil))
                .swipeActions(allowsFullSwipe: false) {
                    if activeID != entry.id && entry.category != "official" {
                        Button("删除", role: .destructive) { pending = .delete(entry) }.disabled(updating)
                    }
                    Button("编辑", systemImage: "pencil") { Task { await editProvider(entry) } }
                        .tint(.indigo)
                        .disabled(updating)
                }
                .contextMenu {
                    Button("编辑", systemImage: "pencil") { Task { await editProvider(entry) } }.disabled(updating)
                    if let liveIDs, activeID != entry.id {
                        if liveIDs.contains(entry.id) {
                            Button(role: .destructive) {
                                pending = .remove(entry)
                            } label: {
                                Label("从配置移除", systemImage: "minus.circle")
                            }
                            .disabled(updating)
                        } else if [.kimi, .copilot].contains(tool), entry.category != "official" {
                            Button("添加到配置", systemImage: "plus.circle") { pending = .add(entry) }.disabled(updating)
                        }
                    }
                    if activeID != entry.id && entry.category != "official" {
                        Button(role: .destructive) {
                            pending = .delete(entry)
                        } label: {
                            Label("删除供应商", systemImage: "trash")
                        }
                        .disabled(updating)
                    }
                }
            }
        }
    }

    private func load() async {
        let current = tool
        do {
            async let entries: [String: Entry] = api.invoke("get_providers", args: ["app": current.id])
            async let currentID: String = api.invoke("get_current_provider", args: ["app": current.id])
            let currentMode: ModeStatus?
            if routingTools.contains(current) {
                currentMode = try await api.invoke("get_app_mode", args: ["appType": current.id])
            } else {
                currentMode = nil
            }
            let (providers, id) = try await (entries, currentID)
            let live = try? await liveMembership(for: current, rows: providers)
            guard !Task.isCancelled, current == tool else { return }
            rows = providers.values.sorted { first, second in
                let firstOrder = first.sortIndex ?? Int.max
                let secondOrder = second.sortIndex ?? Int.max
                if firstOrder != secondOrder { return firstOrder < secondOrder }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
            directID = currentMode?.directProviderId ?? id
            mode = currentMode
            liveIDs = live
            if loadedTool != current { warnings = [] }
            loadedTool = current
            error = nil
        } catch {
            guard !Task.isCancelled, current == tool else { return }
            if loadedTool != current {
                rows = []
                directID = nil
                mode = nil
                liveIDs = nil
                warnings = []
            }
            loadedTool = current
            self.error = error.localizedDescription
        }
    }

    private func liveMembership(for tool: WorkspaceTool, rows: [String: Entry]) async throws -> Set<String>? {
        guard tool.additive else { return nil }
        switch tool {
        case .opencode, .openclaw, .hermes, .zcode:
            let ids: [String] = try await api.invoke("get_\(tool.id)_live_provider_ids")
            return Set(ids)
        case .pi, .omp:
            let state: PiState = try await api.invoke("get_\(tool.id)_current_state")
            return Set(state.enabledProviderIds)
        default:
            return Set(rows.values.filter { $0.meta?.liveConfigManaged == true }.map(\.id))
        }
    }

    private func apply(_ action: Change) async {
        guard !updating, loadedTool == tool else { return }
        updating = true
        defer { updating = false }
        var args = ["app": tool.id]
        let command: String
        switch action {
        case let .add(entry): command = "add_provider_to_live_config"; args["id"] = entry.id
        case let .remove(entry): command = "remove_provider_from_live_config"; args["id"] = entry.id
        case let .delete(entry): command = "delete_provider"; args["id"] = entry.id
        case .importCurrent: command = "import_default_config"
        }
        do {
            let changed: Bool = try await api.invoke(command, args: args)
            await load()
            if changed { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
            else { warnings = ["主机没有需要更新的供应商配置。"] }
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }

    private func switchProvider(_ entry: Entry) async {
        guard !updating, loadedTool == tool else { return }
        updating = true
        defer { updating = false }
        do {
            let result: Routes = try await api.invoke("switch_provider", args: ["app": tool.id, "id": entry.id])
            warnings = result.warnings
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func setMode(_ option: Mode) async {
        guard !updating, loadedTool == tool else { return }
        updating = true
        defer { updating = false }
        do {
            let _: HostEmptyResult = try await api.invoke("set_proxy_takeover_for_app", args: [
                "appType": tool.id, "enabled": option != .direct, "stack": option == .stack,
            ])
            warnings = []
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func editProvider(_ entry: Entry) async {
        guard !updating, loadedTool == tool else { return }
        updating = true
        defer { updating = false }
        let app = tool.id
        do {
            let record = try await api.providerRecord(entry.id, app: app)
            editing = try ProviderDraft(app: app, id: entry.id, record: record)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct ProviderPreset: Decodable {
    struct Credential: Decodable {
        let path: [String]?
        let tomlMarker: String?

        func apply(_ key: String, to settings: inout [String: Any]) throws {
            if let path {
                guard let first = path.first else { throw NativeWorkspaceError.invalidResponse }
                if path.count == 1 {
                    settings[first] = key
                } else if path.count == 2 {
                    var fields = settings[first] as? [String: Any] ?? [:]
                    fields[path[1]] = key
                    settings[first] = fields
                } else {
                    throw NativeWorkspaceError.invalidResponse
                }
                return
            }
            guard let marker = tomlMarker,
                  let config = settings["config"] as? String else { throw NativeWorkspaceError.invalidResponse }
            let quotedMarker = "\"\(marker)\""
            let fragments = config.components(separatedBy: quotedMarker)
            guard fragments.count == 2 else {
                throw CredentialError.missingMarker
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let value = String(decoding: try encoder.encode(key), as: UTF8.self)
            settings["config"] = fragments.joined(separator: value)
        }
    }

    enum CredentialError: LocalizedError {
        case missingMarker
        var errorDescription: String? { "应用配置里的预设密钥位置已更改，请重新选择预设或改用自定义配置。" }
    }

    let name: String
    let websiteUrl: String
    let category: String
    let settings: String
    let credential: Credential
    let providerKey: String?
    let metadata: String

    static func all(for tool: WorkspaceTool) -> [Self] {
        guard let url = Bundle.main.url(forResource: "ProviderPresets", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([String: [Self]].self, from: data) else { return [] }
        return (groups[tool.id] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var categoryName: String {
        switch category {
        case "cn_official": "模型厂商"
        case "aggregator": "聚合服务"
        case "third_party": "第三方"
        case "local": "本地"
        default: "自定义"
        }
    }
}

private struct NativeProviderPresetPicker: View {
    let tool: WorkspaceTool
    let select: (ProviderPreset?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var presets = [ProviderPreset]()
    @State private var search = ""

    private var results: [ProviderPreset] {
        guard !search.isEmpty else { return presets }
        return presets.filter { $0.name.localizedStandardContains(search) || $0.websiteUrl.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { select(nil) } label: {
                        Label("自定义配置", systemImage: "slider.horizontal.3")
                    }
                }
                if !presets.isEmpty {
                    Section(tool.title + " 预设") {
                        if results.isEmpty {
                            ContentUnavailableView("找不到供应商", systemImage: "magnifyingglass")
                        }
                        ForEach(Array(results.enumerated()), id: \.offset) { _, preset in
                            Button { select(preset) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(preset.name).foregroundStyle(.primary)
                                    Text(preset.categoryName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("provider-preset")
                        }
                    }
                }
            }
            .navigationTitle("添加供应商")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索供应商")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { presets = ProviderPreset.all(for: tool) }
        }
    }
}

#if DEBUG
@MainActor
struct NativePresetPreview: View {
    @State private var draft: ProviderDraft?
    private let api = NativeWorkspaceAPI(connection: WorkspaceConnection(
        url: URL(string: "https://example.test")!, token: String(repeating: "a", count: 32)
    ))

    var body: some View {
        if let draft {
            NativeProviderEditor(api: api, draft: draft, onSaved: {})
        } else {
            NativeProviderPresetPicker(tool: .codex) { preset in
                draft = .new(app: WorkspaceTool.codex.id, preset: preset)
            }
        }
    }
}
#endif

private struct ProviderDraft: Identifiable {
    let app: String
    let id: String
    let record: [String: Any]?
    let preset: ProviderPreset?
    var name: String
    var notes: String
    var settings: String

    init(app: String, id: String, record: [String: Any]) throws {
        guard let name = record["name"] as? String,
              let configuration = record["settingsConfig"] as? [String: Any] else {
            throw NativeWorkspaceError.invalidResponse
        }
        let json = try JSONSerialization.data(withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys])
        self.init(app: app, id: id, record: record, name: name,
                  notes: record["notes"] as? String ?? "", settings: String(decoding: json, as: UTF8.self))
    }

    private init(app: String, id: String, record: [String: Any]?, preset: ProviderPreset? = nil, name: String, notes: String, settings: String) {
        self.app = app
        self.id = id
        self.record = record
        self.preset = preset
        self.name = name
        self.notes = notes
        self.settings = settings
    }

    static func new(app: String, preset: ProviderPreset? = nil) -> Self {
        .init(app: app, id: UUID().uuidString.lowercased(), record: nil, preset: preset,
              name: preset?.name ?? "", notes: "", settings: preset?.settings ?? "{\n\n}")
    }
}

private struct NativeProviderEditor: View {
    let api: NativeWorkspaceAPI
    @State var draft: ProviderDraft
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var saving = false
    @State private var editingConfig = false
    @State private var apiKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $draft.name)
                    TextField("备注", text: $draft.notes, axis: .vertical)
                    if let providerKey = draft.preset?.providerKey {
                        LabeledContent("供应商 ID", value: providerKey)
                    }
                }
                if draft.preset != nil {
                    Section("凭据") {
                        SecureField("API Key", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section("应用配置") {
                    if editingConfig || (draft.record == nil && draft.preset == nil) {
                        TextEditor(text: $draft.settings)
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("应用配置 JSON")
                            .frame(minHeight: 220)
                    } else {
                        Button("显示并编辑 JSON") { editingConfig = true }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(draft.record == nil ? "添加供应商" : "编辑供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(saving || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || (draft.preset != nil && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() async {
        guard !saving else { return }
        guard var configuration = (try? JSONSerialization.jsonObject(with: Data(draft.settings.utf8))) as? [String: Any] else {
            error = "应用配置必须是 JSON 对象。"
            return
        }
        saving = true
        defer { saving = false }
        do {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if let original = draft.record {
                var latest = try await api.providerRecord(draft.id, app: draft.app)
                let before = try JSONSerialization.data(withJSONObject: original, options: [.sortedKeys])
                let now = try JSONSerialization.data(withJSONObject: latest, options: [.sortedKeys])
                guard before == now else {
                    error = "主机上的供应商已更新。请关闭并重新打开编辑页。"
                    return
                }
                latest["name"] = name
                latest["notes"] = notes
                latest["settingsConfig"] = configuration
                let _: Bool = try await api.invoke("update_provider", args: [
                    "app": draft.app, "originalId": draft.id, "provider": latest,
                ])
            } else {
                let id = draft.preset?.providerKey ?? draft.id
                if draft.preset?.providerKey != nil, try await api.containsProvider(id, app: draft.app) {
                    error = "该预设的供应商 ID 已存在，可以在列表中编辑已有条目。"
                    return
                }
                var provider: [String: Any] = [
                    "id": id, "name": name, "notes": notes, "category": "custom", "settingsConfig": configuration,
                ]
                if let preset = draft.preset {
                    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return }
                    try preset.credential.apply(key, to: &configuration)
                    provider["settingsConfig"] = configuration
                    provider["category"] = preset.category
                    if let metadata = try JSONSerialization.jsonObject(with: Data(preset.metadata.utf8)) as? [String: Any] {
                        provider.merge(metadata) { current, _ in current }
                    }
                }
                let _: Bool = try await api.invoke("add_provider", args: [
                    "app": draft.app, "provider": provider, "addToLive": false,
                ])
            }
            await onSaved()
            dismiss()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
