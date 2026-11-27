import SwiftUI

struct WorkspaceHostSettings: View {
    let api: NativeWorkspaceAPI
    @State private var compression: Bool?
    @State private var diskUsage: Int64?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WorkspaceProxySettings(api: api)
                } label: { Label("路由服务", systemImage: "point.3.connected.trianglepath.dotted") }
            }
            Section("Codex") {
                if let compression {
                    Toggle("压缩新的会话日志", isOn: Binding(
                        get: { compression },
                        set: { enabled in Task { await setCompression(enabled) } }
                    ))
                    .disabled(busy)
                } else if error == nil {
                    ProgressView("正在读取设置")
                }
                if let diskUsage {
                    LabeledContent("会话占用空间", value: ByteCountFormatter.string(fromByteCount: diskUsage, countStyle: .file))
                }
                if let error { WorkspaceLoadError(message: error, retry: load) }
            }
            Section("云同步") {
                NavigationLink("WebDAV") { WorkspaceCloudSync(api: api, backend: .webdav) }
                NavigationLink("S3") { WorkspaceCloudSync(api: api, backend: .s3) }
            }
        }
        .navigationTitle("主机设置")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            compression = try await api.invoke("get_codex_session_compression")
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        diskUsage = try? await api.invoke("get_codex_sessions_disk_usage")
    }

    private func setCompression(_ enabled: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            compression = try await api.invoke("set_codex_session_compression", args: ["enabled": enabled])
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct WorkspaceCloudSync: View {
    enum Backend: String {
        case webdav, s3
        var title: String { self == .webdav ? "WebDAV" : "S3" }
    }

    private struct Configuration: Codable, Equatable {
        var enabled = false
        var autoSync = false
        var remoteRoot = "cc-switch-sync"
        var profile = "default"
        var baseUrl: String?
        var username: String?
        var password: String?
        var region: String?
        var bucket: String?
        var accessKeyId: String?
        var secretAccessKey: String?
        var endpoint: String?
        var preset: String?
    }

    private struct Settings: Decodable {
        let webdavSync: Configuration?
        let s3Sync: Configuration?
    }

    private struct Remote: Decodable {
        let empty: Bool?
        let deviceName: String?
        let createdAt: String?
        let snapshotId: String?
        let compatible: Bool?
    }

    private struct Outcome: Decodable {
        let success: Bool?
        let status: String?
        let warning: String?
    }

    private enum Action: String {
        case upload, download, clear

        var title: String {
            switch self {
            case .upload: "上传主机快照？"
            case .download: "恢复远程快照？"
            case .clear: "清除主机上的同步设置？"
            }
        }
    }

    let api: NativeWorkspaceAPI
    let backend: Backend
    @State private var saved: Configuration?
    @State private var draft = Configuration()
    @State private var secret = ""
    @State private var snapshot: Remote?
    @State private var pending: Action?
    @State private var working = false
    @State private var loaded = false
    @State private var error: String?
    @State private var message: String?

    private var canTransfer: Bool { loaded && draft == saved && draft.enabled && secret.isEmpty }

    private var preserveCredential: Bool {
        guard let saved, secret.isEmpty else { return false }
        switch backend {
        case .webdav:
            return draft.baseUrl == saved.baseUrl && draft.username == saved.username
        case .s3:
            return draft.endpoint == saved.endpoint && draft.region == saved.region && draft.accessKeyId == saved.accessKeyId
        }
    }

    var body: some View {
        Form {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if !loaded && error == nil { ProgressView("正在读取设置") }
            if loaded {
                Section {
                    Toggle("启用同步", isOn: $draft.enabled)
                    Toggle("自动上传", isOn: $draft.autoSync).disabled(!draft.enabled)
                    TextField("远程目录", text: $draft.remoteRoot)
                    TextField("配置名称", text: $draft.profile)
                }
                Section("连接") {
                    if backend == .webdav {
                        TextField("服务器地址", text: field(\.baseUrl)).keyboardType(.URL)
                        TextField("用户名", text: field(\.username))
                    } else {
                        TextField("区域", text: field(\.region))
                        TextField("存储桶", text: field(\.bucket))
                        TextField("访问密钥 ID", text: field(\.accessKeyId))
                        TextField("自定义端点（可选）", text: field(\.endpoint)).keyboardType(.URL)
                    }
                    let label = backend == .webdav ? "密码" : "访问密钥"
                    SecureField(preserveCredential ? label + "（留空保留）" : label, text: $secret)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section {
                    Button("测试连接") { Task { await saveOrTest(save: false) } }
                    Button("保存同步设置") { Task { await saveOrTest(save: true) } }
                }
                Section("快照") {
                    Button("上传主机快照", systemImage: "arrow.up.circle") { pending = .upload }
                        .disabled(!canTransfer)
                    Button("查找远程快照", systemImage: "arrow.down.circle") { Task { await inspectRemote() } }
                        .disabled(!canTransfer)
                    if saved != nil {
                        Button("清除同步设置", role: .destructive) { pending = .clear }
                    }
                }
            }
            if working { ProgressView("正在处理") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .disabled(working)
        .navigationTitle(backend.title)
        .task { await load() }
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button("确认", role: action == .upload ? nil : .destructive) { Task { await transfer(action) } }
            Button("取消", role: .cancel) {}
        } message: { action in
            switch action {
            case .upload: Text("当前主机配置将写入已保存的远程目录。")
            case .download:
                Text("将 \(snapshot?.deviceName ?? "远程设备") 的快照恢复到主机。\n\(snapshot?.createdAt ?? "")")
            case .clear: Text("主机将忘记此连接和凭据，远程快照仍保留。")
            }
        }
    }

    private func field(_ key: WritableKeyPath<Configuration, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { draft[keyPath: key] = $0 })
    }

    private func load() async {
        do {
            saved = try await readConfiguration()
            draft = saved ?? Configuration()
            secret = ""
            loaded = true
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func readConfiguration() async throws -> Configuration? {
        let settings: Settings = try await api.invoke("get_settings")
        return backend == .webdav ? settings.webdavSync : settings.s3Sync
    }

    private func saveOrTest(save: Bool) async {
        guard !working else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            if save || preserveCredential {
                guard try await readConfiguration() == saved else {
                    error = "主机上的同步设置已更新，请重新加载后再操作。"
                    return
                }
            }
            var next = draft
            if backend == .webdav { next.password = secret }
            else { next.secretAccessKey = secret }
            let config = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next))
            let command = backend.rawValue + (save ? "_sync_save_settings" : "_test_connection")
            let result: Outcome = try await api.invoke(command, args: [
                "settings": config,
                (save ? "passwordTouched" : "preserveEmptyPassword"): save ? !preserveCredential : preserveCredential,
            ])
            guard result.success == true else { throw NativeWorkspaceError.commandFailed }
            if save { await load() }
            message = save ? "设置已保存。" : "连接测试成功。"
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func inspectRemote() async {
        guard !working, canTransfer else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            guard try await readConfiguration() == saved else {
                error = "主机上的同步设置已更新，请重新加载后再操作。"
                return
            }
            let remote: Remote = try await api.invoke(backend.rawValue + "_sync_fetch_remote_info")
            guard remote.empty != true else {
                message = "远程目录暂无快照。"
                return
            }
            guard remote.compatible == true else {
                message = "远程快照与主机版本不兼容。"
                return
            }
            snapshot = remote
            pending = .download
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func transfer(_ action: Action) async {
        guard !working, action == .clear || canTransfer else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            guard try await readConfiguration() == saved else {
                error = "主机上的同步设置已更新，请重新加载后再操作。"
                return
            }
            if action == .download {
                let current: Remote = try await api.invoke(backend.rawValue + "_sync_fetch_remote_info")
                guard let id = snapshot?.snapshotId, id == current.snapshotId, current.compatible == true else {
                    message = "远程快照已变更，请重新查看。"
                    return
                }
            }
            let suffix = action == .clear ? "clear_settings" : action.rawValue
            let result: Outcome = try await api.invoke(backend.rawValue + "_sync_" + suffix)
            let confirmation: String
            switch action {
            case .upload:
                guard result.status == "uploaded" else { throw NativeWorkspaceError.commandFailed }
                confirmation = "主机快照已上传。"
            case .download:
                guard result.status == "downloaded" else { throw NativeWorkspaceError.commandFailed }
                confirmation = "主机快照已恢复。"
            case .clear:
                guard result.success == true else { throw NativeWorkspaceError.commandFailed }
                confirmation = "已清除同步设置。"
            }
            await load()
            message = result.warning ?? confirmation
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
