import SwiftUI

struct NativeProviders: View {
    private enum Mode: String, CaseIterable, Identifiable {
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
        let id: String
        let name: String
        let category: String?
        let notes: String?
        let sortIndex: Int?
    }

    private struct Routes: Decodable {
        let warnings: [String]
    }

    let api: NativeWorkspaceAPI
    @State private var tool = WorkspaceTool.codex
    @State private var loadedTool: WorkspaceTool?
    @State private var rows = [Entry]()
    @State private var directID: String?
    @State private var mode: ModeStatus?
    @State private var selected: Entry?
    @State private var modeChange: Mode?
    @State private var search = ""
    @State private var updating = false
    @State private var error: String?
    @State private var warnings = [String]()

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
            } else {
                ProgressView("正在加载供应商")
            }
        }
        .navigationTitle("供应商")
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
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(updating || activeID == entry.id || (routingTools.contains(tool) && mode == nil))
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
            guard !Task.isCancelled, current == tool else { return }
            rows = providers.values.sorted { first, second in
                let firstOrder = first.sortIndex ?? Int.max
                let secondOrder = second.sortIndex ?? Int.max
                if firstOrder != secondOrder { return firstOrder < secondOrder }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
            directID = currentMode?.directProviderId ?? id
            mode = currentMode
            if loadedTool != current { warnings = [] }
            loadedTool = current
            error = nil
        } catch {
            guard !Task.isCancelled, current == tool else { return }
            if loadedTool != current {
                rows = []
                directID = nil
                mode = nil
                warnings = []
            }
            loadedTool = current
            self.error = error.localizedDescription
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
}
