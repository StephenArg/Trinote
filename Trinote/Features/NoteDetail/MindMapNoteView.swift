import SwiftUI
import WebKit

struct MindMapNoteView: View {
    let json: String
    /// Serves `trinote-img://` photos rewritten from Trilium `api/attachments` / `api/images` URLs.
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    /// Opens the note a node links to.
    let openNote: (_ noteId: String) -> Void

    var body: some View {
        MindMapWebView(json: json, imageBytes: imageBytes, openNote: openNote)
            // Full-size host so the blocker joins the nav hierarchy (zero-frame hosts often don't).
            .background {
                NavigationPopGestureBlocker(blocked: true)
            }
    }
}

private struct MindMapWebView: UIViewRepresentable {
    let json: String
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    let openNote: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let uc = WKUserContentController()
        uc.add(context.coordinator, name: "mindmapViewerReady")
        context.coordinator.host.openNote = openNote
        context.coordinator.host.install(in: uc)
        uc.addUserScript(PageTexts.viewerScript)
        let config = WKWebViewConfiguration()
        config.userContentController = uc
        if let imageBytes {
            let schemeHandler = TriliumImageSchemeHandler(provider: imageBytes)
            config.setURLSchemeHandler(schemeHandler, forURLScheme: TriliumImageScheme.scheme)
            context.coordinator.imageSchemeHandler = schemeHandler
        }
        let webView = PopGestureSuppressingWKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.bounces = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        context.coordinator.json = json
        context.coordinator.webView = webView

        if let fileURL = Bundle.main.url(forResource: "mindmap-viewer", withExtension: "html") {
            webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.host.openNote = openNote
        context.coordinator.json = json
        context.coordinator.renderIfNeeded()
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        (webView as? PopGestureSuppressingWKWebView)?.restoreNavigationPopGesture()
    }

    class Coordinator: NSObject, WKScriptMessageHandler {
        let host = MindMapPageHost()
        var json: String = ""
        /// Held so the handler outlives the configuration that registered it.
        var imageSchemeHandler: TriliumImageSchemeHandler?
        weak var webView: WKWebView?
        private var isReady = false
        private var lastRenderedJSON: String?

        func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "mindmapViewerReady" {
                isReady = true
                // A fresh page (including one WebKit reloaded after iOS ended its process) has drawn nothing yet.
                lastRenderedJSON = nil
                renderIfNeeded()
            }
        }

        func renderIfNeeded() {
            guard isReady, let webView else { return }
            guard json != lastRenderedJSON else { return }
            lastRenderedJSON = json
            webView.callAsyncJavaScript("await window.mindmapViewer.load(json);", arguments: ["json": json], in: nil, in: .page) { result in
                if case .failure(let error) = result { Log.api.error("Failed to draw the mind map: \(error)") }
            }
        }
    }
}

/// WKWebView that keeps interactive-pop suppressed while it is in a window.
final class PopGestureSuppressingWKWebView: WKWebView {
    private var isRetainingPopSuppression = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            retainPopSuppression()
            // SwiftUI NavigationStack may attach the nav controller one runloop later.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                NavigationPopGestureSuppression.reassertIfNeeded(from: self)
            }
        } else {
            releasePopSuppression()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isRetainingPopSuppression {
            NavigationPopGestureSuppression.reassertIfNeeded(from: self)
        }
    }

    func restoreNavigationPopGesture() {
        releasePopSuppression()
    }

    private func retainPopSuppression() {
        guard !isRetainingPopSuppression else {
            NavigationPopGestureSuppression.reassertIfNeeded(from: self)
            return
        }
        isRetainingPopSuppression = NavigationPopGestureSuppression.retain(from: self)
    }

    private func releasePopSuppression() {
        guard isRetainingPopSuppression else { return }
        NavigationPopGestureSuppression.release(from: self)
        isRetainingPopSuppression = false
    }

    deinit {
        if isRetainingPopSuppression {
            NavigationPopGestureSuppression.release(from: nil)
        }
    }
}
