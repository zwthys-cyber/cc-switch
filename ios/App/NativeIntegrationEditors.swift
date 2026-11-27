import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceMCPDraft: Identifiable {
    let record: [String: Any]?
    let id: String
    var name: String
    var description: String
    var config: String

    init(record: [String: Any]) throws {
        guard let id = record["id"] as? String, let name = record["name"] as? String,
              let server = record["server"] as? [String: Any] else { throw NativeWorkspaceError.invalidResponse }
        let json = try JSONSerialization.data(withJSONObject: server, options: [.prettyPrinted, .sortedKeys])
        self.init(record: record, id: id, name: name, description: record["description"] as? String ?? "",
                  config: String(decoding: json, as: UTF8.self))
    }

    private init(record: [String: Any]?, id: String, name: String, description: String, config: String) {
        self.record = record
        self.id = id
        self.name = name
        self.description = description
        self.config = config
    }

    static var new: Self {
        Self(record: nil, id: "", name: "", description: "", config: "")
    }
}

struct WorkspaceMCPEditor: View {
    let api: NativeWorkspaceAPI
    @State var draft: WorkspaceMCPDraft
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editorID = ""
    @State private var showConfig = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if draft.record == nil {
                        TextField("服务器 ID", text: $editorID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else {
                        LabeledContent("服务器 ID", value: draft.id)
                    }
                    TextField("名称", text: $draft.name)
                    TextField("备注", text: $draft.description, axis: .vertical)
                }
                Section("服务器配置") {
                    if draft.record == nil && draft.config.isEmpty {
                        Button("使用 HTTP 模板") { draft.config = "{\n  \"type\": \"http\",\n  \"url\": \"\"\n}" }
                        Button("使用 stdio 模板") { draft.config = "{\n  \"command\": \"\",\n  \"args\": []\n}" }
                    }
                    if showConfig || draft.record == nil {
                        TextEditor(text: $draft.config)
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .frame(minHeight: 200)
                            .accessibilityLabel("服务器配置 JSON")
                    } else {
                        Button("显示并编辑 JSON") { showConfig = true }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(draft.record == nil ? "添加 MCP 服务器" : "编辑 MCP 服务器")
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
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = draft.record == nil ? editorID.trimmingCharacters(in: .whitespacesAndNewlines) : draft.id
        guard !id.isEmpty, !name.isEmpty,
              let config = (try? JSONSerialization.jsonObject(with: Data(draft.config.utf8))) as? [String: Any],
              !config.isEmpty else {
            error = "请填写服务器 ID、名称和 JSON 配置。"
            return
        }
        working = true
        error = nil
        defer { working = false }
        do {
            var record: [String: Any] = ["id": id, "apps": [:] as [String: Bool]]
            if let snapshot = draft.record {
                record = try await api.record(id, in: "get_mcp_servers")
                let before = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                let now = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
                guard before == now else {
                    error = "主机上的配置已更新。请关闭并重新打开编辑页。"
                    return
                }
            } else {
                let current: [String: ExistingServer] = try await api.invoke("get_mcp_servers")
                guard current[id] == nil else {
                    error = "这个服务器 ID 已存在。"
                    return
                }
            }
            record["name"] = name
            record["description"] = draft.description
            record["server"] = config
            let _: HostEmptyResult = try await api.invoke("upsert_mcp_server", args: ["server": record])
            await onSaved()
            dismiss()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private struct ExistingServer: Decodable {}
}

struct WorkspaceSkillImport: View {
    let api: NativeWorkspaceAPI
    @Environment(\.dismiss) private var dismiss
    @State private var tool = WorkspaceTool.codex
    @State private var importing = false
    @State private var confirming = false
    @State private var data: Data?
    @State private var name = ""
    @State private var working = false
    @State private var error: String?
    @State private var receipt: SkillImportResult?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("安装到", selection: $tool) {
                        ForEach(WorkspaceTool.integrationApps) { Text($0.title).tag($0) }
                    }
                    Button("选择 ZIP", systemImage: "doc.zipper") { importing = true }
                }
                .disabled(working)
                if working { ProgressView("正在主机上安装") }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if let receipt {
                    Section("已安装（\(receipt.installed.count)）") {
                        ForEach(receipt.installed.indices, id: \.self) { Text(receipt.installed[$0].name) }
                    }
                    if !receipt.skipped.isEmpty {
                        Section("已跳过（\(receipt.skipped.count)）") {
                            ForEach(receipt.skipped.indices, id: \.self) { Text(receipt.skipped[$0].directory) }
                        }
                    }
                }
            }
            .navigationTitle("安装 Skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(working) }
            }
            .interactiveDismissDisabled(working)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.zip], onCompletion: read)
            .alert("安装 Skills？", isPresented: $confirming) {
                Button("安装") { Task { await install() } }
                Button("取消", role: .cancel) { data = nil }
            } message: {
                Text("将「\(name)」上传到主机并安装到 \(tool.title)。")
            }
        }
    }

    private func read(_ result: Result<URL, Error>) {
        error = nil
        do {
            let url = try result.get()
            guard let contents = try readWorkspaceImport(url) else {
                error = "请选择不超过 8 MB 的 ZIP 压缩包。"
                return
            }
            name = url.lastPathComponent
            data = contents
            confirming = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func install() async {
        guard !working, let data else { return }
        working = true
        error = nil
        receipt = nil
        self.data = nil
        defer { working = false }
        do {
            receipt = try await api.importSkills(data, app: tool.id)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
