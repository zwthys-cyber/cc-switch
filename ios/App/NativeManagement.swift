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

    var additive: Bool {
        switch self {
        case .claude, .claudeDesktop, .codex, .gemini, .grokbuild, .agy: false
        default: true
        }
    }
}

struct NativeManagementLinks: View {
    let api: NativeWorkspaceAPI

    var body: some View {
        Section("主机管理") {
            NavigationLink {
                WorkspaceUniversalProviders(api: api)
            } label: { Label("统一供应商", systemImage: "square.stack.3d.up") }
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
            NavigationLink {
                WorkspaceHostSettings(api: api)
            } label: { Label("主机设置", systemImage: "gearshape") }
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
    @State private var editingMCP: WorkspaceMCPDraft?
    @State private var removingMCP: Entry?
    @State private var removingSkill: Entry?
    @State private var importingSkills = false
    @State private var skillMessage: String?
    @State private var confirmingSkillSync = false
    @State private var mcpCheck: Task<Void, Never>?
    @State private var checkingMCPID: String?
    @State private var mcpStatus: [String: WorkspaceMCPStatus] = [:]
    @State private var confirmingMCPSync = false
    @State private var mcpMessage: String?

    var body: some View {
        List {
            if kind == .mcp {
                Section {
                    Button("添加 MCP 服务器", systemImage: "plus") { editingMCP = .new }
                    Button("从主机应用导入", systemImage: "arrow.down.doc") { Task { await importMCP() } }
                    Button("重新同步到应用", systemImage: "arrow.triangle.2.circlepath") { confirmingMCPSync = true }
                }
                .disabled(updating)
            } else {
                skillManagement
            }
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let skillMessage { Text(skillMessage).font(.footnote).foregroundStyle(.secondary) }
            if let mcpMessage { Text(mcpMessage).font(.footnote).foregroundStyle(.secondary) }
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
                        if kind == .mcp {
                            mcpCheckControl(item)
                            Button("编辑服务器", systemImage: "pencil") { Task { await editMCP(item) } }
                                .disabled(updating)
                            Button("删除服务器", role: .destructive) { removingMCP = item }
                                .disabled(updating)
                        } else {
                            Button("卸载 Skill", role: .destructive) { removingSkill = item }.disabled(updating)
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
        .onDisappear { mcpCheck?.cancel() }
        .refreshable { await load() }
        .sheet(item: $editingMCP) { draft in
            WorkspaceMCPEditor(api: api, draft: draft, onSaved: load)
        }
        .sheet(isPresented: $importingSkills, onDismiss: { Task { await load() } }) {
            WorkspaceSkillImport(api: api)
        }
        .alert("删除 MCP 服务器？", isPresented: Binding(
            get: { removingMCP != nil }, set: { if !$0 { removingMCP = nil } }
        ), presenting: removingMCP) { item in
            Button("删除", role: .destructive) { Task { await deleteMCP(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("主机将移除「\(item.name)」及其应用配置。")
        }
        .alert("卸载 Skill？", isPresented: Binding(
            get: { removingSkill != nil }, set: { if !$0 { removingSkill = nil } }
        ), presenting: removingSkill) { item in
            Button("卸载", role: .destructive) { Task { await uninstall(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("从主机及其受管应用卸载「\(item.name)」。")
        }
        .alert("重新同步 Skills？", isPresented: $confirmingSkillSync) {
            Button("同步") { Task { await resyncSkills() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("按当前 Skills 启用状态更新主机上各应用的配置。")
        }
        .alert("重新同步 MCP？", isPresented: $confirmingMCPSync) {
            Button("同步") { Task { await resyncMCP() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("按当前 MCP 启用状态更新主机上各应用的配置。")
        }
    }

    @ViewBuilder
    private func mcpCheckControl(_ entry: Entry) -> some View {
        if checkingMCPID == entry.id {
            ProgressView("正在检查连接")
            Button("停止检测") { mcpCheck?.cancel() }
        } else {
            if let status = mcpStatus[entry.id] {
                switch status {
                case .connected: Label("连接成功", systemImage: "checkmark.circle").foregroundStyle(.green)
                case .authRequired: Label("服务可达，需要授权", systemImage: "key").foregroundStyle(.secondary)
                case .failed: Label("未能连接", systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
            }
            Button("测试连接", systemImage: "bolt.horizontal.circle") { startMCPCheck(entry) }
                .disabled(updating || mcpCheck != nil)
        }
    }

    private func startMCPCheck(_ entry: Entry) {
        guard mcpCheck == nil else { return }
        checkingMCPID = entry.id
        mcpStatus.removeValue(forKey: entry.id)
        mcpCheck = Task {
            defer { checkingMCPID = nil; mcpCheck = nil }
            do {
                let result = try await api.checkMCPServer(entry.id)
                if !Task.isCancelled { mcpStatus[entry.id] = result }
            } catch {
                if !Task.isCancelled { mcpStatus[entry.id] = .failed }
            }
        }
    }

    private func resyncMCP() async {
        struct Outcome: Decodable {
            let app: String
            let ok: Bool
        }
        guard !updating else { return }
        updating = true
        mcpMessage = nil
        defer { updating = false }
        do {
            let results: [Outcome] = try await api.invoke("resync_mcp_to_apps")
            let names = results.filter { !$0.ok }.map { WorkspaceTool(rawValue: $0.app)?.title ?? $0.app }
            mcpMessage = names.isEmpty ? "MCP 已同步到主机应用。" : "未能同步到 \(names.joined(separator: "、"))。"
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private var skillManagement: some View {
        Section("安装与维护") {
            NavigationLink {
                WorkspaceSkillDiscovery(api: api, repository: nil, onInstalled: load)
            } label: { Label("发现 Skills", systemImage: "magnifyingglass") }
            NavigationLink {
                WorkspaceSkillDiscovery(api: api, repository: nil, publicDirectory: true, onInstalled: load)
            } label: { Label("搜索 skills.sh", systemImage: "text.magnifyingglass") }
            NavigationLink {
                WorkspaceSkillRepositories(api: api, onInstalled: load)
            } label: { Label("管理仓库", systemImage: "shippingbox") }
            NavigationLink {
                WorkspaceSkillLocalImport(api: api, onChanged: load)
            } label: { Label("从主机应用导入", systemImage: "arrow.down.doc") }
            Button("从 ZIP 安装", systemImage: "doc.zipper") { importingSkills = true }
            NavigationLink {
                WorkspaceSkillUpdates(api: api, onChanged: load)
            } label: { Label("检查更新", systemImage: "arrow.clockwise") }
            NavigationLink {
                WorkspaceSkillBackups(api: api, onChanged: load)
            } label: { Label("备份与恢复", systemImage: "archivebox") }
            Button("重新同步到应用", systemImage: "arrow.triangle.2.circlepath") { confirmingSkillSync = true }
        }
        .disabled(updating)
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

    private func uninstall(_ entry: Entry) async {
        struct Receipt: Decodable {
            let backupPath: String?
            let piCleanupIncomplete: Bool?
        }
        guard !updating else { return }
        updating = true
        skillMessage = nil
        defer { updating = false }
        do {
            let receipt: Receipt = try await api.invoke("uninstall_skill_unified", args: ["id": entry.id])
            await load()
            if receipt.piCleanupIncomplete == true {
                skillMessage = "已卸载「\(entry.name)」，Pi 的部分文件仍需在主机清理。"
            } else {
                skillMessage = receipt.backupPath == nil ? "已卸载「\(entry.name)」。" : "已卸载「\(entry.name)」并生成备份。"
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func resyncSkills() async {
        struct Outcome: Decodable {
            struct Failure: Decodable { let directory: String }
            let app: String
            let ok: Bool
            let failedSkills: [Failure]
        }
        guard !updating else { return }
        updating = true
        skillMessage = nil
        defer { updating = false }
        do {
            let results: [Outcome] = try await api.invoke("resync_skills_to_apps")
            let failed = results.filter { !$0.ok || !$0.failedSkills.isEmpty }
            let names = failed.map { WorkspaceTool(rawValue: $0.app)?.title ?? $0.app }
            skillMessage = names.isEmpty ? "Skills 已同步到主机应用。" : "以下应用有同步失败项：\(names.joined(separator: "、"))。"
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func editMCP(_ entry: Entry) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let record = try await api.record(entry.id, in: "get_mcp_servers")
            editingMCP = try WorkspaceMCPDraft(record: record)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func deleteMCP(_ entry: Entry) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let removed: Bool = try await api.invoke("delete_mcp_server", args: ["id": entry.id])
            if !removed { throw NativeWorkspaceError.commandFailed }
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func importMCP() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let _: Int = try await api.invoke("import_mcp_from_apps")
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

private struct WorkspaceProfiles: View {
    private struct Profile: Decodable, Identifiable {
        let id: String
        let name: String
    }

    private struct Response: Decodable {
        let profiles: [Profile]
        let currentIds: [String: String?]
    }

    private enum Edit {
        case rename(Profile), resnapshot(Profile), delete(Profile), clear

        var title: String {
            switch self {
            case .rename: "重命名项目"
            case .resnapshot: "用主机当前配置更新快照？"
            case .delete: "删除项目配置？"
            case .clear: "取消当前项目标记？"
            }
        }

        var destructive: Bool { if case .delete = self { true } else { false } }
    }

    let api: NativeWorkspaceAPI
    @State private var selected = WorkspaceTool.codex
    @State private var response: Response?
    @State private var pending: Profile?
    @State private var title = ""
    @State private var showingAdd = false
    @State private var edit: Edit?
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
                    Group {
                        if active == profile.id {
                            Label(profile.name, systemImage: "checkmark.circle.fill")
                        } else {
                            Button(profile.name) { pending = profile }.disabled(updating)
                        }
                    }
                    .contextMenu {
                        Button("重命名", systemImage: "pencil") {
                            title = profile.name
                            edit = .rename(profile)
                        }
                        Button("更新当前应用快照", systemImage: "arrow.clockwise") { edit = .resnapshot(profile) }
                        Button(role: .destructive) { edit = .delete(profile) } label: {
                            Label("删除项目配置", systemImage: "trash")
                        }
                    }
                }
                if active != nil {
                    Button("取消当前项目标记", systemImage: "xmark.circle") { edit = .clear }
                        .disabled(updating)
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
        .alert(edit?.title ?? "", isPresented: Binding(
            get: { edit != nil }, set: { if !$0 { edit = nil } }
        ), presenting: edit) { action in
            if case .rename = action { TextField("项目名称", text: $title) }
            Button("确认", role: action.destructive ? .destructive : nil) { Task { await revise(action) } }
            Button("取消", role: .cancel) {}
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

    private func revise(_ action: Edit) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            switch action {
            case let .rename(profile):
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                let _: Profile = try await api.invoke("update_profile", args: ["id": profile.id, "name": name])
            case let .resnapshot(profile):
                let _: Profile = try await api.invoke("update_profile", args: [
                    "id": profile.id, "scope": selected.id, "resnapshot": true,
                ])
            case let .delete(profile):
                let _: HostEmptyResult = try await api.invoke("delete_profile", args: ["id": profile.id])
            case .clear:
                let _: HostEmptyResult = try await api.invoke("clear_current_profile", args: ["scope": selected.id])
            }
            warnings = []
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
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
            guard let data = try readWorkspaceImport(result.get()) else {
                message = "请选择不超过 8 MB 的 SQL 备份。"
                return
            }
            importData = data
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
