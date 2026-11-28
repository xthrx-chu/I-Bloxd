import SwiftUI
import WebKit

/// WKWebView wrapper with a conservative third-party ad-network content blocker.
/// The filter targets known advertising hosts; it does not rewrite Bloxd game code
/// or block the first-party Bloxd domains.
struct OptimizedWebView: UIViewRepresentable {
    let url: URL
    var reloadToken: Binding<UUID>? = nil

    private static let adRuleListIdentifier = "io.xthrx.ibloxd.third-party-ad-filter.v1"

    private static let adBlockingRules = """
    [
      {
        "trigger": {
          "url-filter": ".*",
          "if-domain": [
            "doubleclick.net",
            "*.doubleclick.net",
            "googlesyndication.com",
            "*.googlesyndication.com",
            "googleadservices.com",
            "*.googleadservices.com",
            "googletagservices.com",
            "*.googletagservices.com",
            "adservice.google.com",
            "*.adservice.google.com",
            "adnxs.com",
            "*.adnxs.com",
            "adform.net",
            "*.adform.net",
            "amazon-adsystem.com",
            "*.amazon-adsystem.com",
            "taboola.com",
            "*.taboola.com",
            "outbrain.com",
            "*.outbrain.com"
          ]
        },
        "action": { "type": "block" }
      }
    ]
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.delaysContentTouches = false
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.isMultipleTouchEnabled = true

        // Compile and install the content rules before the first page request,
        // so ad-network resources are filtered from the initial navigation.
        WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: Self.adRuleListIdentifier,
            encodedContentRuleList: Self.adBlockingRules
        ) { ruleList, error in
            if let ruleList {
                webView.configuration.userContentController.add(ruleList)
            } else if let error {
                print("I-Bloxd ad filter unavailable: \(error.localizedDescription)")
            }
            DispatchQueue.main.async {
                guard !context.coordinator.hasStartedInitialLoad else { return }
                context.coordinator.hasStartedInitialLoad = true
                webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 60))
            }
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if let token = reloadToken?.wrappedValue, context.coordinator.lastReloadToken != token {
            context.coordinator.lastReloadToken = token
            webView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastReloadToken: UUID?
        var hasStartedInitialLoad = false

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            print("I-Bloxd navigation failed: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            print("I-Bloxd load failed: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard navigationAction.targetFrame == nil, let targetURL = navigationAction.request.url else { return nil }
            if ["https", "http"].contains(targetURL.scheme?.lowercased() ?? "") {
                webView.load(URLRequest(url: targetURL))
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let scheme = navigationAction.request.url?.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(["https", "http"].contains(scheme) ? .allow : .cancel)
        }
    }
}
