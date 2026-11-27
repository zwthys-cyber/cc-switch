import SwiftUI

struct WorkspacePlugins: View {
    private enum Page: String, CaseIterable, Identifiable {
        case installed = "已安装", catalog = "发现", marketplaces = "市场"
        var id: Self { self }
    }

    private struct Plugin: Decodable, Identifiable {
        let id: String
        let name: String
        let displayName: String?
        let description: String?
        let marketplace: String
        let version: String?
        let installed: Bool
        let enabled: Bool
        let manageable: Bool
        let removable: Bool?
        let installable: Bool

        var title: String { displayName ?? name }
    }

    private struct Marketplace: Decodable, Identifiable {
        let name: String
        let source: String?
        let removable: Bool
        var id: String { name }
    }

    private struct Outcome: Decodable {
        let message: String?
        let needsConfiguration: Bool?
    }

    private enum Action {
        case install(Plugin), uninstall(Plugin), update(Plugin), enable(Plugin, Bool)
        case addMarket(String), removeMarket(Marketplace), refresh

        var command: String {
            switch self {
            case .install: "install_plugin"
            case .uninstall: "uninstall_plugin"
            case .update: "update_plugin"
            case .enable: "set_plugin_enabled"
            case .addMarket: "add_plugin_marketplace"
            case .removeMarket: "remove_plugin_marketplace"
            case .refresh: "refresh_plugin_marketplaces"
            }
        }

        var args: [String: Any] {
            switch self {
            case let .install(item), let .uninstall(item), let .update(item): ["id": item.id]
            case let .enable(item, enabled): ["id": item.id, "enabled": enabled]
            case let .addMarket(source): ["source": source]
            case let .removeMarket(market): ["name": market.name]
            case .refresh: [:]
            }
        }

        var name: String {
            switch self {
            case .install: "安装"
            case .uninstall: "卸载"
            case .removeMarket: "移除市场"
            case .update: "更新"
            case .enable: "更改启用状态"
            case .addMarket: "添加市场"
            case .refresh: "刷新目录"
            }
        }

        var confirmation: String {
            switch self {
            case let .install(item):
                "「\(item.title)」将在主机上安装。请确认你信任这个插件及其来源。"
            case let .uninstall(item):
                "将从主机卸载「\(item.title)」。"
            case let .removeMarket(market):
                "将从主机移除「\(market.name)」市场。"
            default: name
            }
        }
    }

    private struct Request: Equatable {
        var tool = WorkspaceTool.codex
        var page = Page.installed
    }

    let api: NativeWorkspaceAPI
    @State private var request = Request()
    @State private var loaded: Request?
    @State private var plugins = [Plugin]()
    @State private var markets = [Marketplace]()
    @State private var search = ""
    @State private var source = ""
    @State private var addingMarket = false
    @State private var pending: Action?
    @State private var working = false
    @State private var error: String?
    @State private var notice: String?

    private var managesMarkets: Bool {
        [.claude, .codex, .grokbuild].contains(request.tool)
    }

    var body: some View {
        List {
            Section {
                Picker("应用", selection: $request.tool) {
                    ForEach(WorkspaceTool.pluginApps) { Text($0.title).tag($0) }
                }
                Picker("插件列表", selection: $request.page) {
                    ForEach(Page.allCases.filter { $0 != .marketplaces || managesMarkets }) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .pickerStyle(.segmented)
            }
            .disabled(working)

            if working { ProgressView("正在更新主机") }
            if let notice, loaded == request { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if let error, loaded == request { WorkspaceLoadError(message: error, retry: load) }
            if loaded != request {
                ProgressView("正在加载插件")
            } else if request.page == .marketplaces {
                marketplaceRows
            } else {
                pluginRows
            }
        }
        .navigationTitle("插件")
        .searchable(text: $search, prompt: "搜索名称")
        .task(id: request) { await load() }
        .onChange(of: request.tool) {
            if !managesMarkets && request.page == .marketplaces { request.page = .installed }
        }
        .refreshable { await load() }
        .alert("添加插件市场", isPresented: $addingMarket) {
            TextField("市场来源", text: $source).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("添加") {
                let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { Task { await run(.addMarket(value)) } }
            }
            Button("取消", role: .cancel) {}
        }
        .alert(pending?.name ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button("确认") { Task { await run(action) } }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.confirmation)
        }
    }

    @ViewBuilder
    private var marketplaceRows: some View {
        Section {
            Button("添加市场", systemImage: "plus") { source = ""; addingMarket = true }
                .disabled(working)
            Button("刷新市场目录", systemImage: "arrow.clockwise") { Task { await run(.refresh) } }
                .disabled(working)
        }
        Section("市场") {
            ForEach(markets.filter { matches($0.name) }) { market in
                VStack(alignment: .leading, spacing: 5) {
                    Text(market.name)
                    if let source = market.source { Text(source).font(.caption).foregroundStyle(.secondary) }
                }
                .swipeActions(allowsFullSwipe: false) {
                    if market.removable {
                        Button("移除", role: .destructive) { pending = .removeMarket(market) }.disabled(working)
                    }
                }
            }
        }
    }

    private var pluginRows: some View {
        let filtered = plugins.filter { matches($0.title) || (!search.isEmpty && matches($0.marketplace)) }
        return Section {
            if request.page == .catalog && request.tool != .mcode {
                Button("刷新目录", systemImage: "arrow.clockwise") { Task { await run(.refresh) } }
                    .disabled(working)
            }
            if filtered.isEmpty, error == nil {
                ContentUnavailableView(search.isEmpty ? "暂无插件" : "找不到插件",
                                       systemImage: "puzzlepiece.extension")
            }
            ForEach(filtered) { plugin in
                DisclosureGroup {
                    if let description = plugin.description, !description.isEmpty {
                        Text(description).font(.footnote).foregroundStyle(.secondary)
                    }
                    if request.page == .catalog {
                        if plugin.installed {
                            Label("已安装", systemImage: "checkmark.circle")
                        } else if plugin.installable {
                            Button("安装", systemImage: "arrow.down.circle") { pending = .install(plugin) }
                        }
                    } else {
                        Toggle("已启用", isOn: Binding(
                            get: { plugins.first { $0.id == plugin.id }?.enabled ?? plugin.enabled },
                            set: { enabled in Task { await run(.enable(plugin, enabled)) } }
                        ))
                        .disabled(!plugin.manageable)
                        if plugin.removable ?? plugin.manageable {
                            if request.tool != .mcode {
                                Button("检查更新", systemImage: "arrow.triangle.2.circlepath") {
                                    Task { await run(.update(plugin)) }
                                }
                            }
                            Button("卸载", role: .destructive) { pending = .uninstall(plugin) }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(plugin.title)
                        let detail = [plugin.marketplace, plugin.version].compactMap { $0 }.filter { !$0.isEmpty }
                        if !detail.isEmpty {
                            Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(working)
            }
        }
    }

    private func matches(_ value: String) -> Bool {
        search.isEmpty || value.localizedStandardContains(search)
    }

    private func load() async {
        let target = request
        do {
            if target.page == .marketplaces {
                guard managesMarkets else { return }
                let result: [Marketplace] = try await api.invoke("list_plugin_marketplaces", args: ["app": target.tool.id])
                guard !Task.isCancelled, request == target else { return }
                markets = result
            } else {
                let command = target.page == .installed ? "list_installed_plugins" : "list_plugin_catalog"
                let result: [Plugin] = try await api.invoke(command, args: ["app": target.tool.id])
                guard !Task.isCancelled, request == target else { return }
                plugins = result
            }
            if loaded != target { notice = nil }
            loaded = target
            error = nil
        } catch {
            guard !Task.isCancelled, request == target else { return }
            if loaded != target { plugins = []; markets = []; notice = nil }
            loaded = target
            self.error = error.localizedDescription
        }
    }

    private func run(_ action: Action) async {
        guard !working, loaded == request else { return }
        working = true
        notice = nil
        defer { working = false }
        var args = action.args
        args["app"] = request.tool.id
        do {
            let result: Outcome = try await api.invoke(action.command, args: args)
            await load()
            notice = result.message ?? (result.needsConfiguration == true ? "请在主机上的应用里完成插件配置。" : nil)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
