import SwiftUI

enum WorkspaceRoutingMode: String, CaseIterable, Decodable, Identifiable {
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

struct WorkspaceAppRoutingStatus: Decodable {
    let mode: WorkspaceRoutingMode
    let routeProviderId: String?
    let directProviderId: String?
}

extension WorkspaceTool {
    var routesProviders: Bool {
        [.claude, .claudeDesktop, .codex, .gemini, .grokbuild].contains(self)
    }

    var aggregatesModels: Bool {
        [.claude, .claudeDesktop, .codex].contains(self)
    }

    var supportsFailover: Bool { routesProviders && self != .claudeDesktop }
}

struct WorkspaceRouting: View {
    private struct Provider: Decodable, Identifiable {
        let id: String
        let name: String
        let sortIndex: Int?
        let category: String?
    }

    private struct Member: Decodable, Identifiable {
        let providerId: String
        let modelIds: [String]
        let route: Bool
        var id: String { providerId }
    }

    private struct Stack: Decodable {
        struct Clients: Decodable {
            let daemon: Bool
            let others: Bool
            let unverified: Bool?
        }
        let active: Bool
        let members: [Member]
        let notice: String?
        let staleClients: Clients?
    }

    private struct QueueItem: Decodable, Identifiable {
        let providerId: String
        let providerName: String
        let sortIndex: Int?
        var id: String { providerId }
    }

    private struct Health: Decodable {
        let is_healthy: Bool
        let consecutive_failures: Int
    }

    private enum Action {
        case primary(Provider), member(String, String, Bool), automatic(Bool), queue(String, String, Bool)
        case adoptCatalog, restartDaemon

        var title: String {
            switch self {
            case .primary: "设为默认路由？"
            case let .member(_, _, enabled): enabled ? "加入聚合？" : "移出聚合？"
            case let .automatic(enabled): enabled ? "开启自动故障转移？" : "关闭自动故障转移？"
            case let .queue(_, _, enabled): enabled ? "加入故障转移队列？" : "移出故障转移队列？"
            case .adoptCatalog: "改用 CC Switch 模型目录？"
            case .restartDaemon: "重启 Codex 守护进程？"
            }
        }

        var detail: String {
            switch self {
            case let .primary(provider): "默认路由将指向「\(provider.name)」。"
            case let .member(_, name, enabled): "将「\(name)」\(enabled ? "加入" : "移出")聚合名单。"
            case let .automatic(enabled):
                enabled ? "路由会按队列顺序选择可用供应商。" : "路由将恢复使用默认供应商。"
            case let .queue(_, name, enabled): "将「\(name)」\(enabled ? "加入" : "移出")故障转移队列。"
            case .adoptCatalog: "主机将改用 CC Switch 为 Codex 发布的聚合模型目录。"
            case .restartDaemon: "正在运行的 Codex 任务会中断。"
            }
        }
    }

    let api: NativeWorkspaceAPI
    let tool: WorkspaceTool
    let onChanged: () async -> Void
    @State private var mode: WorkspaceAppRoutingStatus?
    @State private var providers: [String: Provider] = [:]
    @State private var stack: Stack?
    @State private var stackError: String?
    @State private var queue = [QueueItem]()
    @State private var failover: Bool?
    @State private var failoverError: String?
    @State private var health = [String: Health]()
    @State private var pending: Action?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    private var appArgs: [String: String] { ["appType": tool.id] }
    private var allProviders: [Provider] {
        providers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working { ProgressView("正在更新主机") }
            if let mode {
                targetSection(mode)
                if tool.aggregatesModels { stackSection }
                if tool.supportsFailover { failoverSection(mode) }
            } else if error == nil {
                ProgressView("正在读取路由")
            }
        }
        .navigationTitle("路由与聚合")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button("确认", role: isDestructive(action) ? .destructive : nil) {
                Task { await change(action) }
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.detail)
        }
    }

    private func targetSection(_ mode: WorkspaceAppRoutingStatus) -> some View {
        Section("连接") {
            LabeledContent("应用", value: tool.title)
            LabeledContent("生效模式", value: mode.mode.title)
            Menu {
                ForEach(allProviders) { provider in
                    Button {
                        pending = .primary(provider)
                    } label: {
                        if mode.routeProviderId == provider.id {
                            Label(provider.name, systemImage: "checkmark")
                        } else {
                            Text(provider.name)
                        }
                    }
                    .disabled(mode.routeProviderId == provider.id)
                }
            } label: {
                LabeledContent("默认路由", value: name(mode.routeProviderId))
            }
            .disabled(working || allProviders.isEmpty)
            if tool.supportsFailover {
                NavigationLink("重试、超时与熔断") { WorkspaceProxyLimits(api: api, tool: tool) }
            }
        }
    }

    @ViewBuilder
    private var stackSection: some View {
        Section("聚合名单") {
            if let stackError {
                WorkspaceLoadError(message: stackError, retry: load)
            } else if let stack {
                if let notice = stack.notice {
                    Text(noticeText(notice)).font(.footnote).foregroundStyle(.secondary)
                    if tool == .codex && stack.active && notice == "routeOwnsCatalog" {
                        Button("改用 CC Switch 目录") { pending = .adoptCatalog }.disabled(working)
                    }
                }
                if let clients = stack.staleClients, clients.daemon || clients.others {
                    Text(clients.unverified == true ? "Codex 可能仍在使用旧模型目录。"
                         : "部分 Codex 客户端需要重启才能读取模型目录。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if clients.daemon {
                        Button("重启 Codex 守护进程") { pending = .restartDaemon }.disabled(working)
                    }
                }
                ForEach(stack.members) { member in
                    memberRow(member, active: stack.active)
                }
                let ids = Set(stack.members.map(\.id))
                let available = allProviders.filter { !ids.contains($0.id) && $0.category != "official" }
                if !available.isEmpty {
                    Menu {
                        ForEach(available) { provider in
                            Button(provider.name) { pending = .member(provider.id, provider.name, true) }
                        }
                    } label: { Label("加入供应商", systemImage: "plus.circle") }
                    .disabled(working)
                }
            }
        }
    }

    private func memberRow(_ member: Member, active: Bool) -> some View {
        DisclosureGroup {
            ForEach(member.modelIds, id: \.self) { model in
                Text(model).font(.footnote.monospaced()).textSelection(.enabled)
            }
            if !(active && member.route) {
                Button("移出聚合", role: .destructive) {
                    pending = .member(member.id, name(member.id), false)
                }
                .buttonStyle(.borderless)
                .disabled(working)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name(member.id)).font(.body.weight(.medium))
                Text(member.route ? "默认路由" : "\(member.modelIds.count) 个模型")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func failoverSection(_ mode: WorkspaceAppRoutingStatus) -> some View {
        Section("故障转移") {
            if let failoverError {
                WorkspaceLoadError(message: failoverError, retry: load)
            } else if let failover {
                Toggle("自动故障转移", isOn: Binding(
                    get: { failover },
                    set: { value in if value != failover { pending = .automatic(value) } }
                ))
                .disabled(working || (mode.mode != .route && !failover))
                if mode.mode != .route && !failover {
                    Text("进入路由模式后可开启自动故障转移。").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(queue.enumerated()), id: \.element.id) { index, item in
                    queueRow(item, index: index)
                }
                let ids = Set(queue.map(\.id))
                let remaining = allProviders.filter { !ids.contains($0.id) }
                if !remaining.isEmpty {
                    Menu {
                        ForEach(remaining) { provider in
                            Button(provider.name) { pending = .queue(provider.id, provider.name, true) }
                        }
                    } label: { Label("添加备用供应商", systemImage: "plus.circle") }
                    .disabled(working)
                }
            }
        }
    }

    private func queueRow(_ item: QueueItem, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(index + 1). \(item.providerName)")
            if let status = health[item.id] {
                Text(status.is_healthy ? "健康" : "连续失败 \(status.consecutive_failures) 次")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            Button("查看健康状态", systemImage: "heart.text.square") { Task { await readHealth(item.id) } }
                .disabled(working)
            Button("上移", systemImage: "arrow.up") { Task { await move(item, delta: -1) } }
                .disabled(working || index == 0)
            Button("下移", systemImage: "arrow.down") { Task { await move(item, delta: 1) } }
                .disabled(working || index + 1 >= queue.count)
            Button(role: .destructive) { pending = .queue(item.id, item.providerName, false) } label: {
                Label("移出队列", systemImage: "minus.circle")
            }
            .disabled(working)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("移除", role: .destructive) { pending = .queue(item.id, item.providerName, false) }.disabled(working)
        }
    }

    private func name(_ id: String?) -> String {
        guard let id else { return "未选择" }
        return providers[id]?.name ?? id
    }

    private func noticeText(_ notice: String) -> String {
        switch notice {
        case "routeOwnsCatalog": "默认供应商正在使用自己的模型目录。"
        case "officialModelsBundled": "暂时使用 Codex 自带的官方模型列表。"
        case "officialModelsUnavailable": "暂时无法读取官方模型列表。"
        case "officialModelsOutdated": "主机上的 Codex 版本较旧，部分模型可能无法显示。"
        default: "主机模型目录有待检查。"
        }
    }

    private func isDestructive(_ action: Action) -> Bool {
        if case .restartDaemon = action { return true }
        return false
    }

    private func load() async {
        do {
            async let view: WorkspaceAppRoutingStatus = api.invoke("get_app_mode", args: appArgs)
            async let items: [String: Provider] = api.invoke("get_providers", args: ["app": tool.id])
            let (next, rows) = try await (view, items)
            guard !Task.isCancelled else { return }
            mode = next
            providers = rows
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            return
        }
        if tool.aggregatesModels {
            do {
                stack = try await api.invoke("get_proxy_stack", args: appArgs)
                stackError = nil
            } catch {
                if !Task.isCancelled { stackError = error.localizedDescription }
            }
        }
        if tool.supportsFailover {
            do {
                async let enabled: Bool = api.invoke("get_auto_failover_enabled", args: appArgs)
                async let rows: [QueueItem] = api.invoke("get_failover_queue", args: appArgs)
                let (status, items) = try await (enabled, rows)
                guard !Task.isCancelled else { return }
                failover = status
                queue = items
                failoverError = nil
            } catch {
                if !Task.isCancelled { failoverError = error.localizedDescription }
            }
        }
    }

    private func change(_ action: Action) async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            switch action {
            case let .primary(provider):
                struct Outcome: Decodable { let kind: String }
                let result: Outcome = try await api.invoke("set_proxy_route", args: [
                    "appType": tool.id, "providerId": provider.id,
                ])
                message = result.kind == "remembered" ? "已保存默认路由。" : "默认路由已更新。"
            case let .member(id, _, enabled):
                let _: String? = try await api.invoke("set_proxy_stack_member", args: [
                    "appType": tool.id, "providerId": id, "enabled": enabled,
                ])
            case let .automatic(enabled):
                let _: HostEmptyResult = try await api.invoke("set_auto_failover_enabled", args: [
                    "appType": tool.id, "enabled": enabled,
                ])
            case let .queue(id, _, enabled):
                let method = enabled ? "add_to_failover_queue" : "remove_from_failover_queue"
                let _: HostEmptyResult = try await api.invoke(method, args: ["appType": tool.id, "providerId": id])
            case .adoptCatalog:
                let _: String? = try await api.invoke("adopt_codex_stack_catalog")
            case .restartDaemon:
                let result: String = try await api.invoke("restart_codex_app_server_daemon")
                message = result == "restarted" ? "Codex 守护进程已重启。" : "主机当前没有运行 Codex 守护进程。"
            }
            await load()
            await onChanged()
        } catch {
            if !Task.isCancelled {
                await load()
                await onChanged()
                self.error = error.localizedDescription
            }
        }
    }

    private func move(_ item: QueueItem, delta: Int) async {
        guard !working, let index = queue.firstIndex(where: { $0.id == item.id }),
              queue.indices.contains(index + delta) else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let rows: [QueueItem] = try await api.invoke("get_failover_queue", args: appArgs)
            guard rows.map(\.id) == queue.map(\.id), rows.map(\.sortIndex) == queue.map(\.sortIndex) else {
                await load()
                error = "主机上的队列已更新，请查看新顺序后再操作。"
                return
            }
            var order = rows.map(\.id)
            order.swapAt(index, index + delta)
            var slots = rows.enumerated().map { index, row in
                row.sortIndex ?? providers[row.id]?.sortIndex ?? index
            }.sorted()
            for index in slots.indices.dropFirst() where slots[index] <= slots[index - 1] {
                guard slots[index - 1] < Int.max else { throw NativeWorkspaceError.invalidResponse }
                slots[index] = slots[index - 1] + 1
            }
            let updates: [[String: Any]] = zip(order, slots).map { ["id": $0.0, "sortIndex": $0.1] }
            let changed: Bool = try await api.invoke("update_providers_sort_order", args: ["app": tool.id, "updates": updates])
            guard changed else { throw NativeWorkspaceError.commandFailed }
            await load()
            await onChanged()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func readHealth(_ id: String) async {
        do {
            health[id] = try await api.invoke("get_provider_health", args: ["appType": tool.id, "providerId": id])
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
