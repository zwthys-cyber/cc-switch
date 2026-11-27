import SwiftUI

struct WorkspaceSkillSummary: Decodable, Identifiable {
    let id: String
    let name: String
}

private struct SkillCatalogFailure: Decodable, Identifiable {
    let owner: String
    let name: String
    let branch: String
    var id: String { owner + "/" + name + "@" + branch }
}

private struct SkillCatalogErrors: View {
    let failures: [SkillCatalogFailure]

    var body: some View {
        if !failures.isEmpty {
            Section("未读到的仓库") {
                ForEach(failures) { failure in
                    Label(failure.id, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct WorkspaceSkillDiscovery: View {
    private struct Skill: Codable, Identifiable {
        let key: String
        let name: String
        let description: String?
        let directory: String
        let readmeUrl: String?
        let repoHost: String?
        let repoOwner: String
        let repoName: String
        let repoBranch: String
        let installs: Int?

        var id: String { key }
        var source: String { repoOwner + "/" + repoName }
        var readme: URL? {
            guard let value = readmeUrl, let parts = URLComponents(string: value),
                  ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.host?.isEmpty == false, parts.user == nil, parts.password == nil else { return nil }
            return parts.url
        }
    }

    private struct Catalog: Decodable {
        let skills: [Skill]
        let failures: [SkillCatalogFailure]
    }

    private struct PublicCatalog: Decodable {
        let skills: [Skill]
        let totalCount: Int
    }

    let api: NativeWorkspaceAPI
    let repository: WorkspaceSkillRepository?
    var publicDirectory = false
    var onInstalled: () async -> Void = {}
    @State private var catalog: Catalog?
    @State private var installed = Set<String>()
    @State private var search = ""
    @State private var tool = WorkspaceTool.codex
    @State private var pending: Skill?
    @State private var loading = false
    @State private var installing = false
    @State private var error: String?
    @State private var message: String?
    @State private var catalogQuery = ""
    @State private var nextOffset = 0
    @State private var publicTotal = 0
    @State private var generation = UUID()

    private let pageSize = 25
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                Picker("安装到", selection: $tool) {
                    ForEach(WorkspaceTool.integrationApps) { Text($0.title).tag($0) }
                }
                .disabled(installing)
                if !publicDirectory {
                    Button("刷新仓库", systemImage: "arrow.clockwise") { Task { await load(refresh: true) } }
                        .disabled(loading || installing)
                }
            }
            if publicDirectory && query.count < 2 {
                ContentUnavailableView("搜索 skills.sh", systemImage: "magnifyingglass",
                                       description: Text("输入至少两个字符。"))
            }
            if loading { ProgressView(publicDirectory ? "正在搜索" : "主机正在读取仓库") }
            if installing { ProgressView("正在主机上安装") }
            if let error { WorkspaceLoadError(message: error, retry: retry) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if let catalog, !publicDirectory || catalogQuery == query {
                SkillCatalogErrors(failures: catalog.failures)
                let matches = catalog.skills.filter {
                    publicDirectory || search.isEmpty || $0.name.localizedStandardContains(search)
                        || $0.source.localizedStandardContains(search)
                        || ($0.description?.localizedStandardContains(search) == true)
                }
                if matches.isEmpty && !loading && error == nil {
                    ContentUnavailableView(search.isEmpty ? "暂无可安装 Skills" : "找不到 Skills", systemImage: "sparkles")
                }
                ForEach(matches) { skill in
                    skillRow(skill)
                }
                if publicDirectory && nextOffset < publicTotal {
                    Button("加载更多") { Task { await searchPublic(offset: nextOffset) } }
                        .disabled(loading || installing)
                }
            }
        }
        .navigationTitle(publicDirectory ? "skills.sh" : (repository?.id ?? "发现 Skills"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索名称、说明或仓库")
        .refreshable { await retry() }
        .task(id: publicDirectory ? query : "") {
            if publicDirectory { await searchPublic() }
            else { await load() }
        }
        .onChange(of: installing) {
            if !installing, publicDirectory, query != catalogQuery {
                Task { await searchPublic() }
            }
        }
        .alert("在主机安装 Skill？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { skill in
            Button("安装") { Task { await install(skill, tool: tool) } }
            Button("取消", role: .cancel) {}
        } message: { skill in
            Text("将从「\(skill.source)」安装「\(skill.name)」到 \(tool.title)。")
        }
    }

    private func skillRow(_ skill: Skill) -> some View {
        DisclosureGroup {
            if let description = skill.description, !description.isEmpty {
                Text(description).font(.footnote).foregroundStyle(.secondary)
            }
            if let url = skill.readme { Link("查看说明", destination: url) }
            if installed.contains(skill.key) {
                Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else {
                Button("安装", systemImage: "arrow.down.circle") { pending = skill }
                    .disabled(installing || loading)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(skill.name).font(.body.weight(.semibold))
                let subtitle = skill.installs.map { "\(skill.source) · \($0.formatted()) 次安装" } ?? skill.source
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.borderless)
    }

    private func retry() async {
        if publicDirectory { await searchPublic() }
        else { await load(refresh: true) }
    }

    private func searchPublic(offset: Int = 0) async {
        guard !installing, offset == 0 || !loading else { return }
        let currentQuery = query
        let attempt = UUID()
        generation = attempt
        if offset == 0 {
            catalog = nil
            publicTotal = 0
            nextOffset = 0
        }
        error = nil
        loading = currentQuery.count >= 2
        guard loading else { return }
        defer { if generation == attempt { loading = false } }
        do {
            if offset == 0 { try await Task.sleep(for: .milliseconds(300)) }
            async let local: [WorkspaceSkillSummary] = api.invoke("get_installed_skills")
            let page: PublicCatalog = try await api.invoke("search_skills_sh", args: [
                "query": currentQuery, "limit": pageSize, "offset": offset,
            ])
            let current = try await local
            guard !Task.isCancelled, currentQuery == query, generation == attempt else { return }
            var rows = offset == 0 ? [] : (catalog?.skills ?? [])
            var existing = Set(rows.map(\.id))
            rows.append(contentsOf: page.skills.filter { existing.insert($0.id).inserted })
            catalog = Catalog(skills: rows, failures: [])
            catalogQuery = currentQuery
            installed = Set(current.map(\.id))
            nextOffset = offset + page.skills.count
            publicTotal = page.skills.count < pageSize ? nextOffset : page.totalCount
        } catch {
            if !Task.isCancelled, currentQuery == query, generation == attempt {
                self.error = error.localizedDescription
            }
        }
    }

    private func load(refresh: Bool = false) async {
        guard !loading, !installing else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            async let local: [WorkspaceSkillSummary] = api.invoke("get_installed_skills")
            let result: Catalog
            if let repository {
                result = try await api.invoke("discover_repo_skills", args: [
                    "owner": repository.owner, "name": repository.name,
                ])
            } else {
                result = try await api.invoke("discover_available_skills", args: ["forceRefresh": refresh])
            }
            let current = try await local
            guard !Task.isCancelled else { return }
            catalog = result
            installed = Set(current.map(\.id))
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func install(_ skill: Skill, tool: WorkspaceTool) async {
        guard !installing, !installed.contains(skill.key) else { return }
        installing = true
        error = nil
        message = nil
        defer { installing = false }
        do {
            let data = try JSONEncoder().encode(skill)
            guard var record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NativeWorkspaceError.invalidResponse
            }
            record["description"] = skill.description ?? ""
            let result: WorkspaceSkillSummary = try await api.invoke("install_skill_unified", args: [
                "skill": record, "currentApp": tool.id,
            ])
            installed.formUnion([skill.key, result.id])
            message = "已安装「\(result.name)」。"
            await onInstalled()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct WorkspaceSkillUpdates: View {
    private struct Update: Decodable, Identifiable {
        let id: String
        let name: String
    }

    private struct Results: Decodable {
        let updates: [Update]
        let failures: [SkillCatalogFailure]
    }

    let api: NativeWorkspaceAPI
    let onChanged: () async -> Void
    @State private var result: Results?
    @State private var applied = Set<String>()
    @State private var pending: Update?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        List {
            Button("检查更新", systemImage: "arrow.clockwise") { Task { await check() } }.disabled(working)
            if working { ProgressView("正在处理") }
            if let error { WorkspaceLoadError(message: error, retry: check) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if let result {
                SkillCatalogErrors(failures: result.failures)
                let updates = result.updates.filter { !applied.contains($0.id) }
                if updates.isEmpty {
                    Text("当前没有可更新的 Skills").foregroundStyle(.secondary)
                }
                ForEach(updates) { update in
                    Button(update.name, systemImage: "arrow.up.circle") { pending = update }.disabled(working)
                }
            }
        }
        .navigationTitle("Skill 更新")
        .alert("更新 Skill？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { item in
            Button("更新") { Task { await apply(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("从仓库更新主机上的「\(item.name)」。")
        }
    }

    private func check() async {
        guard !working else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            let next: Results = try await api.invoke("check_skill_updates")
            guard !Task.isCancelled else { return }
            result = next
            applied.removeAll()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func apply(_ update: Update) async {
        guard !working else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            let updated: WorkspaceSkillSummary = try await api.invoke("update_skill", args: ["id": update.id])
            applied.insert(update.id)
            message = "已更新「\(updated.name)」。"
            await onChanged()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
