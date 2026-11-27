import SwiftUI
import WebKit

struct WorkspaceConnectionScreen: View {
    @AppStorage("workspaceAddress") private var address = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var token = ""
    @State private var savedToken = false
    @State private var remember = true
    @State private var connection: WorkspaceConnection?
    @State private var errorMessage: String?
    @State private var webError: String?
    @State private var isConnecting = false
    @State private var didAttemptReconnect = false
    @State private var forgetConfirmation = false

    var body: some View {
        Group {
            if let connection {
                WorkspaceWebView(connection: connection, onManage: returnToConnections) { webError = $0 }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .overlay {
                        if let webError {
                            VStack(spacing: 12) {
                                ContentUnavailableView("无法打开工作台", systemImage: "network.slash", description: Text(webError))
                                Button("返回连接设置", action: returnToConnections)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(uiColor: .systemBackground))
                        }
                    }
            } else {
                setup
            }
        }
        .toolbar(connection == nil ? .visible : .hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !didAttemptReconnect else { return }
            didAttemptReconnect = true
            updateSavedToken()
            if savedToken { await connect() }
        }
        .onChange(of: address) { _, _ in updateSavedToken() }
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
        connection = nil
        token = ""
        webError = nil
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
        webError = nil
        defer { isConnecting = false }
        do {
            try await candidate.verify()
            if remember, !WorkspaceKeychain.save(secret, for: url) {
                errorMessage = "已连接，但钥匙串未能保存令牌。"
            } else if !remember {
                WorkspaceKeychain.forget(url)
            }
            token = ""
            updateSavedToken()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                connection = candidate
            }
        } catch {
            errorMessage = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

private struct WorkspaceWebView: UIViewRepresentable {
    let connection: WorkspaceConnection
    let onManage: () -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(origin: connection.url, onManage: onManage, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let controller = configuration.userContentController
        controller.add(context.coordinator, name: "ccSwitchWorkspace")
        if let text = try? JSONEncoder().encode([connection.url.absoluteString, connection.token]),
           let pair = String(data: text, encoding: .utf8) {
            controller.addUserScript(WKUserScript(
                source: """
                (() => {
                  const [address, token] = \(pair);
                  if (location.origin === new URL(address).origin) {
                    Object.defineProperty(window, "__ccSwitchNativeToken", { configurable: true, value: token });
                  }
                })();
                """,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.load(URLRequest(url: connection.url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "ccSwitchWorkspace")
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
        private let origin: URL
        private let onManage: () -> Void
        private let onError: (String) -> Void
        private weak var webView: WKWebView?
        private var destinations: [ObjectIdentifier: URL] = [:]

        init(origin: URL, onManage: @escaping () -> Void, onError: @escaping (String) -> Void) {
            self.origin = origin
            self.onManage = onManage
            self.onError = onError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let url = message.frameInfo.request.url, sameOrigin(url),
                  let action = message.body as? String else { return }
            switch action {
            case "manage": onManage()
            case "send": UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            case "complete": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }

        private func sameOrigin(_ url: URL) -> Bool {
            url.scheme == "https" && url.host == origin.host
                && (url.port ?? 443) == (origin.port ?? 443)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let blobOrigin = url.scheme == "blob" ? URL(string: String(url.absoluteString.dropFirst(5))) : nil
            if navigationAction.shouldPerformDownload && (sameOrigin(url) || blobOrigin.map(sameOrigin) == true) {
                decisionHandler(.download)
            } else if sameOrigin(url) {
                decisionHandler(.allow)
            } else {
                if navigationAction.navigationType == .linkActivated { openExternally(url) }
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onError(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            self.webView = webView
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let filename = URL(fileURLWithPath: suggestedFilename).lastPathComponent
                let destination = directory.appending(path: filename)
                destinations[ObjectIdentifier(download)] = destination
                completionHandler(destination)
            } catch {
                completionHandler(nil)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let file = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.completionWithItemsHandler = { _, _, _, _ in
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
            if !present(share) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            if let file = destinations.removeValue(forKey: ObjectIdentifier(download)) {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let allowed = navigationResponse.response.url.map(sameOrigin) ?? false
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url { openExternally(url) }
            return nil
        }

        private func openExternally(_ url: URL) {
            guard ["https", "http", "mailto"].contains(url.scheme ?? "") else { return }
            UIApplication.shared.open(url)
        }

        private func present(_ controller: UIViewController) -> Bool {
            guard var presenter = webView?.window?.rootViewController else { return false }
            while let presented = presenter.presentedViewController { presenter = presented }
            presenter.present(controller, animated: true)
            return true
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            self.webView = webView
            if !present(alert) { completionHandler() }
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确认", style: .default) { _ in completionHandler(true) })
            self.webView = webView
            if !present(alert) { completionHandler(false) }
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: prompt, message: nil, preferredStyle: .alert)
            alert.addTextField { field in
                field.text = defaultText
                field.autocorrectionType = .no
                field.autocapitalizationType = .none
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "确认", style: .default) { [weak alert] _ in
                completionHandler(alert?.textFields?.first?.text)
            })
            self.webView = webView
            if !present(alert) { completionHandler(nil) }
        }
    }
}
