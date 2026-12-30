// Cue login callback flow adapted from ldjx7/multi-agent-account-manager (8cc6a75).
import SwiftUI
import WebKit

struct CueDirectLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @State private var nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    @State private var webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            CueLoginWebView(webView: webView) { url in
                guard let callback = CueDirectProtocol.callback(url, nonce: nonce) else { return }
                Task { await verify(token: callback.token, code: callback.code) }
            }
            .navigationTitle("Sign in to Cue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel", action: onDismiss) }
                ToolbarItem(placement: .topBarTrailing) {
                    if working { ProgressView() }
                    else { Button("Verify") { Task { await verifyCookies() } } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error { Text(error).font(.caption).foregroundStyle(.red).padding() }
            }
            .onAppear {
                let redirect = "https://cue.im/login-success?desktopAgents=1&agentsScheme=cue&nonce=\(nonce)"
                var components = URLComponents(string: "https://cue.im/login")!
                components.queryItems = [URLQueryItem(name: "from", value: "desktop"),
                    URLQueryItem(name: "type", value: "signIn"),
                    URLQueryItem(name: "desktopAgents", value: "1"),
                    URLQueryItem(name: "nonce", value: nonce),
                    URLQueryItem(name: "redirectUrl", value: redirect)]
                if let url = components.url { webView.load(URLRequest(url: url)) }
            }
        }
    }

    private func verifyCookies() async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let token = cookies.first {
            ($0.domain == "cue.im" || $0.domain.hasSuffix(".cue.im") || $0.domain == "manus.im" || $0.domain.hasSuffix(".manus.im"))
                && ($0.name == "cue_session_id" || $0.name == "session_id")
        }?.value
        let cookieHeader = cookies.filter {
            $0.domain == "cue.im" || $0.domain.hasSuffix(".cue.im")
                || $0.domain == "manus.im" || $0.domain.hasSuffix(".manus.im")
        }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        await verify(token: token, code: nil, cookieHeader: cookieHeader.isEmpty ? nil : cookieHeader)
    }

    private func verify(token: String?, code: String?, cookieHeader: String? = nil) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let resolved: String
            if let token, !token.isEmpty { resolved = token }
            else if let code, !code.isEmpty { resolved = try await CueDirectClient.shared.exchange(code: code) }
            else { throw CueDirectError.invalidLogin }
            let credentials = try await CueDirectClient.shared.verify(token: resolved, cookieHeader: cookieHeader)
            store.completeCueDirectLogin(credentials)
            guard store.isCueDirectSignedIn else { throw CueDirectError.invalidLogin }
            await store.refreshCueAgents()
            onDismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct CueLoginWebView: UIViewRepresentable {
    let webView: WKWebView
    let onCallback: (URL) -> Void

    func makeUIView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        return webView
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onCallback: onCallback) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCallback: (URL) -> Void
        init(onCallback: @escaping (URL) -> Void) { self.onCallback = onCallback }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, ["cue", "cuedev"].contains(url.scheme ?? "") {
                onCallback(url)
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }
}
