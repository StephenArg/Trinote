import SwiftUI
import WebKit

/// Lets the controls over a note map reach the page that draws it.
@MainActor
final class NoteMapPage {
    fileprivate weak var webView: WKWebView?

    func fit() { run("noteMap.fit()") }
    func setLinkDistance(_ value: Double) { run("noteMap.setLinkDistance(\(Int(value)))") }
    func setKeepsPlaces(_ value: Bool) { run("noteMap.setKeepsPlaces(\(value))") }

    private func run(_ script: String) {
        webView?.evaluateJavaScript("\(script); null") { _, error in
            if let error { Log.api.error("The note map's page failed: \(error)") }
        }
    }
}

/// Draws a note map with `note-map.html`.
struct NoteMapWebView: UIViewRepresentable {
    let graph: NoteMapGraph
    let page: NoteMapPage
    let linkDistance: Double
    let keepsPlaces: Bool
    let onOpen: (String) -> Void
    let onArranging: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(coordinator, name: "noteMap")
        let webView = PopGestureSuppressingWKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.allowsBackForwardNavigationGestures = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        update(coordinator)
        page.webView = webView
        if let url = Bundle.main.url(forResource: "note-map", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(context.coordinator)
        context.coordinator.draw()
    }

    private func update(_ coordinator: Coordinator) {
        coordinator.graph = graph
        coordinator.linkDistance = linkDistance
        coordinator.keepsPlaces = keepsPlaces
        coordinator.onOpen = onOpen
        coordinator.onArranging = onArranging
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "noteMap")
        (webView as? PopGestureSuppressingWKWebView)?.restoreNavigationPopGesture()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let page: NoteMapPage
        var graph: NoteMapGraph?
        var linkDistance = 40.0
        var keepsPlaces = false
        var onOpen: (String) -> Void = { _ in }
        var onArranging: (Bool) -> Void = { _ in }
        private var isReady = false
        private var drawn: NoteMapGraph?

        init(page: NoteMapPage) { self.page = page }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                isReady = true
                // A new page has drawn nothing, also one that WebKit loaded again after iOS ended its process.
                drawn = nil
                onArranging(false)
                draw()
            case "open": if let noteId = body["noteId"] as? String { onOpen(noteId) }
            case "held": UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case "arranging": onArranging(true)
            case "arranged": onArranging(false)
            default: break
            }
        }

        func draw() {
            guard isReady, let graph, graph != drawn, let webView = page.webView, let data = try? JSONEncoder().encode(graph),
                  let json = try? JSONSerialization.jsonObject(with: data) else { return }
            drawn = graph
            let icons = Set(graph.nodes.map(\.icon)).map { icon in
                // The class names come from labels, so nothing in them may end the attribute.
                "<span class=\"tn-icon \(icon.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == " " })\"></span>"
            }
            webView.callAsyncJavaScript(
                "noteMap.setKeepsPlaces(keepsPlaces); noteMap.setLinkDistance(linkDistance); await noteMap.load(graph, css);",
                arguments: ["graph": json, "css": TriliumInlineIconStyles.css(forHTML: icons.joined()), "linkDistance": linkDistance, "keepsPlaces": keepsPlaces],
                in: nil, in: .page
            ) { result in
                if case .failure(let error) = result { Log.api.error("The note map was not drawn: \(error)") }
            }
        }
    }
}
