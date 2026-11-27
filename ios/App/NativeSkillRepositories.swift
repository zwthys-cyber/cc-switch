import SwiftUI

struct WorkspaceSkillRepository: Codable, Identifiable, Equatable {
    var host: String?
    var owner: String
    var name: String
    var branch: String
    var enabled: Bool

    var id: String { "\(owner)/\(name)" }
    var displayHost: String { host ?? "github.com" }

    static var new: Self { .init(host: "github.com", owner: "", name: "", branch: "main", enabled: true) }

    var arguments: [String: Any] {
        ["host": displayHost, "owner": owner, "name": name, "branch": branch, "enabled": enabled]
    }
}

struct WorkspaceSkillRepositories: View {
    let api: NativeWorkspaceAPI
    let onInstalled: () async -> Void
    @State private var repositories: [WorkspaceSkillRepository]?
    @State private var search = ""
    @State private var draft: RepositoryDraft?
    @State private var removing: WorkspaceSkillRepository?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WorkspaceSkillRepoTokens(api: api)
                } label: { Label("访问令牌", systemImage: "key") }
            }
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if working { ProgressView("正在更新仓库") }
            if let repositories {
                let rows = repositories.filter {
                    search.isEmpty || $0.id.localizedStandardContains(search) || $0.displayHost.localizedStandardContains(search)
                }
                if rows.isEmpty, error == nil {
                    ContentUnavailableView(search.isEmpty ? "暂无仓库" : "找不到仓库", systemImage: "shippingbox")
                }
                ForEach(rows) { repo in
                    repoRow(repo)
                }
            } else if error == nil {
                ProgressView("正在读取仓库")
            }
        }
        .navigationTitle("Skills 仓库")
        .searchable(text: $search, prompt: "搜索仓库")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("添加仓库", systemImage: "plus") {
                    draft = .init(value: .new, existing: false)
                }
                .disabled(working)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $draft) { editor in
            RepositoryEditor(draft: editor) { value in try await save(value, replacing: editor.original) }
        }
        .alert("移除仓库？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { repo in
            Button("移除", role: .destructive) { Task { await remove(repo) } }
            Button("取消", role: .cancel) {}
        } message: { repo in
            Text("从主机的 Skills 仓库列表移除「\(repo.id)」。")
        }
    }

    private func repoRow(_ repo: WorkspaceSkillRepository) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if repo.enabled {
                NavigationLink {
                    WorkspaceSkillDiscovery(api: api, repository: repo, onInstalled: onInstalled)
                } label: {
                    repoTitle(repo)
                }
            } else {
                repoTitle(repo)
            }
            Toggle("用于发现 Skills", isOn: Binding(
                get: { repositories?.first { $0.id == repo.id }?.enabled ?? false },
                set: { enabled in Task { await toggle(repo, enabled: enabled) } }
            ))
            .font(.subheadline)
        }
        .disabled(working)
        .swipeActions(allowsFullSwipe: false) {
            Button("移除", role: .destructive) { removing = repo }.disabled(working)
            Button("编辑", systemImage: "pencil") { draft = .init(value: repo, existing: true) }
                .tint(.indigo)
                .disabled(working)
        }
        .contextMenu {
            Button("编辑仓库", systemImage: "pencil") { draft = .init(value: repo, existing: true) }
                .disabled(working)
        }
    }

    private func repoTitle(_ repo: WorkspaceSkillRepository) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(repo.id).font(.body.weight(.semibold))
            Text("\(repo.displayHost) · \(repo.branch)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        do {
            let items: [WorkspaceSkillRepository] = try await api.invoke("get_skill_repos")
            if !Task.isCancelled {
                repositories = items.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
                error = nil
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func toggle(_ repo: WorkspaceSkillRepository, enabled: Bool) async {
        var updated = repo
        updated.enabled = enabled
        do { try await save(updated, replacing: repo) }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func save(_ repo: WorkspaceSkillRepository, replacing original: WorkspaceSkillRepository?) async throws {
        guard !working else { return }
        working = true
        defer { working = false }
        let current: [WorkspaceSkillRepository] = try await api.invoke("get_skill_repos")
        if current.first(where: { $0.id == repo.id }) != original {
            throw RepoSaveError.stale
        }
        let success: Bool = try await api.invoke("add_skill_repo", args: ["repo": repo.arguments])
        guard success else { throw NativeWorkspaceError.commandFailed }
        await load()
    }

    private func remove(_ repo: WorkspaceSkillRepository) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let success: Bool = try await api.invoke("remove_skill_repo", args: ["owner": repo.owner, "name": repo.name])
            guard success else { throw NativeWorkspaceError.commandFailed }
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private enum RepoSaveError: LocalizedError {
        case stale
        var errorDescription: String? { "主机上的仓库已更新或该名称已存在。请关闭并重新打开仓库编辑页。" }
    }

    private struct RepositoryDraft: Identifiable {
        let id = UUID()
        let original: WorkspaceSkillRepository?
        var value: WorkspaceSkillRepository

        init(value: WorkspaceSkillRepository, existing: Bool) {
            original = existing ? value : nil
            self.value = value
        }
    }

    private struct RepositoryEditor: View {
        @State var draft: RepositoryDraft
        let onSave: (WorkspaceSkillRepository) async throws -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var error: String?
        @State private var working = false

        var body: some View {
            NavigationStack {
                Form {
                    if draft.original != nil {
                        LabeledContent("仓库", value: draft.value.id)
                    } else {
                        TextField("所有者或分组路径", text: $draft.value.owner)
                        TextField("仓库名", text: $draft.value.name)
                    }
                    TextField("仓库主机", text: Binding(
                        get: { draft.value.displayHost }, set: { draft.value.host = $0 }
                    ))
                    .keyboardType(.URL)
                    TextField("分支", text: $draft.value.branch)
                    Toggle("用于发现 Skills", isOn: $draft.value.enabled)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .disabled(working)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .navigationTitle(draft.original == nil ? "添加仓库" : "编辑仓库")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(working) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { Task { await save() } }.disabled(working)
                    }
                }
                .interactiveDismissDisabled(working)
            }
        }

        private func save() async {
            guard !working else { return }
            let spaces = CharacterSet.whitespacesAndNewlines
            var value = draft.value
            value.owner = value.owner.trimmingCharacters(in: spaces)
            value.name = value.name.trimmingCharacters(in: spaces)
            value.branch = value.branch.trimmingCharacters(in: spaces)
            value.host = value.displayHost.trimmingCharacters(in: spaces).lowercased()
            guard !value.owner.isEmpty, !value.name.isEmpty, !value.branch.isEmpty, value.host?.isEmpty == false else {
                error = "请填写主机、所有者、仓库名和分支。"
                return
            }
            working = true
            error = nil
            defer { working = false }
            do {
                try await onSave(value)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct WorkspaceSkillRepoTokens: View {
    private struct TokenList: Decodable { let hosts: [String] }

    let api: NativeWorkspaceAPI
    @State private var hosts: [String]?
    @State private var host = ""
    @State private var token = ""
    @State private var deleting: String?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        List {
            Section("保存到主机") {
                TextField("作用域主机名", text: $host)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("访问令牌", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("保存访问令牌") { Task { await save() } }
                    .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(working)
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working { ProgressView("正在更新") }
            Section("已配置的主机") {
                if let hosts {
                    if hosts.isEmpty { Text("暂无已保存令牌").foregroundStyle(.secondary) }
                    ForEach(hosts, id: \.self) { saved in
                        Button(saved) { host = saved; token = "" }.disabled(working)
                            .swipeActions(allowsFullSwipe: false) {
                                Button("删除", role: .destructive) { deleting = saved }.disabled(working)
                            }
                    }
                } else if error == nil {
                    ProgressView("正在读取")
                }
            }
        }
        .navigationTitle("仓库访问令牌")
        .task { await load() }
        .alert("删除仓库访问令牌？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { target in
            Button("删除", role: .destructive) { Task { await remove(target) } }
            Button("取消", role: .cancel) {}
        } message: { target in
            Text("主机将移除用于访问「\(target)」的令牌。")
        }
    }

    private func load() async {
        do {
            let list: TokenList = try await api.invoke("get_skill_repo_tokens")
            if !Task.isCancelled {
                hosts = list.hosts.sorted()
                error = nil
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        guard !working else { return }
        let scope = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scope.isEmpty, !secret.isEmpty else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let saved: String = try await api.invoke("set_skill_repo_token", args: ["host": scope, "token": secret])
            host = saved
            token = ""
            await load()
            message = "访问令牌已保存。"
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func remove(_ target: String) async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let _: String = try await api.invoke("delete_skill_repo_token", args: ["host": target])
            await load()
            message = "访问令牌已删除。"
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

#if DEBUG
@MainActor
struct NativeSkillsPreview: View {
    private let api = nativeFixtureAPI(host: "skills.example.test")

    var body: some View {
        NavigationStack { WorkspaceSkillRepositories(api: api, onInstalled: {}) }
    }
}
#endif
