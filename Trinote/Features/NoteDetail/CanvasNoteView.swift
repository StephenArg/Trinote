import SwiftUI
import WebKit

/// A canvas as this device last saved it. Reading view draws it until the server catches up: the exported SVG is
/// replaced in place on the server (the attachment list looks the same) and uploads only after the editor closes.
struct SavedCanvasPreview: Equatable {
    enum Drawing: Equatable {
        case svg(Data)
        /// No export came with the save, so the scene is drawn from its JSON.
        case scene
    }

    let json: String
    let svg: Data?
    /// Changes with every save, so reading view redraws.
    let generation: Int

    /// What to draw for a note whose body is `body`; `nil` once the body is another one (the server sent a newer).
    func drawing(for body: String?) -> Drawing? {
        guard body == json else { return nil }
        if let svg { return .svg(svg) }
        return NoteEditorSaving.isUsableCanvasJSON(json) ? .scene : nil
    }
}

struct CanvasNoteView: View {
    let noteId: String
    let attachments: [AttachmentItem]
    /// Whether `attachments` is the full list, so "none" means none rather than "not loaded yet".
    var attachmentsLoaded = false
    let client: (any TriliumClientProtocol)?
    let excalidrawJSON: String?
    var savedPreview: SavedCanvasPreview? = nil

    @State private var svgData: Data?
    @State private var isLoading = true
    @State private var useFallback = false
    @State private var errorMessage: String?
    /// No drawing and no exported preview: a new canvas, or a note just changed to Canvas.
    @State private var isEmpty = false
    /// The body isn't an Excalidraw scene, as after changing another type of note to Canvas.
    @State private var isUnreadable = false
    /// Intrinsic height of the fit-to-width canvas render (from the web view).
    @State private var contentHeight: CGFloat = 300
    /// Visible height of the enclosing note `ScrollView` — used as the body min height so pinch-zoom has room.
    @State private var viewportHeight: CGFloat = 0

    private var svgAttachment: AttachmentItem? {
        attachments.first { $0.title == "canvas-export.svg" && $0.mime == "image/svg+xml" }
    }

    /// At least the on-screen note viewport; grow if the fitted canvas is taller.
    private var bodyHeight: CGFloat {
        let minH = viewportHeight > 1 ? viewportHeight : contentHeight
        return max(contentHeight, minH)
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading canvas\u{2026}")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            } else if let svgData, !useFallback {
                CanvasSVGWebView(svgData: svgData, onHeightChanged: { contentHeight = $0 })
                    .frame(minHeight: bodyHeight)
                    .frame(height: bodyHeight)
            } else if useFallback, let json = excalidrawJSON, !json.isEmpty {
                ExcalidrawReadOnlyWebView(json: json, onHeightChanged: { contentHeight = $0 })
                    .frame(minHeight: bodyHeight)
                    .frame(height: bodyHeight)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Cannot Display Canvas", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                }
            } else if isUnreadable {
                ContentUnavailableView {
                    Label(String(localized: "Can't Show as a Canvas", comment: "Canvas note whose content is another type's"), systemImage: "paintpalette")
                } description: {
                    Text(String(
                        localized: "This note's content isn't a drawing. Edit the note to start one; saving it replaces the old content.",
                        comment: "Canvas note whose content is another type's"
                    ))
                }
            } else if isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "Empty Canvas", comment: "Canvas note with nothing drawn"), systemImage: "paintpalette")
                } description: {
                    Text(String(localized: "Edit the note to start drawing.", comment: "Canvas note with nothing drawn"))
                }
            } else {
                ContentUnavailableView {
                    Label("No Preview Available", systemImage: "paintpalette")
                } description: {
                    Text("This canvas note doesn't have a preview yet. Open it in the Trilium web or desktop app to generate one.")
                }
            }
        }
        .background {
            EnclosingScrollViewportHeightReader { height in
                if abs(height - viewportHeight) > 0.5 {
                    viewportHeight = height
                }
            }
        }
        .task(id: "\(attachments.count)-\(attachmentsLoaded)-\(savedPreview?.generation ?? 0)") { await loadCanvas() }
    }

    private func loadCanvas() async {
        errorMessage = nil
        isEmpty = false
        isUnreadable = false
        switch savedPreview?.drawing(for: excalidrawJSON) {
        case .svg(let data)?:
            svgData = data
            useFallback = false
            isLoading = false
            return
        case .scene?:
            useFallback = true
            isLoading = false
            return
        case nil:
            break
        }
        if let attachment = svgAttachment, let client {
            do {
                let data = try await client.getAttachmentContent(attachment.attachmentId)
                self.svgData = data
                self.useFallback = false
                isLoading = false
                return
            } catch {
                Log.api.error("Failed to load canvas SVG attachment: \(error)")
            }
        }

        if let json = excalidrawJSON, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if NoteEditorSaving.isUsableCanvasJSON(json) {
                useFallback = true
            } else {
                isUnreadable = true
            }
        } else if attachments.isEmpty {
            // Attachments may still be on their way; once they're in, there's simply nothing to show.
            guard attachmentsLoaded else { return }
            isEmpty = true
        } else {
            errorMessage = "No canvas data available."
        }
        isLoading = false
    }
}

// MARK: - Height-reporting JS snippet

private let heightReportJS = """
function reportHeight() {
    var h = document.body.scrollHeight;
    if (h > 0) window.webkit.messageHandlers.heightUpdate.postMessage(String(h));
}
new ResizeObserver(reportHeight).observe(document.body);
reportHeight();
"""

// MARK: - SVG renderer (preferred, fast)

/// Draws an exported SVG picture of a note (a canvas's `canvas-export.svg`, a handwriting note's
/// `handwriting-export.svg`), fitted to the width and darkened in dark mode as Trilium does.
struct CanvasSVGWebView: UIViewRepresentable {
    let svgData: Data
    /// Scales a picture narrower than the screen up to it, to at most this many points. A handwriting note's
    /// picture is a page 600 px wide, which would otherwise sit small on an iPad.
    var fillsWidthUpTo: CGFloat? = nil
    var onHeightChanged: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> WKWebView {
        let uc = WKUserContentController()
        uc.add(context.coordinator, name: "heightUpdate")
        let config = WKWebViewConfiguration()
        config.userContentController = uc
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        // Allow panning once the user pinch-zooms; unzoomed content still fits width via CSS.
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.bounces = false
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        context.coordinator.onHeightChanged = onHeightChanged
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard let svgString = String(data: svgData, encoding: .utf8) else { return }

        context.coordinator.onHeightChanged = onHeightChanged

        if context.coordinator.loadedHash == svgData.hashValue { return }
        context.coordinator.loadedHash = svgData.hashValue

        let widthRule = fillsWidthUpTo.map { "svg { width: 100%; max-width: \(Int($0))px; margin: 0 auto; }" } ?? ""
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5, user-scalable=yes">
        <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            html, body { width: 100%; min-height: 100%; background: transparent; }
            body { padding: 16px; }
            svg { max-width: 100%; height: auto; display: block; }
            \(widthRule)
            @media (prefers-color-scheme: dark) {
                svg { filter: invert(0.88) hue-rotate(180deg); }
            }
        </style>
        </head>
        <body>
        \(svgString)
        <script>\(heightReportJS)</script>
        </body>
        </html>
        """
        context.coordinator.loadedPage = html
        webView.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "heightUpdate")
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var loadedHash: Int?
        var onHeightChanged: ((CGFloat) -> Void)?
        /// The page showing, for loading it again if iOS ends its process (WebKit's own reload brings a page loaded
        /// from a string back blank).
        var loadedPage: String?
        private let processRecovery = WebContentProcessRecovery(label: "Canvas preview")

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            processRecovery.pageProcessEnded { [weak self, weak webView] in
                guard let webView, let page = self?.loadedPage else { return }
                webView.loadHTMLString(page, baseURL: nil)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "heightUpdate",
               let str = message.body as? String,
               let h = Double(str), h > 0 {
                DispatchQueue.main.async {
                    self.onHeightChanged?(CGFloat(h))
                }
            }
        }
    }
}

// MARK: - Excalidraw fallback renderer (uses @excalidraw/utils to generate SVG)

struct ExcalidrawReadOnlyWebView: UIViewRepresentable {
    let json: String
    var onHeightChanged: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> WKWebView {
        let uc = WKUserContentController()
        uc.add(context.coordinator, name: "canvasReady")
        uc.add(context.coordinator, name: "canvasRendered")
        let config = WKWebViewConfiguration()
        config.userContentController = uc
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.bounces = false
        webView.scrollView.backgroundColor = .clear
        context.coordinator.json = json
        context.coordinator.webView = webView
        context.coordinator.onHeightChanged = onHeightChanged

        if let fileURL = Bundle.main.url(forResource: "canvas-viewer", withExtension: "html") {
            webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.json = json
        context.coordinator.onHeightChanged = onHeightChanged
        // Re-paint the Excalidraw scene whenever `json` changes (e.g. pull-to-refresh).
        context.coordinator.renderIfNeeded()
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        let uc = webView.configuration.userContentController
        uc.removeScriptMessageHandler(forName: "canvasReady")
        uc.removeScriptMessageHandler(forName: "canvasRendered")
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    class Coordinator: NSObject, WKScriptMessageHandler {
        var json: String = ""
        weak var webView: WKWebView?
        var onHeightChanged: ((CGFloat) -> Void)?
        private var isReady = false
        private var lastRenderedJSON: String?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "canvasReady":
                isReady = true
                // A fresh page (including one WebKit reloaded after iOS ended its process) has drawn nothing yet.
                lastRenderedJSON = nil
                renderIfNeeded()
            case "canvasRendered":
                if let str = message.body as? String, let h = Double(str), h > 0 {
                    DispatchQueue.main.async {
                        self.onHeightChanged?(CGFloat(h))
                    }
                }
            default:
                break
            }
        }

        func renderIfNeeded() {
            guard isReady, let webView else { return }
            guard json != lastRenderedJSON else { return }
            lastRenderedJSON = json

            let escaped = json
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")

            let js = "window.canvasViewer.loadScene('\(escaped)');"
            webView.evaluateJavaScript(js) { _, error in
                if let error {
                    Log.api.error("Failed to inject Excalidraw scene: \(error)")
                }
            }
        }
    }
}
