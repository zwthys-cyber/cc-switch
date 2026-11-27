import SwiftUI

struct NativeWorkspace: View {
    let service: any NativeWorkspaceService
    let host: String
    let history: WorkspaceChatHistory?
    var management: NativeWorkspaceAPI? = nil
    let onManage: () -> Void

    var body: some View {
        TabView {
            NavigationStack {
                if let management {
                    NativeProviders(api: management)
                } else {
                    ProviderScreen(service: service)
                }
            }
            .tabItem { Label("供应商", systemImage: "square.stack.3d.up") }

            NavigationStack {
                NativeChatScreen(service: service, history: history)
            }
            .tabItem { Label("对话", systemImage: "text.bubble") }

            NavigationStack {
                NativeSessionsScreen(service: service)
            }
            .tabItem { Label("会话", systemImage: "clock.arrow.circlepath") }

            NavigationStack {
                NativeUsageScreen(service: service)
            }
            .tabItem { Label("用量", systemImage: "chart.bar.xaxis") }

            NavigationStack {
                List {
                    Section("主机") {
                        LabeledContent("地址", value: host)
                        Button(action: onManage) {
                            Label("连接设置", systemImage: "link")
                        }
                    }
                    if let management { NativeManagementLinks(api: management) }
                }
                .navigationTitle("更多")
            }
            .tabItem { Label("更多", systemImage: "ellipsis") }
        }
        .tint(.indigo)
    }
}

private struct NativeUsageScreen: View {
    let service: any NativeWorkspaceService
    @State private var summary: WorkspaceUsage?
    @State private var error: String?

    var body: some View {
        List {
            if let summary {
                Section("累计用量") {
                    LabeledContent("请求数", value: summary.totalRequests.formatted())
                    LabeledContent("输入 Token", value: summary.totalInputTokens.formatted())
                    LabeledContent("输出 Token", value: summary.totalOutputTokens.formatted())
                    LabeledContent("费用（USD）", value: summary.totalCost)
                }
            }
            if let error {
                WorkspaceLoadError(message: error, retry: load)
            } else if summary == nil {
                ProgressView("正在获取用量")
            }
        }
        .navigationTitle("用量")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            summary = try await service.usage()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct NativeSessionsScreen: View {
    let service: any NativeWorkspaceService
    @State private var sessions: [WorkspaceSession]?
    @State private var error: String?
    @State private var search = ""

    private var filteredSessions: [WorkspaceSession] {
        let items = (sessions ?? []).sorted { ($0.lastActiveAt ?? 0) > ($1.lastActiveAt ?? 0) }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter { session in
            [session.label, session.projectDir ?? "", session.providerId].contains {
                $0.localizedStandardContains(query)
            }
        }
    }

    var body: some View {
        List {
            if let error {
                WorkspaceLoadError(message: error, retry: load)
            } else if sessions == nil {
                ProgressView("正在加载主机会话")
            }
            if filteredSessions.isEmpty, sessions != nil, error == nil {
                ContentUnavailableView(search.isEmpty ? "暂无会话" : "找不到会话", systemImage: "clock")
            }
            ForEach(filteredSessions) { session in
                NavigationLink {
                    NativeTranscriptScreen(service: service, session: session)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.label).lineLimit(2)
                        Text(session.projectDir ?? session.providerId)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .disabled(session.sourcePath == nil)
            }
        }
        .navigationTitle("会话")
        .searchable(text: $search, prompt: "搜索会话或项目")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            sessions = try await service.sessions()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct NativeTranscriptScreen: View {
    let service: any NativeWorkspaceService
    let session: WorkspaceSession
    @State private var messages: [WorkspaceTranscriptMessage]?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                WorkspaceLoadError(message: error, retry: load)
            } else if let messages {
                if messages.isEmpty {
                    ContentUnavailableView("暂无消息", systemImage: "text.bubble")
                }
                ForEach(messages.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(messages[index].role).font(.subheadline.weight(.semibold))
                        Text(verbatim: messages[index].text)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                ProgressView("正在读取会话")
            }
        }
        .navigationTitle(session.label)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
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

struct WorkspaceLoadError: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button("重试") { Task { await retry() } }
        }
    }
}
