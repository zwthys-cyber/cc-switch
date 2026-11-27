import SwiftUI
import UniformTypeIdentifiers

struct NativeSessionsScreen: View {
    let service: any NativeWorkspaceService
    @State private var sessions: [WorkspaceSession]?
    @State private var error: String?
    @State private var query = ""
    @State private var sourceFilter = ""
    @State private var searchContent = false
    @State private var hostIndexEnabled = false
    @State private var indexedQuery = ""
    @State private var searchError: String?
    @State private var contentHits: [WorkspaceSession.Source: WorkspaceSessionSearch.Hit] = [:]
    @State private var indexStatus: WorkspaceSessionSearch.IndexStatus?
    @State private var selecting = false
    @State private var selection = Set<WorkspaceSession.Identity>()
    @State private var deleteTargets = [WorkspaceSession]()
    @State private var confirming = false
    @State private var deleting = false

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var providers: [String] {
        Set((sessions ?? []).map(\.providerId)).sorted()
    }

    private var filteredSessions: [WorkspaceSession] {
        (sessions ?? []).filter { session in
            guard sourceFilter.isEmpty || sourceFilter == session.providerId else { return false }
            return term.isEmpty || [session.label, session.projectDir ?? "", session.providerId].contains {
                $0.localizedStandardContains(term)
            } || hit(for: session) != nil
        }
    }

    var body: some View {
        List {
            Section {
                Picker("工具", selection: $sourceFilter) {
                    Text("全部").tag("")
                    ForEach(providers, id: \.self) { Text(toolName($0)).tag($0) }
                }
                if hostIndexEnabled {
                    Toggle("搜索会话正文", isOn: $searchContent)
                }
            }
            if let error { WorkspaceLoadError(message: error, retry: load) }
            if let searchError { WorkspaceLoadError(message: searchError, retry: retrySearch) }
            if searchContent, !term.isEmpty, let indexStatus, indexStatus.running {
                ProgressView("正在更新主机索引（\(indexStatus.processed)/\(indexStatus.total)）")
            }
            if sessions == nil, error == nil { ProgressView("正在加载主机会话") }
            if deleting { ProgressView("正在删除") }
            Section {
                if filteredSessions.isEmpty, sessions != nil, error == nil, indexedQuery == term || !searchContent {
                    ContentUnavailableView(term.isEmpty ? "暂无会话" : "找不到会话", systemImage: "clock")
                }
                ForEach(filteredSessions) { session in
                    if selecting {
                        Button { toggle(session) } label: {
                            HStack {
                                Image(systemName: selection.contains(session.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(.indigo)
                                row(session)
                            }
                        }
                        .disabled(session.source == nil || deleting)
                    } else {
                        NavigationLink {
                            NativeTranscriptScreen(service: service, session: session,
                                                   focusMessage: hit(for: session)?.snippets.first?.messageIndex)
                        } label: {
                            row(session)
                        }
                        .disabled(session.source == nil)
                        .swipeActions(allowsFullSwipe: false) {
                            if session.source != nil {
                                Button("删除", role: .destructive) { confirm([session]) }.disabled(deleting)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("会话")
        .searchable(text: $query, prompt: "搜索标题、项目或正文")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(selecting ? "完成" : "选择") {
                    selecting.toggle()
                    selection.removeAll()
                }
                .disabled(sessions?.isEmpty != false || deleting)
            }
            if selecting {
                ToolbarItem(placement: .bottomBar) {
                    Button("删除（\(selection.count)）", role: .destructive) {
                        confirm((sessions ?? []).filter { selection.contains($0.id) })
                    }
                    .disabled(selection.isEmpty || deleting)
                }
            }
        }
        .task { await load() }
        .task(id: searchContent && hostIndexEnabled ? term : "") { await search() }
        .onChange(of: searchContent) {
            if searchContent { Task { await syncIndex() } }
        }
        .refreshable { await load() }
        .alert("删除 \(deleteTargets.count) 个会话？", isPresented: $confirming) {
            Button("删除", role: .destructive) { Task { await delete() } }
            Button("取消", role: .cancel) { deleteTargets.removeAll() }
        } message: {
            Text("记录将从主机移除。")
        }
    }

    private func row(_ session: WorkspaceSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.label).foregroundStyle(.primary).lineLimit(2)
            Text(session.projectDir ?? toolName(session.providerId))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let snippet = hit(for: session)?.snippets.first {
                Text(verbatim: snippet.text)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func hit(for session: WorkspaceSession) -> WorkspaceSessionSearch.Hit? {
        guard searchContent, indexedQuery == term, let source = session.source else { return nil }
        return contentHits[source]
    }

    private func toolName(_ id: String) -> String { WorkspaceTool(rawValue: id)?.title ?? id }

    private func load() async {
        do {
            let items = try await service.sessions()
            guard !Task.isCancelled else { return }
            sessions = items.sorted { ($0.lastActiveAt ?? 0) > ($1.lastActiveAt ?? 0) }
            error = nil
            hostIndexEnabled = (try? await service.supportsSessionContentSearch()) == true
            if !hostIndexEnabled { searchContent = false }
            else if searchContent { await syncIndex() }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func syncIndex() async {
        do {
            try await service.indexSessionContent()
        } catch {
            if !Task.isCancelled { searchError = error.localizedDescription }
        }
    }

    private func retrySearch() async {
        await syncIndex()
        await search()
    }

    private func search() async {
        let initial = term
        searchError = nil
        indexStatus = nil
        indexedQuery = ""
        contentHits.removeAll()
        guard searchContent, hostIndexEnabled, !initial.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            repeat {
                let result = try await service.searchSessionContent(initial)
                guard !Task.isCancelled, searchContent, term == initial else { return }
                contentHits = Dictionary(result.hits.map { ($0.source, $0) }, uniquingKeysWith: { first, _ in first })
                indexStatus = result.status
                indexedQuery = initial
                if !result.status.running { return }
                try await Task.sleep(for: .seconds(2))
            } while !Task.isCancelled
        } catch {
            if !Task.isCancelled, searchContent, initial == term { searchError = error.localizedDescription }
        }
    }

    private func toggle(_ session: WorkspaceSession) {
        if selection.contains(session.id) { selection.remove(session.id) }
        else { selection.insert(session.id) }
    }

    private func confirm(_ sessions: [WorkspaceSession]) {
        deleteTargets = sessions
        confirming = !sessions.isEmpty
    }

    private func delete() async {
        guard !deleting, !deleteTargets.isEmpty else { return }
        deleting = true
        defer { deleting = false; deleteTargets = [] }
        do {
            let removedIDs = try await service.deleteSessions(deleteTargets)
            sessions?.removeAll { removedIDs.contains($0.id) }
            selection.subtract(removedIDs)
            if selection.isEmpty { selecting = false }
            error = removedIDs.count == deleteTargets.count ? nil
                : "删除了 \(removedIDs.count) 个会话，其余仍保留在主机上。"
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct NativeTranscriptScreen: View {
    let service: any NativeWorkspaceService
    let session: WorkspaceSession
    let focusMessage: Int?
    @State private var messages: [WorkspaceTranscriptMessage]?
    @State private var error: String?
    @State private var query = ""
    @State private var exportDocument: TranscriptDocument?
    @State private var exporting = false

    private var visibleIndices: [Int] {
        guard let messages else { return [] }
        return messages.indices.filter { query.isEmpty || messages[$0].text.localizedStandardContains(query) }
    }

    var body: some View {
        ScrollViewReader { scroll in
            List {
                if let error { WorkspaceLoadError(message: error, retry: load) }
                if let messages {
                    if visibleIndices.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "暂无消息" : "找不到消息", systemImage: "text.bubble")
                    }
                    ForEach(visibleIndices, id: \.self) { index in
                        messageRow(messages[index]).id(index)
                    }
                } else if error == nil {
                    ProgressView("正在读取会话")
                }
            }
            .onChange(of: messages?.count) {
                if let focusMessage, visibleIndices.contains(focusMessage) {
                    scroll.scrollTo(focusMessage, anchor: .top)
                }
            }
        }
        .navigationTitle(session.label)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "查找本会话消息")
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Menu {
                    if let messages, !messages.isEmpty {
                        Button("导出 Markdown", systemImage: "square.and.arrow.up") {
                            exportDocument = TranscriptDocument(text: markdown(messages))
                            exporting = true
                        }
                    }
                    if let resume = session.resumeCommand, !resume.isEmpty {
                        Button("复制恢复命令", systemImage: "doc.on.doc") { UIPasteboard.general.string = resume }
                    }
                } label: {
                    Label("会话操作", systemImage: "ellipsis.circle")
                }
                .disabled(messages?.isEmpty != false && session.resumeCommand == nil)
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: TranscriptDocument.markdown, defaultFilename: fileName) { result in
            if case let .failure(error) = result { self.error = error.localizedDescription }
            exportDocument = nil
        }
        .task { await load() }
    }

    private var fileName: String {
        let value = session.label.components(separatedBy: CharacterSet(charactersIn: "/\\:\n\r")).joined(separator: "-")
        return String(value.prefix(80)) + ".md"
    }

    private func markdown(_ items: [WorkspaceTranscriptMessage]) -> String {
        let sections = items.map { "## \(role($0.role))\n\n\($0.text)" }
        return (["# " + session.label] + sections).joined(separator: "\n\n") + "\n"
    }

    private func role(_ name: String) -> String {
        switch name {
        case "user": "用户"
        case "assistant": "助手"
        case "tool": "工具"
        case "system": "系统"
        default: name
        }
    }

    private func messageRow(_ message: WorkspaceTranscriptMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(role(message.role), systemImage: message.role == "assistant" ? "sparkles" : "text.bubble")
                .font(.subheadline.weight(.semibold))
            if let blocks = message.blocks, !blocks.isEmpty {
                ForEach(blocks.indices, id: \.self) { index in
                    TranscriptBlock(service: service, session: session, block: blocks[index])
                }
            } else {
                Text(verbatim: message.content ?? "").textSelection(.enabled)
            }
        }
        .padding(.vertical, 6)
        .buttonStyle(.borderless)
    }

    private func load() async {
        do {
            messages = try await service.transcript(for: session)
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct TranscriptBlock: View {
    let service: any NativeWorkspaceService
    let session: WorkspaceSession
    let block: WorkspaceTranscriptMessage.Block
    @State private var pages: [String] = []
    @State private var next: Int?
    @State private var busy = false
    @State private var error: String?

    private var reference: WorkspaceContentRef? { block.full ?? block.inputFull }

    var body: some View {
        if block.type == "tool_call" || block.type == "tool_result" || block.type == "thinking" {
            DisclosureGroup(block.title ?? block.rawName ?? (block.type == "thinking" ? "推理" : "工具输出")) { content }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if pages.isEmpty {
                if block.image == nil { Text(verbatim: block.inputPreview ?? block.label).textSelection(.enabled) }
            } else {
                ForEach(pages.indices, id: \.self) { index in
                    Text(verbatim: pages[index]).textSelection(.enabled)
                }
            }
            if let reference, pages.isEmpty || next != nil {
                Button(pages.isEmpty ? "查看全文" : "继续加载") {
                    Task { await load(reference) }
                }
                .disabled(busy)
            }
            if busy { ProgressView().controlSize(.small) }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            if let ref = block.image { TranscriptImage(service: service, session: session, ref: ref) }
            if let images = block.images {
                ForEach(images.indices, id: \.self) { index in
                    TranscriptImage(service: service, session: session, ref: images[index])
                }
            }
        }
    }

    private func load(_ ref: WorkspaceContentRef) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let page = try await service.sessionContent(ref, in: session, from: next)
            pages.append(page.text)
            next = page.nextOffset
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct TranscriptImage: View {
    let service: any NativeWorkspaceService
    let session: WorkspaceSession
    let ref: WorkspaceImageRef
    @State private var image: UIImage?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit()
                .accessibilityLabel(ref.alt ?? "会话图片")
        } else {
            Button(ref.alt ?? "加载图片", systemImage: "photo") {
                Task { await load() }
            }
            .disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let bytes = try await service.sessionImage(ref, in: session)
            guard let result = UIImage(data: bytes) else { throw NativeWorkspaceError.invalidResponse }
            image = result
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct TranscriptDocument: FileDocument {
    static let markdown = UTType(filenameExtension: "md") ?? .plainText
    static let readableContentTypes = [markdown]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
