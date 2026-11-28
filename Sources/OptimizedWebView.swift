import SwiftUI
import WebKit

@MainActor
final class BloxdPackBridge {
    static let shared = BloxdPackBridge()
    private weak var webView: WKWebView?
    private var pending: (data: Data, filename: String)?

    func attach(_ webView: WKWebView) {
        self.webView = webView
        tryDeliverPending()
    }

    func queue(_ pack: ModPack) throws {
        let data = try Data(contentsOf: pack.fileURL)
        guard data.count <= 8 * 1024 * 1024 else {
            throw NSError(domain: "I-Bloxd", code: 1, userInfo: [NSLocalizedDescriptionKey: "This ZIP is larger than the 8 MB in-app transfer limit. Open it from Bloxd's own file chooser instead."])
        }
        pending = (data, pack.fileURL.lastPathComponent)
        tryDeliverPending()
    }

    func tryDeliverPending() {
        guard let webView, let pending else { return }
        let base64 = pending.data.base64EncodedString()
        let safeName = pending.filename.replacingOccurrences(of: "'", with: "")
        let script = """
        (() => {
          const raw = atob('\(base64)');
          const bytes = new Uint8Array(raw.length);
          for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
          const file = new File([bytes], '\(safeName)', { type: 'application/zip' });
          const transfer = new DataTransfer();
          transfer.items.add(file);
          const inputs = Array.from(document.querySelectorAll('input[type="file"]:not(:disabled)'));
          const input = inputs.find(el => /zip/i.test(el.accept || '')) || inputs[0];
          if (!input) return 'no-file-input';
          try {
            input.files = transfer.files;
            input.dispatchEvent(new Event('input', { bubbles: true }));
            input.dispatchEvent(new Event('change', { bubbles: true }));
            return 'file-sent';
          } catch (error) {
            return 'file-transfer-blocked';
          }
        })();
        """
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self else { return }
            if let result = result as? String, result == "file-sent" {
                self.pending = nil
            }
        }
    }
}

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
        BloxdPackBridge.shared.attach(webView)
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

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        var lastReloadToken: UUID?
        var hasStartedInitialLoad = false

        private var activeDownloadDestination: URL?
        private var activeDownloadSource: URL?
        private var activeDownloadName = "Downloaded pack"
        private var activeDownloadKind: ModKind = .other

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let response = navigationResponse.response
            let filename = response.suggestedFilename?.lowercased() ?? ""
            let mime = response.mimeType?.lowercased() ?? ""
            if filename.hasSuffix(".zip") || mime == "application/zip" || mime == "application/x-zip-compressed" {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            activeDownloadSource = navigationResponse.response.url
            let pageURL = webView.url?.absoluteString.lowercased() ?? ""
            activeDownloadKind = pageURL.contains("shader") ? .shader : (pageURL.contains("texture") ? .texture : (pageURL.contains("/workshop/") ? .mod : .other))
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            do {
                try FileManager.default.createDirectory(at: ModLibraryPaths.directory, withIntermediateDirectories: true)
                let proposedName = suggestedFilename.isEmpty ? "Downloaded pack.zip" : suggestedFilename
                let cleanName = proposedName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\\\", with: "-")
                activeDownloadName = (cleanName as NSString).deletingPathExtension
                let destination = ModLibraryPaths.directory.appendingPathComponent("\(UUID().uuidString).zip")
                activeDownloadDestination = destination
                completionHandler(destination)
            } catch {
                print("I-Bloxd download destination failed: \(error.localizedDescription)")
                completionHandler(nil)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let destination = activeDownloadDestination else { return }
            let source = activeDownloadSource
            let name = activeDownloadName
            let kind = activeDownloadKind
            activeDownloadDestination = nil
            activeDownloadSource = nil
            Task { @MainActor in
                ModLibraryStore.shared.registerDownloadedFile(at: destination, sourceURL: source, name: name, kind: kind)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            print("I-Bloxd Workshop download failed: \(error.localizedDescription)")
            activeDownloadDestination = nil
            activeDownloadSource = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            BloxdPackBridge.shared.tryDeliverPending()
        }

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
