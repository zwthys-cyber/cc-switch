import SwiftUI

@main
struct CompanionApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-test") {
                ProviderScreen(service: PreviewService())
            } else if ProcessInfo.processInfo.arguments.contains("--native-ui-test") {
                NativeWorkspace(service: PreviewService(), host: "example.test", history: nil, onManage: {})
            } else if ProcessInfo.processInfo.arguments.contains("--native-preset-ui-test") {
                NativePresetPreview()
            } else if ProcessInfo.processInfo.arguments.contains("--native-usage-ui-test") {
                NativeUsagePreview(service: PreviewService())
            } else if ProcessInfo.processInfo.arguments.contains("--native-skills-ui-test") {
                NativeSkillsPreview()
            } else if ProcessInfo.processInfo.arguments.contains("--native-routing-ui-test") {
                NativeRoutingPreview()
            } else {
                WorkspaceConnectionScreen()
            }
            #else
            WorkspaceConnectionScreen()
            #endif
        }
    }
}

struct ConnectionScreen: View {
    @AppStorage("companionAddress") private var address = ""
    @State private var token = ""
    @State private var service: ProviderAPI?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let service {
                ProviderScreen(service: service) {
                    self.service = nil
                    token = ""
                }
            } else {
                Form {
                    Section("主机连接") {
                        TextField("https://主机地址", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("连接令牌", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Section {
                        Button("连接") {
                            do {
                                service = try ProviderAPI(address: address, token: token)
                                token = ""
                                errorMessage = nil
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle("CC Switch")
            }
        }
    }
}

struct ProviderScreen: View {
    let service: any ProviderService
    var disconnect: (() -> Void)?

    @State private var tool = CodingTool.codex
    @State private var providers: [Provider] = []
    @State private var loadedTool: CodingTool?
    @State private var errorMessage: String?
    @State private var pending: Provider?
    @State private var isSwitching = false
    @State private var refreshID = 0

    var body: some View {
        List {
            Section {
                Picker("编程工具", selection: $tool) {
                    ForEach(CodingTool.allCases) { tool in
                        Text(tool.title).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isSwitching)
            }
            Section("供应商") {
                if let errorMessage, loadedTool == tool {
                    Text(errorMessage).foregroundStyle(.red)
                    Button("重新加载") { refreshID += 1 }
                } else if loadedTool != tool {
                    ProgressView("正在加载")
                } else if providers.isEmpty {
                    Text("请先在主机上添加供应商。").foregroundStyle(.secondary)
                } else {
                    ForEach(providers) { provider in
                        if provider.isCurrent {
                            Label(provider.name, systemImage: "checkmark.circle.fill")
                                .accessibilityIdentifier("active-provider")
                        } else {
                            Button(provider.name) { pending = provider }
                                .disabled(isSwitching)
                        }
                    }
                }
                if isSwitching {
                    ProgressView("正在切换")
                }
            }
        }
        .navigationTitle(tool.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let disconnect {
                    Button("断开连接", action: disconnect).disabled(isSwitching)
                }
            }
        }
        .task(id: LoadRequest(tool: tool, refreshID: refreshID)) {
            await reload(tool)
        }
        .refreshable {
            guard !isSwitching else { return }
            refreshID += 1
        }
        .alert(item: $pending) { provider in
            Alert(
                title: Text("切换到 \(provider.name)？"),
                message: Text("这会更新主机上的 \(tool.title) 配置。"),
                primaryButton: .default(Text("切换")) {
                    let selectedTool = tool
                    isSwitching = true
                    Task {
                        defer { isSwitching = false }
                        await reload(selectedTool, activating: provider.id)
                    }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private struct LoadRequest: Equatable {
        let tool: CodingTool
        let refreshID: Int
    }

    private func reload(_ requestedTool: CodingTool, activating id: String? = nil) async {
        do {
            let result = try await service.providers(for: requestedTool, activating: id)
            guard !Task.isCancelled, requestedTool == tool else { return }
            providers = result
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, requestedTool == tool else { return }
            providers = []
            errorMessage = error.localizedDescription
        }
        loadedTool = requestedTool
    }
}

#if DEBUG
@MainActor
private final class PreviewService: NativeWorkspaceService {
    private var currentID = "first"

    func providers(for tool: CodingTool, activating id: String?) async throws -> [Provider] {
        if let id {
            currentID = id
        }
        return [
            Provider(id: "first", name: "Provider A", isCurrent: currentID == "first"),
            Provider(id: "second", name: "Provider B", isCurrent: currentID == "second")
        ]
    }

    func models() async throws -> [WorkspaceModel] {
        [WorkspaceModel(id: "gpt-6.2-sol", name: "6.2 Sol")]
    }

    func reply(to messages: [WorkspaceMessage], model: String, append: (String) -> Void) async throws {
        append("模拟回复")
    }

    func sessions() async throws -> [WorkspaceSession] {
        [WorkspaceSession(providerId: "codex", sessionId: "1", title: "测试会话", summary: nil,
                          projectDir: "/test", lastActiveAt: 0, sourcePath: "/test/session")]
    }

    func transcript(for session: WorkspaceSession) async throws -> [WorkspaceTranscriptMessage] {
        [.init(role: "assistant", content: "主机会话正文", blocks: nil)]
    }

    func supportsSessionContentSearch() async throws -> Bool { true }

    func indexSessionContent() async throws {}

    func searchSessionContent(_ query: String) async throws -> WorkspaceSessionSearch {
        let hits: [WorkspaceSessionSearch.Hit] = "主机会话正文".contains(query) ? [
            .init(providerId: "codex", sourcePath: "/test/session", snippets: [
                .init(messageIndex: 0, text: "匹配：主机会话正文"),
            ]),
        ] : []
        return .init(hits: hits, status: .init(running: false, processed: 1, total: 1))
    }

    func deleteSessions(_ sessions: [WorkspaceSession]) async throws -> Set<WorkspaceSession.Identity> {
        Set(sessions.map(\.id))
    }

    func sessionContent(_ ref: WorkspaceContentRef, in session: WorkspaceSession, from offset: Int?) async throws -> WorkspaceContentPage {
        .init(text: "模拟全文", nextOffset: nil)
    }

    func sessionImage(_ ref: WorkspaceImageRef, in session: WorkspaceSession) async throws -> Data {
        throw NativeWorkspaceError.invalidResponse
    }

    func usage() async throws -> WorkspaceUsage {
        WorkspaceUsage(totalRequests: 7, totalCost: "0.42", totalInputTokens: 25, totalOutputTokens: 49)
    }
}
#endif
