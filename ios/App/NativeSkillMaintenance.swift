import SwiftUI

struct WorkspaceSkillBackups: View {
    private struct Backup: Decodable, Identifiable {
        let backupId: String
        let createdAt: Int64
        let skill: WorkspaceSkillSummary
        var id: String { backupId }
        var date: Date {
            let seconds = createdAt > 10_000_000_000 ? TimeInterval(createdAt) / 1000 : TimeInterval(createdAt)
            return Date(timeIntervalSince1970: seconds)
        }
    }

    private enum Action {
        case restore(Backup), delete(Backup)

        var backup: Backup {
            switch self {
            case let .restore(item), let .delete(item): item
            }
        }

        var deleting: Bool { if case .delete = self { true } else { false } }
    }

    let api: NativeWorkspaceAPI
    let onChanged: () async -> Void
    @State private var backups: [Backup]?
    @State private var tool = WorkspaceTool.codex
    @State private var pending: Action?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        List {
            Picker("恢复到", selection: $tool) {
                ForEach(WorkspaceTool.integrationApps) { Text($0.title).tag($0) }
            }
            .disabled(working)
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working || (backups == nil && error == nil) { ProgressView() }
            if let backups {
                if backups.isEmpty {
                    ContentUnavailableView("暂无 Skill 备份", systemImage: "archivebox")
                }
                ForEach(backups) { backup in
                    Button { pending = .restore(backup) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(backup.skill.name).foregroundStyle(.primary)
                            Text(backup.date, format: .dateTime.year().month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(working)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("删除备份", role: .destructive) { pending = .delete(backup) }.disabled(working)
                    }
                }
            }
        }
        .navigationTitle("Skill 备份")
        .task { await load() }
        .refreshable { await load() }
        .alert(pending?.deleting == true ? "删除 Skill 备份？" : "恢复 Skill 备份？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button(action.deleting ? "删除" : "恢复", role: action.deleting ? .destructive : nil) {
                Task { await change(action) }
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            if action.deleting {
                Text("删除主机上「\(action.backup.skill.name)」的这份备份。")
            } else {
                Text("将「\(action.backup.skill.name)」恢复到 \(tool.title)。")
            }
        }
    }

    private func load() async {
        do {
            let entries: [Backup] = try await api.invoke("get_skill_backups")
            if !Task.isCancelled {
                backups = entries.sorted { $0.createdAt > $1.createdAt }
                error = nil
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func change(_ action: Action) async {
        guard !working else { return }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            let id = action.backup.id
            if action.deleting {
                let deleted: Bool = try await api.invoke("delete_skill_backup", args: ["backupId": id])
                guard deleted else { throw NativeWorkspaceError.commandFailed }
                message = "备份已删除。"
            } else {
                let restored: WorkspaceSkillSummary = try await api.invoke("restore_skill_backup", args: [
                    "backupId": id, "currentApp": tool.id,
                ])
                message = "已恢复「\(restored.name)」。"
                await onChanged()
            }
            await load()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct WorkspaceSkillLocalImport: View {
    private struct Candidate: Decodable, Identifiable {
        let directory: String
        let name: String
        let description: String?
        let foundIn: [String]

        var id: String { directory }
        var apps: [WorkspaceTool] { WorkspaceTool.integrationApps.filter { foundIn.contains($0.id) } }
    }

    let api: NativeWorkspaceAPI
    let onChanged: () async -> Void
    @State private var candidates: [Candidate]?
    @State private var selection: [String: Set<WorkspaceTool>] = [:]
    @State private var working = false
    @State private var confirming = false
    @State private var error: String?
    @State private var message: String?

    private var selectedRows: [Candidate] {
        (candidates ?? []).filter { selection[$0.id]?.isEmpty == false }
    }

    var body: some View {
        List {
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working || (candidates == nil && error == nil) { ProgressView("正在处理") }
            if let candidates {
                if candidates.isEmpty {
                    ContentUnavailableView("暂无可导入的 Skills", systemImage: "tray")
                }
                ForEach(candidates) { candidate in
                    candidateRow(candidate)
                }
            }
        }
        .navigationTitle("从主机应用导入")
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button("导入（\(selectedRows.count)）", systemImage: "arrow.down.doc") { confirming = true }
                    .disabled(working || selectedRows.isEmpty)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .alert("导入所选 Skills？", isPresented: $confirming) {
            Button("导入") { Task { await importSelection() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将 \(selectedRows.count) 个 Skill 加入主机的 CC Switch 管理列表。")
        }
    }

    private func candidateRow(_ candidate: Candidate) -> some View {
        DisclosureGroup {
            if let description = candidate.description {
                Text(description).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(candidate.apps) { tool in
                Toggle(tool.title, isOn: Binding(
                    get: { selection[candidate.id]?.contains(tool) == true },
                    set: { enabled in
                        if enabled { selection[candidate.id, default: []].insert(tool) }
                        else { selection[candidate.id]?.remove(tool) }
                    }
                ))
                .disabled(working)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.name).font(.body.weight(.medium))
                Text(candidate.directory).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        do {
            let result: [Candidate] = try await api.invoke("scan_unmanaged_skills")
            guard !Task.isCancelled else { return }
            candidates = result
            var updated: [String: Set<WorkspaceTool>] = [:]
            for item in result {
                let saved = (selection[item.id] ?? []).intersection(item.apps)
                if !saved.isEmpty { updated[item.id] = saved }
            }
            selection = updated
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func importSelection() async {
        guard !working, !selectedRows.isEmpty else { return }
        let imports: [[String: Any]] = selectedRows.map { candidate in
            let apps = Dictionary(uniqueKeysWithValues: (selection[candidate.id] ?? []).map { ($0.id, true) })
            return ["directory": candidate.directory, "apps": apps]
        }
        working = true
        error = nil
        message = nil
        defer { working = false }
        do {
            let results: [WorkspaceSkillSummary] = try await api.invoke("import_skills_from_apps", args: ["imports": imports])
            message = "已导入 \(results.count) 个 Skill。"
            await onChanged()
            await load()
        } catch {
            if !Task.isCancelled {
                await onChanged()
                await load()
                self.error = error.localizedDescription
            }
        }
    }
}
