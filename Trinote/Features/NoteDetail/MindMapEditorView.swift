import SwiftUI
import WebKit

/// What the panel of a node has the app pick.
enum MindMapEditorSheet: String, Identifiable {
    case icon, note
    var id: String { rawValue }
}

final class MindMapEditorBridge: ObservableObject {
    fileprivate weak var coordinator: MindMapEditorWebView.Coordinator?
    @Published var sheet: MindMapEditorSheet?

    fileprivate func pickedIcon(_ iconClass: String) {
        coordinator?.run("await window.mindmapEditor.addIcon(icon);", ["icon": iconClass])
    }

    fileprivate func pickedNote(_ noteId: String) {
        coordinator?.run("window.mindmapEditor.linkNote(noteId);", ["noteId": noteId])
    }

    func getMapData(completion: @escaping (_ json: String) -> Void) {
        guard let coordinator else {
            completion("{}")
            return
        }
        coordinator.getMapData(completion: completion)
    }
}

struct MindMapEditorView: View {
    let noteId: String
    let initialJSON: String
    @ObservedObject var bridge: MindMapEditorBridge
    var onMapChanged: (() -> Void)?
    /// Serves `trinote-img://` photos rewritten from Trilium `api/attachments` / `api/images` URLs.
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    /// The note's newest saved map (Autosave updates it), shown if the page reloads after its process ended.
    var currentJSON: (() -> String)?
    /// Opens the note a node links to.
    let openNote: (_ noteId: String) -> Void
    let noteTitle: (_ noteId: String) async -> String?

    var body: some View {
        MindMapEditorWebView(
            initialJSON: initialJSON,
            bridge: bridge,
            onMapChanged: onMapChanged,
            imageBytes: imageBytes,
            currentJSON: currentJSON,
            openNote: openNote,
            noteTitle: noteTitle
        )
            .background {
                NavigationPopGestureBlocker(blocked: true)
            }
            .sheet(item: $bridge.sheet) { sheet in
                switch sheet {
                case .icon:
                    InlineIconPickerSheet { bridge.pickedIcon($0) }
                case .note:
                    NotePickerSheet(
                        excludeNoteId: noteId,
                        navigationTitleOverride: String(localized: "Link to a Note", comment: "Canvas editor: title of the note picker"),
                        hidesEmbeddedTreeToolbar: true,
                        hidesEmbeddedTreeRootHeader: true,
                        hidesEmbeddedTreeTabsBar: true
                    ) { pickedId, _ in
                        bridge.pickedNote(pickedId)
                    }
                }
            }
    }
}

private struct MindMapEditorWebView: UIViewRepresentable {
    let initialJSON: String
    let bridge: MindMapEditorBridge
    var onMapChanged: (() -> Void)?
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    var currentJSON: (() -> String)?
    let openNote: (String) -> Void
    let noteTitle: (String) async -> String?

    func makeCoordinator() -> Coordinator {
        Coordinator(initialJSON: initialJSON)
    }

    private func update(_ coordinator: Coordinator) {
        coordinator.onMapChanged = onMapChanged
        coordinator.currentJSON = currentJSON
        coordinator.onPick = { [weak bridge] in bridge?.sheet = $0 }
        coordinator.host.openNote = openNote
        coordinator.host.noteTitle = noteTitle
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        bridge.coordinator = coordinator
        update(coordinator)

        let uc = WKUserContentController()
        uc.add(coordinator, name: "mindmapEditorReady")
        uc.add(coordinator, name: "mindmapChanged")
        uc.add(coordinator, name: "mindmapPick")
        coordinator.host.install(in: uc)
        uc.addUserScript(PageTexts.mindMapEditorScript)

        let config = WKWebViewConfiguration()
        config.userContentController = uc
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if let imageBytes {
            let schemeHandler = TriliumImageSchemeHandler(provider: imageBytes)
            config.setURLSchemeHandler(schemeHandler, forURLScheme: TriliumImageScheme.scheme)
            coordinator.imageSchemeHandler = schemeHandler
        }

        let webView = PopGestureSuppressingWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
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
        coordinator.webView = webView
        webView.applyTrinoteAppearanceMode()

        if let fileURL = Bundle.main.url(forResource: "mindmap-editor", withExtension: "html") {
            webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.applyTrinoteAppearanceMode()
        update(context.coordinator)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        (webView as? PopGestureSuppressingWKWebView)?.restoreNavigationPopGesture()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let host = MindMapPageHost()
        var onMapChanged: (() -> Void)?
        var onPick: ((MindMapEditorSheet) -> Void)?
        /// Held so the handler outlives the configuration that registered it.
        var imageSchemeHandler: TriliumImageSchemeHandler?
        var currentJSON: (() -> String)?
        private let initialJSON: String
        private var editorReady = false
        private var isRecovering = false
        private let processRecovery = WebContentProcessRecovery(label: "Mind map editor")

        init(initialJSON: String) {
            self.initialJSON = initialJSON
        }

        func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "mindmapEditorReady":
                editorReady = true
                let recovering = isRecovering
                isRecovering = false
                loadData(EditorReloadRecovery.content(
                    pending: nil,
                    latest: recovering ? currentJSON?() : nil,
                    initial: initialJSON
                ))
            case "mindmapChanged":
                DispatchQueue.main.async { [weak self] in
                    self?.onMapChanged?()
                }
            case "mindmapPick":
                if let sheet = (message.body as? String).flatMap(MindMapEditorSheet.init(rawValue:)) { onPick?(sheet) }
            default:
                break
            }
        }

        /// iOS ended the page's process (see `EditorReloadRecovery`). Until the reloaded page is ready again the
        /// bridge hands back a placeholder, which saving ignores.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            editorReady = false
            isRecovering = true
            processRecovery.pageProcessEnded { [weak webView] in
                guard let webView, let fileURL = Bundle.main.url(forResource: "mindmap-editor", withExtension: "html") else { return }
                webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
            }
        }

        func loadData(_ json: String) {
            run("await window.mindmapEditor.load(json);", ["json": json])
        }

        func run(_ script: String, _ arguments: [String: Any]) {
            guard editorReady, let webView else { return }
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                if case .failure(let error) = result { Log.api.error("Mind map script failed: \(error)") }
            }
        }

        func getMapData(completion: @escaping (_ json: String) -> Void) {
            guard editorReady, let webView else {
                completion("{}")
                return
            }
            let js = "return window.mindmapEditor.getData();"
            webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    if let json = value as? String {
                        completion(json)
                    } else {
                        completion("{}")
                    }
                case .failure(let error):
                    Log.api.error("getMapData failed: \(error)")
                    completion("{}")
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Log.api.error("MindMap WKWebView navigation failed: \(error)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Log.api.error("MindMap WKWebView provisional navigation failed: \(error)")
        }
    }
}
