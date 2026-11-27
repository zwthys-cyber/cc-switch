import SwiftUI
import WebKit

struct WorkspaceConnectionScreen: View {
    @AppStorage("workspaceAddress") private var address = ""
    @State private var workspaceURL: URL?
    @State private var errorMessage: String?
    @State private var webError: String?

    var body: some View {
        Group {
            if let workspaceURL {
                WorkspaceWebView(url: workspaceURL) { webError = $0 }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .overlay {
                        if let webError {
                            ContentUnavailableView(
                                "无法打开工作台", systemImage: "network.slash",
                                description: Text(webError)
                            )
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("断开") { self.workspaceURL = nil }
                        }
                    }
            } else {
                Form {
                    Section("桌面主机") {
                        TextField("https://主机地址", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .accessibilityIdentifier("workspace-address")
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit(connect)
                    }
                    Section {
                        Button("打开工作台", action: connect)
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                    }
                    Section {
                        NavigationLink("仅切换供应商") { ConnectionScreen() }
                    }
                }
            }
        }
        .navigationTitle("CC Switch")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connect() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            errorMessage = "请输入主机的 HTTPS 地址。"
            return
        }
        components.path = "/"
        guard let url = components.url else { return }
        workspaceURL = url
        errorMessage = nil
        webError = nil
    }
}

private struct WorkspaceWebView: UIViewRepresentable {
    let url: URL
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(origin: url, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        private let origin: URL
        private let onError: (String) -> Void
        private weak var webView: WKWebView?
        private var destinations: [ObjectIdentifier: URL] = [:]

        init(origin: URL, onError: @escaping (String) -> Void) {
            self.origin = origin
            self.onError = onError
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
