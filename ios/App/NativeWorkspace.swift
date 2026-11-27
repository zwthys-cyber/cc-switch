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
                NativeUsageScreen(service: service, api: management)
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
