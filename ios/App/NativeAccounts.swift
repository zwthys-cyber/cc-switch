import SwiftUI

struct WorkspaceAccounts: View {
    fileprivate enum Provider: String, CaseIterable, Identifiable {
        case codex = "codex_oauth", claude = "claude_official", copilot = "github_copilot", grok = "xai_oauth"
        case agy = "agy_oauth", workbuddy = "workbuddy_account", codebuddy = "codebuddy_oauth"

        var id: String { rawValue }
        var supportsDeviceLogin: Bool { self == .codex || self == .copilot || self == .grok }
        var name: String {
            switch self {
            case .codex: "Codex"
            case .claude: "Claude"
            case .copilot: "GitHub Copilot"
            case .grok: "Grok"
            case .agy: "Antigravity"
            case .workbuddy: "WorkBuddy"
            case .codebuddy: "CodeBuddy"
            }
        }

        func verificationURL(_ raw: String) -> URL? {
            guard let parts = URLComponents(string: raw), parts.scheme == "https",
                  let host = parts.host?.lowercased(), parts.port == nil || parts.port == 443,
                  parts.user == nil, parts.password == nil else { return nil }
            switch self {
            case .codex where host == "auth.openai.com" && parts.path == "/codex/device":
                return parts.url
            case .copilot where host == "github.com" && parts.path == "/login/device":
                return parts.url
            case .grok where host == "x.ai" || host.hasSuffix(".x.ai"):
                return parts.url
            default:
                return nil
            }
        }
    }

    private struct Account: Decodable, Identifiable {
        let id: String
        let login: String
        let is_default: Bool
        let reauth_required: Bool?
        let requires_reauth: Bool?

        var needsLogin: Bool { reauth_required == true || requires_reauth == true }
    }

    private struct Status: Decodable {
        let accounts: [Account]
    }

    let api: NativeWorkspaceAPI
    @State private var provider = Provider.codex
    @State private var loadedProvider: Provider?
    @State private var accounts = [Account]()
    @State private var error: String?
    @State private var updating = false
    @State private var login: Login?
    @State private var removing: Account?

    private struct Login: Identifiable {
        let id = UUID()
        let provider: Provider
        var accountID: String? = nil
    }

    var body: some View {
        List {
            Picker("账号类型", selection: $provider) {
                ForEach(Provider.allCases) { Text($0.name).tag($0) }
            }
            .disabled(updating)
            if provider != loadedProvider {
                ProgressView("正在读取授权账号")
            } else if let error {
                WorkspaceLoadError(message: error, retry: load)
            } else if accounts.isEmpty {
                ContentUnavailableView("暂无授权账号", systemImage: "person.crop.circle")
            }
            if provider == loadedProvider {
                ForEach(accounts) { account in
                    VStack(alignment: .leading, spacing: 5) {
                        if account.is_default {
                            Label(account.login, systemImage: "checkmark.circle.fill")
                        } else {
                            Button(account.login) { Task { await setDefault(account) } }
                                .disabled(updating || account.needsLogin)
                        }
                        if account.needsLogin {
                            Text("需要重新登录").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("移除", role: .destructive) { removing = account }.disabled(updating)
                        if provider == .codex && account.needsLogin {
                            Button("重新登录") { login = Login(provider: provider, accountID: account.id) }
                                .tint(.indigo).disabled(updating)
                        }
                    }
                }
            }
        }
        .navigationTitle("授权账号")
        .toolbar {
            if provider.supportsDeviceLogin {
                ToolbarItem(placement: .topBarLeading) {
                    Button("添加账号", systemImage: "person.badge.plus") { login = Login(provider: provider) }
                        .disabled(updating)
                }
            }
        }
        .sheet(item: $login, onDismiss: {
            Task { await load() }
        }) { request in
            WorkspaceDeviceLogin(api: api, provider: request.provider, accountID: request.accountID)
        }
        .alert("移除主机授权账号？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { account in
            Button("移除", role: .destructive) {
                Task { await changeAccount(account, command: "auth_remove_account") }
            }
            Button("取消", role: .cancel) {}
        } message: { account in
            Text("将从主机的 CC Switch 移除「\(account.login)」。使用此账号的供应商可能需要重新授权。")
        }
        .task(id: provider) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let current = provider
        do {
            let status: Status = try await api.invoke("auth_get_status", args: ["authProvider": current.id])
            guard !Task.isCancelled, current == provider else { return }
            accounts = status.accounts
            error = nil
            loadedProvider = current
        } catch {
            if !Task.isCancelled, current == provider {
                accounts = []
                self.error = error.localizedDescription
                loadedProvider = current
            }
        }
    }

    private func setDefault(_ account: Account) async {
        await changeAccount(account, command: "auth_set_default_account")
    }

    private func changeAccount(_ account: Account, command: String) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let _: HostEmptyResult = try await api.invoke(command, args: [
                "authProvider": provider.id, "accountId": account.id,
            ])
            await load()
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }
}

private struct WorkspaceDeviceLogin: View {
    private struct DeviceCode: Decodable {
        let device_code: String
        let user_code: String
        let verification_uri: String
        let expires_in: Int
        let interval: Int
    }

    private struct SignedIn: Decodable { let id: String }
    let api: NativeWorkspaceAPI
    let provider: WorkspaceAccounts.Provider
    let accountID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var device: DeviceCode?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") {
                        device = nil
                        self.error = nil
                        retry += 1
                    }
                } else if let device, let url = provider.verificationURL(device.verification_uri) {
                    Section("在授权页输入设备代码") {
                        Text(device.user_code).font(.title2.monospaced().bold()).textSelection(.enabled)
                        Button("复制设备代码", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = device.user_code
                        }
                        Link("打开授权页", destination: url)
                    }
                    ProgressView("正在等待授权")
                } else {
                    ProgressView("正在获取设备代码")
                }
            }
            .navigationTitle("登录 " + provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task(id: retry) { await authorize() }
        }
    }

    private func authorize() async {
        do {
            var args = ["authProvider": provider.id, "loginMethod": "device_code"]
            if let accountID { args["targetAccountId"] = accountID }
            let flow: DeviceCode = try await api.invoke("auth_start_login", args: args)
            do {
                try Task.checkCancellation()
                guard provider.verificationURL(flow.verification_uri) != nil,
                      !flow.user_code.isEmpty else { throw NativeWorkspaceError.invalidResponse }
                device = flow
                try await poll(flow)
                dismiss()
            } catch {
                Task {
                    let _: Bool? = try? await api.invoke("auth_cancel_login", args: [
                        "authProvider": provider.id, "deviceCode": flow.device_code,
                    ])
                }
                throw error
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func poll(_ flow: DeviceCode) async throws {
        let expires = Date().addingTimeInterval(Double(max(0, flow.expires_in)))
        let interval = Double(max(1, flow.interval))
        while Date().addingTimeInterval(interval) < expires {
            try await Task.sleep(for: .seconds(interval))
            let account: SignedIn? = try await api.invoke("auth_poll_for_account", args: [
                "authProvider": provider.id, "deviceCode": flow.device_code,
            ])
            if account != nil { return }
        }
        throw NativeWorkspaceError.authorizationExpired
    }
}
