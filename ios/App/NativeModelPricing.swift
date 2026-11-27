import SwiftUI

private struct WorkspaceModelPrice: Decodable, Equatable, Identifiable {
    var modelId = ""
    var displayName = ""
    var inputCostPerMillion = "0"
    var outputCostPerMillion = "0"
    var cacheReadCostPerMillion = "0"
    var cacheCreationCostPerMillion = "0"

    var id: String { modelId }

    func validate() throws -> [String: String] {
        let id = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !name.isEmpty else { throw Validation.missingName }
        return try [
            "modelId": id, "displayName": name,
            "inputCost": Self.price(inputCostPerMillion),
            "outputCost": Self.price(outputCostPerMillion),
            "cacheReadCost": Self.price(cacheReadCostPerMillion),
            "cacheCreationCost": Self.price(cacheCreationCostPerMillion),
        ]
    }

    private static func price(_ amount: String) throws -> String {
        let spaces = CharacterSet.whitespacesAndNewlines
        let separator = Locale.current.decimalSeparator ?? "."
        let value = amount.trimmingCharacters(in: spaces).replacingOccurrences(of: separator, with: ".")
        guard value.range(of: "^\\+?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)$", options: .regularExpression) != nil else {
            throw Validation.invalidCost
        }
        return value.first == "+" ? String(value.dropFirst()) : value
    }

    private enum Validation: LocalizedError {
        case missingName, invalidCost

        var errorDescription: String? {
            switch self {
            case .missingName: "请输入模型 ID 和显示名称。"
            case .invalidCost: "每项价格都必须是大于或等于零的数字。"
            }
        }
    }
}

struct WorkspaceModelPricing: View {
    private struct Draft: Identifiable {
        let id = UUID()
        let original: WorkspaceModelPrice?
        var price: WorkspaceModelPrice

        init(_ existing: WorkspaceModelPrice? = nil) {
            original = existing
            price = existing ?? WorkspaceModelPrice()
        }
    }

    let api: NativeWorkspaceAPI
    @State private var rows: [WorkspaceModelPrice]?
    @State private var search = ""
    @State private var editing: Draft?
    @State private var deleting: WorkspaceModelPrice?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WorkspacePricingSource(api: api)
                } label: { Label("计价模型来源", systemImage: "point.3.connected.trianglepath.dotted") }
                NavigationLink {
                    WorkspaceModelsDevPricing(api: api, onSync: load)
                } label: { Label("models.dev 定价同步", systemImage: "arrow.triangle.2.circlepath") }
            }
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if working { ProgressView("正在更新") }
            if let rows {
                let matches = rows.filter {
                    search.isEmpty || $0.modelId.localizedStandardContains(search) || $0.displayName.localizedStandardContains(search)
                }
                if matches.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "暂无模型定价" : "找不到模型",
                                           systemImage: "dollarsign.circle")
                }
                ForEach(matches) { item in
                    priceRow(item)
                }
            } else if error == nil {
                ProgressView("正在读取定价")
            }
        }
        .navigationTitle("模型定价")
        .searchable(text: $search, prompt: "搜索名称或模型 ID")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("添加模型定价", systemImage: "plus") { editing = Draft() }.disabled(working)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { draft in
            PriceEditor(draft: draft) { price in
                try await save(price, original: draft.original)
            }
        }
        .alert("删除模型定价？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { row in
            Button("删除", role: .destructive) { Task { await remove(row) } }
            Button("取消", role: .cancel) {}
        } message: { row in
            Text("将从主机的定价表删除「\(row.displayName)」。")
        }
    }

    private func priceRow(_ item: WorkspaceModelPrice) -> some View {
        Button { editing = Draft(item) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(item.modelId).font(.caption.monospaced()).foregroundStyle(.secondary)
                Text("输入 \(item.inputCostPerMillion) · 输出 \(item.outputCostPerMillion) USD / 百万 Token")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(working)
        .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { deleting = item }.disabled(working)
        }
    }

    private func load() async {
        do {
            let items: [WorkspaceModelPrice] = try await api.invoke("get_model_pricing")
            guard !Task.isCancelled else { return }
            rows = items.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save(_ price: WorkspaceModelPrice, original: WorkspaceModelPrice?) async throws {
        let payload = try price.validate()
        guard let id = payload["modelId"] else { throw NativeWorkspaceError.invalidResponse }
        let current: [WorkspaceModelPrice] = try await api.invoke("get_model_pricing")
        guard current.first(where: { $0.id == id }) == original else { throw PricingError.changed }
        let _: HostEmptyResult = try await api.invoke("update_model_pricing", args: payload)
        await load()
        message = "模型定价已保存。"
    }

    private func remove(_ price: WorkspaceModelPrice) async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let current: [WorkspaceModelPrice] = try await api.invoke("get_model_pricing")
            guard current.first(where: { $0.id == price.id }) == price else { throw PricingError.changed }
            let _: HostEmptyResult = try await api.invoke("delete_model_pricing", args: ["modelId": price.id])
            await load()
            message = "模型定价已删除。"
        } catch {
            if !Task.isCancelled {
                await load()
                self.error = error.localizedDescription
            }
        }
    }

    private enum PricingError: LocalizedError {
        case changed
        var errorDescription: String? { "主机上的这条定价已更新或模型 ID 已存在，请重新加载后再操作。" }
    }

    private struct PriceEditor: View {
        @State var draft: Draft
        let onSave: (WorkspaceModelPrice) async throws -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var working = false
        @State private var error: String?

        var body: some View {
            NavigationStack {
                Form {
                    Section {
                        if draft.original == nil {
                            TextField("模型 ID", text: $draft.price.modelId)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            LabeledContent("模型 ID", value: draft.price.modelId)
                        }
                        TextField("显示名称", text: $draft.price.displayName)
                            .accessibilityIdentifier("model-price-display-name")
                    }
                    Section("USD / 百万 Token") {
                        amount("输入", $draft.price.inputCostPerMillion)
                        amount("输出", $draft.price.outputCostPerMillion)
                        amount("缓存读取", $draft.price.cacheReadCostPerMillion)
                        amount("缓存写入", $draft.price.cacheCreationCostPerMillion)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .disabled(working)
                .navigationTitle(draft.original == nil ? "添加模型定价" : "编辑模型定价")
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

        private func amount(_ name: String, _ text: Binding<String>) -> some View {
            LabeledContent(name) {
                TextField("0", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
        }

        private func save() async {
            guard !working else { return }
            working = true
            error = nil
            defer { working = false }
            do {
                try await onSave(draft.price)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct WorkspacePricingSource: View {
    private enum Source: String, CaseIterable, Identifiable {
        case response, request
        var id: Self { self }
        var title: String { self == .response ? "供应商返回的模型" : "客户端请求的模型" }
    }

    let api: NativeWorkspaceAPI
    @State private var app = WorkspaceTool.codex
    @State private var source: Source?
    @State private var loadedApp: WorkspaceTool?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        List {
            Picker("应用", selection: $app) {
                ForEach(WorkspaceTool.allCases.filter(\.supportsFailover)) { Text($0.title).tag($0) }
            }
            .disabled(working)
            if loadedApp != app {
                ProgressView("正在读取计价设置")
            } else if let error {
                WorkspaceLoadError(message: error, retry: load)
            }
            if let source, loadedApp == app {
                Picker("依据", selection: Binding(
                    get: { source },
                    set: { next in if next != source { Task { await set(next) } } }
                )) {
                    ForEach(Source.allCases) { Text($0.title).tag($0) }
                }
                .disabled(working)
            }
        }
        .navigationTitle("计价模型来源")
        .task(id: app) { await load() }
    }

    private func load() async {
        let current = app
        do {
            let result: String = try await api.invoke("get_pricing_model_source", args: ["appType": current.id])
            guard !Task.isCancelled, current == app else { return }
            guard let value = Source(rawValue: result) else { throw NativeWorkspaceError.invalidResponse }
            source = value
            loadedApp = current
            error = nil
        } catch {
            if !Task.isCancelled, current == app {
                source = nil
                self.error = error.localizedDescription
                loadedApp = current
            }
        }
    }

    private func set(_ target: Source) async {
        guard !working, loadedApp == app else { return }
        working = true
        defer { working = false }
        do {
            let _: HostEmptyResult = try await api.invoke("set_pricing_model_source", args: [
                "appType": app.id, "value": target.rawValue,
            ])
            source = target
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
