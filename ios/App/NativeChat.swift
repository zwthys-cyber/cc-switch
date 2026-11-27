import CryptoKit
import SwiftUI

struct WorkspaceThread: Codable, Identifiable {
    var id = UUID()
    var messages: [WorkspaceMessage] = []
    var updatedAt = Date()

    var title: String {
        String((messages.first?.text ?? "新对话").prefix(80))
    }
}

struct WorkspaceChatHistory {
    private let url: URL

    init(origin: URL) {
        let digest = SHA256.hash(data: Data(origin.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        url = URL.applicationSupportDirectory.appending(path: "Conversations").appending(path: name + ".json")
    }

    func read() throws -> [WorkspaceThread] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([WorkspaceThread].self, from: Data(contentsOf: url))
    }

    func write(_ items: [WorkspaceThread]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(items).write(to: url, options: [.atomic, .completeFileProtection])
    }
}

struct NativeChatScreen: View {
    let service: any NativeWorkspaceService
    let history: WorkspaceChatHistory?
    @State private var models: [WorkspaceModel] = []
    @State private var model: String?
    @State private var modelError: String?
    @State private var thread = WorkspaceThread()
    @State private var recent: [WorkspaceThread] = []
    @State private var response = ""
    @State private var draft = ""
    @State private var failure: String?
    @State private var storageError: String?
    @State private var sendTask: Task<Void, Never>?
    @State private var showingHistory = false
    @State private var hasLoaded = false
    @State private var nearBottom = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            modelRow
            if let modelError {
                WorkspaceLoadError(message: modelError, retry: loadModels)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
            }
            if let storageError {
                Text(storageError).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            conversation
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red).padding(.horizontal)
            }
            composer
        }
        .navigationTitle("对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button("新对话", systemImage: "plus") { open(WorkspaceThread()) }
                    Button("历史对话", systemImage: "clock") { showingHistory = true }
                } label: {
                    Label("管理对话", systemImage: "square.and.pencil")
                }
                .disabled(sendTask != nil)
            }
        }
        .sheet(isPresented: $showingHistory) { historySheet }
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            restoreHistory()
            await loadModels()
        }
    }

    private var modelRow: some View {
        HStack {
            Label("Codex", systemImage: "sparkles").font(.subheadline.weight(.semibold))
            Spacer()
            if models.isEmpty {
                if modelError == nil { ProgressView().controlSize(.small) }
            } else {
                Picker("模型", selection: $model) {
                    ForEach(models) { item in
                        Text(item.title).tag(Optional(item.id))
                    }
                }
                .disabled(sendTask != nil)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if thread.messages.isEmpty, sendTask == nil {
                        ContentUnavailableView("开始新对话", systemImage: "text.bubble")
                            .accessibilityIdentifier("native-chat-empty")
                    }
                    ForEach(thread.messages) { message in bubble(message.text, role: message.role) }
                    if sendTask != nil {
                        if response.isEmpty {
                            ProgressView("正在回复").font(.footnote)
                        } else {
                            bubble(response, role: .assistant)
                        }
                    }
                    Color.clear.frame(height: 1).id("conversation-bottom")
                        .onAppear { nearBottom = true }
                        .onDisappear { nearBottom = false }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: response) {
                if nearBottom { proxy.scrollTo("conversation-bottom", anchor: .bottom) }
            }
            .onChange(of: thread.messages.count) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo("conversation-bottom", anchor: .bottom)
                }
            }
        }
        .accessibilityIdentifier("native-chat-messages")
    }

    private func bubble(_ text: String, role: WorkspaceMessage.Role) -> some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .padding(12)
            .background(role == .user ? Color.indigo.opacity(0.13) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity, alignment: role == .user ? .trailing : .leading)
            .accessibilityLabel(role == .user ? "你：\(text)" : "Codex：\(text)")
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("输入消息", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .accessibilityIdentifier("native-chat-input")
                .focused($composerFocused)
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            if let sendTask {
                Button {
                    sendTask.cancel()
                } label: {
                    Image(systemName: "stop.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("停止回复")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 44, height: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel("发送消息")
                .disabled(model == nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var historySheet: some View {
        NavigationStack {
            List {
                if recent.isEmpty {
                    ContentUnavailableView("暂无历史对话", systemImage: "clock")
                }
                ForEach(recent) { item in
                    Button {
                        open(item)
                        showingHistory = false
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.title).lineLimit(2)
                            Text(item.updatedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    recent.remove(atOffsets: offsets)
                    saveHistory()
                }
            }
            .navigationTitle("历史对话")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { showingHistory = false } } }
        }
    }

    private func loadModels() async {
        do {
            let available = try await service.models()
            models = available.filter { $0.id.hasPrefix("gpt-") }
            if model == nil || !models.contains(where: { $0.id == model }) {
                model = models.first { $0.id == "gpt-6.2-sol" }?.id ?? models.first?.id
            }
            modelError = models.isEmpty ? "没有可用模型。请检查主机上的 Codex 授权。" : nil
        } catch {
            if !Task.isCancelled { modelError = error.localizedDescription }
        }
    }

    private func open(_ item: WorkspaceThread) {
        thread = item
        draft = ""
        response = ""
        failure = nil
        nearBottom = true
    }

    private func restoreHistory() {
        do {
            recent = try history?.read() ?? []
            if let last = recent.first { open(last) }
        } catch {
            storageError = "无法读取本机对话历史。"
        }
    }

    private func saveHistory() {
        do {
            try history?.write(recent)
            storageError = nil
        } catch {
            storageError = "无法保存本机对话历史。"
        }
    }

    private func send() {
        guard let model, sendTask == nil else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.utf8.count <= 16384 else {
            failure = "消息太长，请缩短后再发送。"
            return
        }
        let outgoing = WorkspaceMessage(role: .user, text: text)
        var context = thread.messages
        while context.count >= 40 || context.reduce(text.utf8.count, { $0 + $1.text.utf8.count }) > 65536 {
            context.removeFirst(min(2, context.count))
        }
        while let index = context.lastIndex(where: { $0.text.utf8.count > 16384 }) {
            context.removeFirst(min((index / 2 + 1) * 2, context.count))
        }
        context.append(outgoing)
        thread.messages.append(outgoing)
        draft = ""
        response = ""
        failure = nil
        composerFocused = false
        nearBottom = true
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        sendTask = Task {
            defer {
                response = ""
                sendTask = nil
            }
            do {
                try await service.reply(to: context, model: model) { response += $0 }
                guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NativeWorkspaceError.interrupted
                }
                thread.messages.append(WorkspaceMessage(role: .assistant, text: response))
                thread.updatedAt = Date()
                recent.removeAll { $0.id == thread.id }
                recent.insert(thread, at: 0)
                saveHistory()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                thread.messages.removeLast()
                if draft.isEmpty { draft = text }
                if !Task.isCancelled {
                    failure = error.localizedDescription
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }
}
