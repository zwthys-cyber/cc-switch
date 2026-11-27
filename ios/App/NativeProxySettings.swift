import Darwin
import SwiftUI

struct WorkspaceProxySettings: View {
    private struct Config: Codable, Equatable {
        var proxyEnabled: Bool
        var listenAddress: String
        var listenPort: Int
        var enableLogging: Bool
    }

    private struct Status: Decodable {
        let running: Bool
        let address: String
        let port: Int
        let active_connections: Int
        let total_requests: Int
    }

    private struct Started: Decodable {
        let address: String
        let port: Int
    }

    private enum ServiceChange {
        case stop, restore

        var title: String {
            switch self {
            case .stop: "停止路由服务？"
            case .restore: "退出全部应用的路由和聚合？"
            }
        }

        var detail: String {
            switch self {
            case .stop: "将停止主机上的路由服务。"
            case .restore: "主机会恢复各应用的直连配置，并停止路由服务。"
            }
        }
    }

    let api: NativeWorkspaceAPI
    @State private var snapshot: Config?
    @State private var status: Status?
    @State private var takeover = [String: Bool]()
    @State private var address = ""
    @State private var port = ""
    @State private var logging = false
    @State private var savedClientHost: String?
    @State private var clientHost = ""
    @State private var pending: ServiceChange?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    private var attachedApps: [WorkspaceTool] {
        WorkspaceTool.allCases.filter { $0.routesProviders && takeover[$0.id] == true }
    }

    var body: some View {
        Form {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working || (status == nil && error == nil) { ProgressView("正在处理") }
            if let status { service(status) }
            if let snapshot { listener(snapshot) }
            if let savedClientHost {
                Section("客户端地址") {
                    TextField("留空时使用监听地址", text: $clientHost)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存客户端地址") { Task { await saveClientHost() } }
                        .disabled(working || clientHost == savedClientHost)
                }
            }
            Section("重试、超时与熔断") {
                ForEach(WorkspaceTool.allCases.filter(\.supportsFailover)) { tool in
                    NavigationLink(tool.title) { WorkspaceProxyLimits(api: api, tool: tool) }
                }
            }
        }
        .navigationTitle("路由服务")
        .refreshable { await load() }
        .task { await load() }
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button("确认", role: .destructive) { Task { await stop(action) } }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.detail)
        }
    }

    private func service(_ status: Status) -> some View {
        Section("服务") {
            LabeledContent("状态", value: status.running ? "运行中" : "已停止")
            if status.running {
                let host = status.address.contains(":") ? "[\(status.address)]" : status.address
                LabeledContent("监听地址", value: "\(host):\(status.port)")
                LabeledContent("活跃连接", value: status.active_connections.formatted())
                LabeledContent("请求数", value: status.total_requests.formatted())
                if attachedApps.isEmpty {
                    Button("停止路由服务", role: .destructive) { pending = .stop }.disabled(working)
                }
            } else {
                Button("启动路由服务") { Task { await start() } }.disabled(working)
            }
            if !attachedApps.isEmpty {
                LabeledContent("正在接管", value: attachedApps.map(\.title).joined(separator: "、"))
                Button("恢复全部应用直连", role: .destructive) { pending = .restore }.disabled(working)
            }
        }
    }

    private func listener(_ config: Config) -> some View {
        Section("监听配置") {
            TextField("监听地址", text: $address).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("端口", text: $port).keyboardType(.numberPad)
            Toggle("记录请求日志", isOn: $logging)
            let changed = address != config.listenAddress || port != String(config.listenPort)
            Button(changed && status?.running == true ? "保存并重启路由服务" : "保存监听配置") {
                Task { await saveListener() }
            }
            .disabled(working || (!changed && logging == config.enableLogging))
        }
        .disabled(working)
    }

    private func load() async {
        do {
            async let config: Config = api.invoke("get_global_proxy_config")
            async let service: Status = api.invoke("get_proxy_status")
            async let apps: [String: Bool] = api.invoke("get_proxy_takeover_status")
            async let host: String = api.invoke("get_proxy_client_host")
            let (nextConfig, nextStatus, nextApps, nextHost) = try await (config, service, apps, host)
            guard !Task.isCancelled else { return }
            snapshot = nextConfig
            status = nextStatus
            takeover = nextApps
            address = nextConfig.listenAddress
            port = String(nextConfig.listenPort)
            logging = nextConfig.enableLogging
            savedClientHost = nextHost
            clientHost = nextHost
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func validAddress(_ value: String) -> Bool {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return value == "localhost" || value.withCString {
            inet_pton(AF_INET, $0, &ipv4) == 1 || inet_pton(AF_INET6, $0, &ipv6) == 1
        }
    }

    private func saveListener() async {
        guard let snapshot else { return }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validAddress(trimmed), let number = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1024...65535).contains(number) else {
            error = "请填写有效的 IP 地址和 1024 到 65535 之间的端口。"
            return
        }
        await perform("监听配置已保存。") {
            var latest: Config = try await api.invoke("get_global_proxy_config")
            guard latest.listenAddress == snapshot.listenAddress, latest.listenPort == snapshot.listenPort,
                  latest.enableLogging == snapshot.enableLogging else { throw SettingsConflict.changed }
            latest.listenAddress = trimmed == "localhost" ? "127.0.0.1" : trimmed
            latest.listenPort = number
            latest.enableLogging = logging
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(latest))
            let _: HostEmptyResult = try await api.invoke("update_global_proxy_config", args: ["config": payload])
        }
    }

    private func saveClientHost() async {
        let next = clientHost.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform("客户端地址已保存。") {
            let current: String = try await api.invoke("get_proxy_client_host")
            guard current == savedClientHost else { throw SettingsConflict.changed }
            let _: HostEmptyResult = try await api.invoke("set_proxy_client_host", args: ["host": next])
        }
    }

    private func start() async {
        await perform("路由服务已启动。") {
            let _: Started = try await api.invoke("start_proxy_server")
        }
    }

    private func stop(_ action: ServiceChange) async {
        await perform("路由服务已停止。") {
            let method = action == .restore ? "stop_proxy_with_restore" : "stop_proxy_server"
            let _: HostEmptyResult = try await api.invoke(method)
        }
    }

    private func perform(_ success: String, operation: () async throws -> Void) async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            try await operation()
            await load()
            message = success
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }
}

struct WorkspaceProxyLimits: View {
    private struct Config: Codable, Equatable {
        var appType = ""
        var enabled = false
        var autoFailoverEnabled = false
        var maxRetries = 0
        var streamingFirstByteTimeout = 60
        var streamingIdleTimeout = 0
        var nonStreamingTimeout = 600
        var circuitFailureThreshold = 5
        var circuitSuccessThreshold = 2
        var circuitTimeoutSeconds = 60
        var circuitErrorRateThreshold = 0.5
        var circuitMinRequests = 5
    }

    let api: NativeWorkspaceAPI
    let tool: WorkspaceTool
    @State private var saved: Config?
    @State private var draft = Config()
    @State private var errorRate = 50.0
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    private var currentDraft: Config {
        var value = draft
        if errorRate != value.circuitErrorRateThreshold * 100 {
            value.circuitErrorRateThreshold = errorRate / 100
        }
        return value
    }

    var body: some View {
        Form {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if saved != nil {
                Section("请求") {
                    field("最多重试次数", $draft.maxRetries, range: 0...10)
                    field("流式首字超时（秒）", $draft.streamingFirstByteTimeout, range: 1...120)
                    field("流式空闲超时（秒）", $draft.streamingIdleTimeout, range: 0...600)
                    field("非流式超时（秒）", $draft.nonStreamingTimeout, range: 60...1200)
                }
                Section("熔断") {
                    field("连续失败阈值", $draft.circuitFailureThreshold, range: 1...20)
                    field("恢复成功阈值", $draft.circuitSuccessThreshold, range: 1...10)
                    field("熔断冷却（秒）", $draft.circuitTimeoutSeconds, range: 0...300)
                    LabeledContent("错误率阈值（%）") {
                        TextField("0–100", value: $errorRate, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    field("最少请求数", $draft.circuitMinRequests, range: 5...100)
                }
                Button("保存应用设置") { Task { await save() } }
                    .disabled(currentDraft == saved)
            } else if error == nil {
                ProgressView("正在读取应用设置")
            }
            if working { ProgressView("正在保存") }
        }
        .disabled(working)
        .navigationTitle(tool.title + " 路由设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func field(_ name: String, _ binding: Binding<Int>, range: ClosedRange<Int>) -> some View {
        LabeledContent(name) {
            TextField("\(range.lowerBound)–\(range.upperBound)", value: binding, format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }

    private func load() async {
        do {
            let value: Config = try await api.invoke("get_proxy_config_for_app", args: ["appType": tool.id])
            saved = value
            draft = value
            errorRate = value.circuitErrorRateThreshold * 100
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        guard !working, let saved else { return }
        let desired = currentDraft
        let ranges: [(Int, ClosedRange<Int>)] = [
            (desired.maxRetries, 0...10), (desired.streamingFirstByteTimeout, 1...120),
            (desired.streamingIdleTimeout, 0...600), (desired.nonStreamingTimeout, 60...1200),
            (desired.circuitFailureThreshold, 1...20), (desired.circuitSuccessThreshold, 1...10),
            (desired.circuitTimeoutSeconds, 0...300), (desired.circuitMinRequests, 5...100),
        ]
        guard ranges.allSatisfy({ $0.1.contains($0.0) }), (0...100).contains(errorRate) else {
            error = "部分设置超出输入框显示的范围。"
            return
        }
        working = true
        message = nil
        defer { working = false }
        do {
            let latest: Config = try await api.invoke("get_proxy_config_for_app", args: ["appType": tool.id])
            var baseline = saved
            baseline.enabled = latest.enabled
            baseline.autoFailoverEnabled = latest.autoFailoverEnabled
            guard baseline == latest else { throw SettingsConflict.changed }
            var next = desired
            next.enabled = latest.enabled
            next.autoFailoverEnabled = latest.autoFailoverEnabled
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next))
            let _: HostEmptyResult = try await api.invoke("update_proxy_config_for_app", args: ["config": payload])
            await load()
            message = "应用路由设置已保存。"
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }
}

private enum SettingsConflict: LocalizedError {
    case changed
    var errorDescription: String? { "主机上的设置已更新，请重新加载后再保存。" }
}
