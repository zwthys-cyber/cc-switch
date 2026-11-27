import SwiftUI

struct WorkspaceConnectionScreen: View {
    @AppStorage("workspaceAddress") private var address = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var token = ""
    @State private var savedToken = false
    @State private var remember = true
    @State private var connection: ConnectedWorkspace?
    @State private var errorMessage: String?
    @State private var isConnecting = false
    @State private var didAttemptReconnect = false
    @State private var checkingKeychain = true
    @State private var keychainWarning = false
    @State private var forgetConfirmation = false

    var body: some View {
        Group {
            if let connection {
                NativeWorkspace(
                    service: connection.api,
                    host: connection.host,
                    history: connection.history,
                    management: connection.api,
                    onManage: returnToConnections
                )
            } else if checkingKeychain {
                ProgressView("正在打开工作台…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
            } else {
                NavigationStack { setup }
            }
        }
        .task {
            guard !didAttemptReconnect else { return }
            didAttemptReconnect = true
            defer { checkingKeychain = false }
            updateSavedToken()
            if savedToken { await connect() }
        }
        .onChange(of: address) { _, _ in updateSavedToken() }
        .alert("无法保存令牌", isPresented: $keychainWarning) {
            Button("好", role: .cancel) {}
        } message: {
            Text("本次已连接。下次打开 App 时需要再次输入令牌。")
        }
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 31, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.indigo)
                        .frame(width: 64, height: 64)
                        .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
                        .accessibilityHidden(true)
                    Text("连接工作台")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    Text("连接你的 CC Switch 主机，在 iPhone 上管理工具和对话。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("主机地址", systemImage: "server.rack").font(.subheadline.weight(.semibold))
                        TextField("https://主机地址", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { Task { await connect() } }
                            .accessibilityIdentifier("workspace-address")
                            .padding(12)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Label("连接令牌", systemImage: "key.horizontal").font(.subheadline.weight(.semibold))
                        HStack {
                            SecureField(savedToken ? "已保存在钥匙串" : "粘贴主机令牌", text: $token)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.go)
                                .onSubmit { Task { await connect() } }
                            Button("粘贴") {
                                token = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .padding(12)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Toggle(isOn: $remember) {
                        Text("记住此主机").font(.subheadline.weight(.semibold))
                        Text("将令牌保存在此 iPhone 的钥匙串。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                .disabled(isConnecting)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await connect() }
                } label: {
                    HStack(spacing: 10) {
                        if isConnecting { ProgressView().tint(.white) }
                        else { Image(systemName: "arrow.up.right") }
                        Text(isConnecting ? "正在连接…" : "打开工作台")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity, minHeight: 45)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 15))
                .tint(.indigo)
                .disabled(isConnecting)

                HStack {
                    NavigationLink("仅切换供应商") { ConnectionScreen() }
                    Spacer()
                    if savedToken {
                        Button("清除已保存令牌", role: .destructive) { forgetConfirmation = true }
                    }
                }
                .font(.footnote.weight(.medium))
                .disabled(isConnecting)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 23)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("CC Switch")
        .confirmationDialog("清除这个主机的令牌？", isPresented: $forgetConfirmation, titleVisibility: .visible) {
            Button("清除令牌", role: .destructive) {
                if let url = WorkspaceConnection.url(from: address), WorkspaceKeychain.forget(url) {
                    token = ""
                    updateSavedToken()
                } else {
                    errorMessage = "无法清除令牌，请重试。"
                }
            }
        }
    }

    private func updateSavedToken() {
        savedToken = WorkspaceConnection.url(from: address).flatMap(WorkspaceKeychain.token) != nil
    }

    private func returnToConnections() {
        connection?.api.disconnect()
        connection = nil
        token = ""
        updateSavedToken()
    }

    private func connect() async {
        guard !isConnecting else { return }
        guard let url = WorkspaceConnection.url(from: address) else {
            errorMessage = "请输入主机的 HTTPS 地址。"
            return
        }
        let entered = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = entered.isEmpty ? WorkspaceKeychain.token(for: url) ?? "" : entered
        let candidate = WorkspaceConnection(url: url, token: secret)
        guard candidate.hasValidToken else {
            errorMessage = "请输入主机提供的连接令牌。"
            return
        }

        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }
        do {
            try await candidate.verify()
            if remember, !WorkspaceKeychain.save(secret, for: url) {
                keychainWarning = true
            } else if !remember {
                WorkspaceKeychain.forget(url)
            }
            token = ""
            updateSavedToken()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                connection = ConnectedWorkspace(
                    api: NativeWorkspaceAPI(connection: candidate),
                    host: candidate.hostLabel,
                    history: WorkspaceChatHistory(origin: candidate.url)
                )
            }
        } catch {
            errorMessage = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private struct ConnectedWorkspace {
        let api: NativeWorkspaceAPI
        let host: String
        let history: WorkspaceChatHistory
    }
}
