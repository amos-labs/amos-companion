import SwiftUI
import WebKit

struct SandboxedHTMLView: UIViewRepresentable {
    let html: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        context.coordinator.latest = html
        let rules = #"[{"trigger":{"url-filter":"^(https?|wss?|file|ftp)://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "AMOS-No-Network", encodedContentRuleList: rules) { list, _ in
            guard let list else { return }
            view.configuration.userContentController.add(list)
            context.coordinator.ready = true
            context.coordinator.load(view)
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.latest = html
        context.coordinator.load(view)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var ready = false
        var latest = ""
        var shown: String?
        func load(_ view: WKWebView) {
            guard ready, shown != latest, latest.utf8.count <= 24 * 1024 else { return }
            shown = latest
            let policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:; script-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'\">"
            view.loadHTMLString(policy + latest, baseURL: nil)
        }
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
}
