import SwiftUI
import WebKit

struct WorkspaceConnectionScreen: View {
    @AppStorage("workspaceAddress") private var address = ""
    @State private var workspaceURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let workspaceURL {
                WorkspaceWebView(url: workspaceURL)
                    .ignoresSafeArea(.container, edges: .bottom)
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
    }
}

private struct WorkspaceWebView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(origin: url)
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

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let origin: URL
        init(origin: URL) { self.origin = origin }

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
            if sameOrigin(url) {
                decisionHandler(.allow)
            } else {
                if navigationAction.navigationType == .linkActivated { openExternally(url) }
                decisionHandler(.cancel)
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
            guard ["https", "http"].contains(url.scheme ?? "") else { return }
            UIApplication.shared.open(url)
        }

        private func present(_ alert: UIAlertController, from view: WKWebView) -> Bool {
            guard var presenter = view.window?.rootViewController else { return false }
            while let presented = presenter.presentedViewController { presenter = presented }
            presenter.present(alert, animated: true)
            return true
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            if !present(alert, from: webView) { completionHandler() }
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确认", style: .default) { _ in completionHandler(true) })
            if !present(alert, from: webView) { completionHandler(false) }
        }
    }
}
