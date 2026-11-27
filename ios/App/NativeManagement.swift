import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceTool: String, CaseIterable, Identifiable {
    case claude, codex, gemini, grokbuild, opencode, openclaw, agy, copilot, dsh, kimi
    case workbuddy, codebuddy, mcode, hermes, pi, omp, zcode
    case claudeDesktop = "claude-desktop"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .grokbuild: "Grok Build"
        case .opencode: "OpenCode"
        case .openclaw: "OpenClaw"
        case .agy: "Antigravity"
        case .copilot: "GitHub Copilot"
        case .dsh: "DeepSeek Harness"
        case .kimi: "Kimi"
        case .workbuddy: "WorkBuddy"
        case .codebuddy: "CodeBuddy"
        case .mcode: "MiniMax Code"
        case .hermes: "Hermes Agent"
        case .pi: "Pi"
        case .omp: "Oh My Pi"
        case .zcode: "ZCode"
        }
    }

    static let pluginApps: [Self] = [.claude, .codex, .grokbuild, .mcode, .openclaw, .pi, .agy]
    static let profileApps: [Self] = [.claude, .codex, .claudeDesktop]
    static let integrationApps = allCases.filter { $0 != .claudeDesktop && $0 != .openclaw }
}

struct NativeManagementLinks: View {
    let api: NativeWorkspaceAPI

    var body: some View {
        Section("主机管理") {
            NavigationLink {
                WorkspaceIntegrations(api: api, kind: .mcp)
            } label: { Label("MCP", systemImage: "point.3.connected.trianglepath.dotted") }
            NavigationLink {
                WorkspaceIntegrations(api: api, kind: .skills)
            } label: { Label("Skills", systemImage: "sparkles") }
            NavigationLink {
                WorkspacePrompts(api: api)
            } label: { Label("提示词", systemImage: "text.quote") }
            NavigationLink {
                WorkspacePlugins(api: api)
            } label: { Label("插件", systemImage: "puzzlepiece.extension") }
            NavigationLink {
                WorkspaceProfiles(api: api)
            } label: { Label("项目配置", systemImage: "square.stack") }
            NavigationLink {
                WorkspaceAccounts(api: api)
            } label: { Label("授权账号", systemImage: "key") }
            NavigationLink {
                WorkspaceBackups(api: api)
            } label: { Label("备份与导入", systemImage: "externaldrive") }
        }
    }
}

private struct WorkspaceIntegrations: View {
    enum Kind {
        case mcp, skills
        var title: String { self == .mcp ? "MCP" : "Skills" }
    }

    struct Entry: Decodable, Identifiable {
        let id: String
        let name: String
        let description: String?
        var apps: [String: Bool]
    }

    let api: NativeWorkspaceAPI
    let kind: Kind
    @State private var entries: [Entry]?
    @State private var search = ""
    @State private var error: String?
    @State private var updating = false

    var body: some View {
        List {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let entries {
                if entries.isEmpty, error == nil {
                    ContentUnavailableView("暂无\(kind.title)", systemImage: "tray")
                }
                ForEach(entries.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { item in
                    DisclosureGroup(item.name) {
                        if let description = item.description, !description.isEmpty {
                            Text(description).font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(WorkspaceTool.integrationApps) { app in
                            Toggle(app.title, isOn: Binding(
                                get: { (entries.first { $0.id == item.id } ?? item).apps[app.id] ?? false },
                                set: { value in Task { await update(item, app: app, enabled: value) } }
                            ))
                            .disabled(updating)
                        }
                    }
                }
            } else if error == nil {
                ProgressView("正在加载")
            }
        }
        .navigationTitle(kind.title)
        .searchable(text: $search)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            let result: [Entry]
            switch kind {
            case .mcp:
                let servers: [String: Entry] = try await api.invoke("get_mcp_servers")
                result = Array(servers.values)
            case .skills:
                result = try await api.invoke("get_installed_skills")
            }
            entries = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func update(_ entry: Entry, app: WorkspaceTool, enabled: Bool) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let args: [String: Any] = ["app": app.id, "enabled": enabled]
            switch kind {
            case .mcp:
                var payload = args
                payload["serverId"] = entry.id
                let _: HostEmptyResult = try await api.invoke("toggle_mcp_app", args: payload)
            case .skills:
                var payload = args
                payload["id"] = entry.id
                let _: Bool = try await api.invoke("toggle_skill_app", args: payload)
            }
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct HostEmptyResult: Decodable {
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard value.decodeNil() else { throw NativeWorkspaceError.invalidResponse }
    }
}

private struct WorkspacePrompts: View {
    struct Prompt: Identifiable, Codable {
        var id: String
        var name: String
        var content: String
        var description: String?
        var enabled: Bool
        var createdAt: Int?
        var updatedAt: Int?

        static var new: Self {
            .init(id: UUID().uuidString.lowercased(), name: "", content: "", enabled: false)
        }
    }

    let api: NativeWorkspaceAPI
    @State private var tool = WorkspaceTool.codex
    @State private var prompts: [Prompt]?
    @State private var loadedTool: WorkspaceTool?
    @State private var editing: Prompt?
    @State private var deletion: Prompt?
    @State private var error: String?
    @State private var updating = false

    var body: some View {
        List {
            Picker("应用", selection: $tool) {
                ForEach(WorkspaceTool.allCases.filter { $0 != .claudeDesktop && $0 != .openclaw && $0 != .pi }) {
                    Text($0.title).tag($0)
                }
            }
            .disabled(updating)
            if let error, loadedTool == tool { WorkspaceLoadError(message: error, retry: load) }
            if let prompts, loadedTool == tool {
                ForEach(prompts) { prompt in
                    Button { editing = prompt } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            if prompt.enabled {
                                Label(prompt.name, systemImage: "checkmark.circle.fill")
                            } else {
                                Text(prompt.name)
                            }
                            if let description = prompt.description {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { deletion = prompt }
                        if !prompt.enabled {
                            Button("启用") { Task { await change("enable_prompt", prompt: prompt) } }
                        }
                    }
                    .disabled(updating)
                }
            } else if loadedTool != tool {
                ProgressView("正在加载提示词")
            }
        }
        .navigationTitle("提示词")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("添加提示词", systemImage: "plus") { editing = .new }
                    .disabled(updating || loadedTool != tool)
            }
        }
        .task(id: tool) { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { prompt in
            PromptEditor(prompt: prompt) { change in
                let data = try JSONEncoder().encode(change)
                let record = try JSONSerialization.jsonObject(with: data)
                let _: HostEmptyResult = try await api.invoke("upsert_prompt", args: [
                    "app": tool.id, "id": change.id, "prompt": record,
                ])
                await load()
            }
        }
        .alert("删除提示词？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { prompt in
            Button("删除", role: .destructive) { Task { await change("delete_prompt", prompt: prompt) } }
            Button("取消", role: .cancel) {}
        } message: { prompt in
            Text(prompt.name)
        }
    }

    private func load() async {
        let current = tool
        do {
            let result: [String: Prompt] = try await api.invoke("get_prompts", args: ["app": current.id])
            guard !Task.isCancelled, tool == current else { return }
            prompts = result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loadedTool = current
            error = nil
        } catch {
            if !Task.isCancelled, tool == current {
                prompts = nil
                loadedTool = current
                self.error = error.localizedDescription
            }
        }
    }

    private func change(_ command: String, prompt: Prompt) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let _: HostEmptyResult = try await api.invoke(command, args: ["app": tool.id, "id": prompt.id])
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private struct PromptEditor: View {
        @State var prompt: Prompt
        let save: (Prompt) async throws -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var error: String?
        @State private var saving = false

        var body: some View {
            NavigationStack {
                Form {
                    TextField("名称", text: $prompt.name)
                    Section("正文") {
                        TextEditor(text: $prompt.content).frame(minHeight: 240)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle("编辑提示词")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { Task { await submit() } }
                            .disabled(saving || prompt.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .interactiveDismissDisabled(saving)
            }
        }

        private func submit() async {
            guard !saving else { return }
            saving = true
            defer { saving = false }
            do {
                var clean = prompt
                clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
                try await save(clean)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct WorkspacePlugins: View {
    private struct Plugin: Decodable, Identifiable {
        let id: String
        let name: String
        let displayName: String?
        let description: String?
        let enabled: Bool
        let manageable: Bool
    }

    private struct PluginOutcome: Decodable {
        let changed: Bool
    }

    let api: NativeWorkspaceAPI
    @State private var tool = WorkspaceTool.codex
    @State private var loadedTool: WorkspaceTool?
    @State private var plugins: [Plugin] = []
    @State private var updating = false
    @State private var error: String?

    var body: some View {
        List {
            Picker("应用", selection: $tool) {
                ForEach(WorkspaceTool.pluginApps) { Text($0.title).tag($0) }
            }
            .disabled(updating)
            if let error, tool == loadedTool { WorkspaceLoadError(message: error, retry: load) }
            if loadedTool != tool {
                ProgressView("正在加载插件")
            } else if plugins.isEmpty, error == nil {
                ContentUnavailableView("暂无已安装插件", systemImage: "puzzlepiece.extension")
            }
            if loadedTool == tool {
                ForEach(plugins) { plugin in
                    Toggle(isOn: Binding(get: { plugin.enabled }, set: { enabled in
                        Task { await toggle(plugin, enabled: enabled) }
                    })) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(plugin.displayName ?? plugin.name)
                            if let description = plugin.description {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!plugin.manageable || updating)
                }
            }
        }
        .navigationTitle("插件")
        .task(id: tool) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let current = tool
        do {
            let items: [Plugin] = try await api.invoke("list_installed_plugins", args: ["app": current.id])
            guard !Task.isCancelled, tool == current else { return }
            plugins = items
            loadedTool = current
            error = nil
        } catch {
            if !Task.isCancelled, tool == current {
                plugins = []
                loadedTool = current
                self.error = error.localizedDescription
            }
        }
    }

    private func toggle(_ plugin: Plugin, enabled: Bool) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let _: PluginOutcome = try await api.invoke("set_plugin_enabled", args: [
                "app": tool.id, "id": plugin.id, "enabled": enabled,
            ])
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct WorkspaceProfiles: View {
    private struct Profile: Decodable, Identifiable {
        let id: String
        let name: String
    }

    private struct Response: Decodable {
        let profiles: [Profile]
        let currentIds: [String: String?]
    }

    let api: NativeWorkspaceAPI
    @State private var selected = WorkspaceTool.codex
    @State private var response: Response?
    @State private var pending: Profile?
    @State private var title = ""
    @State private var showingAdd = false
    @State private var updating = false
    @State private var warnings = [String]()
    @State private var error: String?

    var body: some View {
        List {
            Picker("应用", selection: $selected) {
                ForEach(WorkspaceTool.profileApps) { Text($0.title).tag($0) }
            }
            .disabled(updating)
            if let error { WorkspaceLoadError(message: error, retry: load) }
            ForEach(warnings, id: \.self) { Text($0).font(.footnote) }
            if let response {
                let active = response.currentIds[selected == .claudeDesktop ? "claudeDesktop" : selected.id] ?? nil
                ForEach(response.profiles) { profile in
                    if active == profile.id {
                        Label(profile.name, systemImage: "checkmark.circle.fill")
                    } else {
                        Button(profile.name) { pending = profile }.disabled(updating)
                    }
                }
            } else if error == nil {
                ProgressView("正在加载项目配置")
            }
        }
        .navigationTitle("项目配置")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("保存快照", systemImage: "plus") {
                    title = ""
                    showingAdd = true
                }
                .disabled(updating)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .alert("保存当前主机配置", isPresented: $showingAdd) {
            TextField("项目名称", text: $title)
            Button("保存") { Task { await create() } }
            Button("取消", role: .cancel) {}
        }
        .alert("应用项目配置？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { profile in
            Button("应用") { Task { await apply(profile) } }
            Button("取消", role: .cancel) {}
        } message: { profile in
            Text(profile.name)
        }
    }

    private func load() async {
        do {
            response = try await api.invoke("list_profiles")
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func create() async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updating, !name.isEmpty else { return }
        updating = true
        defer { updating = false }
        do {
            let _: Profile = try await api.invoke("create_profile", args: ["name": name, "scope": selected.id])
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func apply(_ profile: Profile) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            warnings = try await api.invoke("apply_profile", args: ["id": profile.id, "scope": selected.id])
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct WorkspaceAccounts: View {
    private enum Provider: String, CaseIterable, Identifiable {
        case codex = "codex_oauth", claude = "claude_official", copilot = "github_copilot", grok = "xai_oauth"
        case agy = "agy_oauth", workbuddy = "workbuddy_account", codebuddy = "codebuddy_oauth"

        var id: String { rawValue }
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
    }

    private struct Account: Decodable, Identifiable {
        let id: String
        let login: String
        let is_default: Bool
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
    @State private var addingCodex = false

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
                    if account.is_default {
                        Label(account.login, systemImage: "checkmark.circle.fill")
                    } else {
                        Button(account.login) { Task { await setDefault(account) } }.disabled(updating)
                    }
                }
            }
        }
        .navigationTitle("授权账号")
        .toolbar {
            if provider == .codex {
                ToolbarItem(placement: .topBarLeading) {
                    Button("添加 Codex 账号", systemImage: "person.badge.plus") { addingCodex = true }
                        .disabled(updating)
                }
            }
        }
        .sheet(isPresented: $addingCodex, onDismiss: {
            Task { await load() }
        }) {
            WorkspaceCodexLogin(api: api)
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
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let _: HostEmptyResult = try await api.invoke("auth_set_default_account", args: [
                "authProvider": provider.id, "accountId": account.id,
            ])
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct WorkspaceCodexLogin: View {
    private struct DeviceCode: Decodable {
        let device_code: String
        let user_code: String
        let verification_uri: String
        let expires_in: Int
        let interval: Int

        var loginURL: URL? {
            guard let parts = URLComponents(string: verification_uri), parts.scheme == "https",
                  parts.host == "auth.openai.com", parts.user == nil, parts.password == nil,
                  parts.port == nil, parts.path == "/codex/device" else { return nil }
            return parts.url
        }
    }

    private struct SignedIn: Decodable { let id: String }
    let api: NativeWorkspaceAPI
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
                } else if let device, let url = device.loginURL {
                    Section("在 OpenAI 授权页输入设备代码") {
                        Text(device.user_code).font(.title2.monospaced().bold()).textSelection(.enabled)
                        Link("打开授权页", destination: url)
                    }
                    ProgressView("正在等待授权")
                } else {
                    ProgressView("正在获取设备代码")
                }
            }
            .navigationTitle("登录 Codex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task(id: retry) { await authorize() }
        }
    }

    private func authorize() async {
        do {
            let flow: DeviceCode = try await api.invoke("auth_start_login", args: [
                "authProvider": "codex_oauth", "loginMethod": "device_code",
            ])
            do {
                try Task.checkCancellation()
                guard flow.loginURL != nil, !flow.user_code.isEmpty else { throw NativeWorkspaceError.invalidResponse }
                device = flow
                try await poll(flow)
                dismiss()
            } catch {
                Task {
                    let _: Bool? = try? await api.invoke("auth_cancel_login", args: [
                        "authProvider": "codex_oauth", "deviceCode": flow.device_code,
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
                "authProvider": "codex_oauth", "deviceCode": flow.device_code,
            ])
            if account != nil { return }
        }
        throw NativeWorkspaceError.authorizationExpired
    }
}

private struct WorkspaceBackups: View {
    private struct Snapshot: FileDocument {
        static let readableContentTypes = [UTType(filenameExtension: "sql") ?? .plainText]
        let data: Data

        init(data: Data) { self.data = data }
        init(configuration: ReadConfiguration) throws {
            guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            data = contents
        }

        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: data)
        }
    }

    let api: NativeWorkspaceAPI
    @State private var working = false
    @State private var message: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var snapshot: Snapshot?
    @State private var importData: Data?
    @State private var confirmation = false

    var body: some View {
        List {
            Section("数据库备份") {
                Button("导出主机备份", systemImage: "square.and.arrow.up") { Task { await exportBackup() } }
                Button("从文件导入", systemImage: "square.and.arrow.down") { importing = true }
            }
            .disabled(working)

            if working { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle("备份与导入")
        .fileImporter(isPresented: $importing, allowedContentTypes: Snapshot.readableContentTypes) { result in
            readImport(result)
        }
        .fileExporter(isPresented: $exporting, document: snapshot,
                      contentType: Snapshot.readableContentTypes[0], defaultFilename: "cc-switch.sql") { result in
            if case let .failure(error) = result { message = error.localizedDescription }
            snapshot = nil
        }
        .alert("从备份恢复主机配置？", isPresented: $confirmation) {
            Button("导入", role: .destructive) { Task { await importBackup() } }
            Button("取消", role: .cancel) { importData = nil }
        } message: {
            Text("文件内容会写入服务器当前的 CC Switch 数据库。")
        }
    }

    private func readImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 8 * 1024 * 1024 else {
                message = "请选择不超过 8 MB 的 SQL 备份。"
                return
            }
            importData = try Data(contentsOf: url)
            confirmation = true
        } catch {
            message = error.localizedDescription
        }
    }

    private func exportBackup() async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            snapshot = Snapshot(data: try await api.exportBackup())
            exporting = true
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private func importBackup() async {
        guard !working, let data = importData else { return }
        working = true
        message = nil
        importData = nil
        defer { working = false }
        do {
            try await api.importBackup(data)
            message = "导入完成。"
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}
