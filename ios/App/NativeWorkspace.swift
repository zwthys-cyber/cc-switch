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
