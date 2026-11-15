import SwiftUI
import WebKit

/// Read-only static document/page surface. Rich-page JavaScript policy waits for the frozen contract.
struct DocumentPageViewer: UIViewRepresentable {
    let reference: ViewerReference
    func makeCoordinator() -> Coordinator { Coordinator(reference: reference) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: reference.url, cachePolicy: .reloadIgnoringLocalCacheData))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        if context.coordinator.reference != reference {
            context.coordinator.reference = reference
            view.load(URLRequest(url: reference.url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var reference: ViewerReference
        init(reference: ViewerReference) { self.reference = reference }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, reference.allowsNavigation(to: url) else {
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
    }
}
