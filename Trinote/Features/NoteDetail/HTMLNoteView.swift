import SwiftUI
import UIKit
import WebKit

struct HTMLNoteView: View {
    let html: String
    let baseURL: URL?
    /// Changes only when `html` differs from the last one by checkbox `checked` state alone.
    var checkboxOnlyRevision: Int = 0
    var onNoteLinkTapped: ((String) -> Void)?
    /// A link pointing inside a note (a block, a bookmark or a PDF page). Without this, it opens the note as a whole.
    var onNoteJumpLinkTapped: ((String, NoteJumpTarget) -> Void)?
    /// A to-do item was set to a task state (by a tap, or from the state menu a hold opens). `index` counts
    /// checkboxes in document order, leaving out included-note cards. The page already shows the change.
    var onTaskStateSet: ((_ index: Int, _ stateName: String) -> Void)?
    /// Edit States in the state menu.
    var onEditTaskStates: (() -> Void)?
    /// The state menu opened (a hold on a checkbox), so the reader's own hold gesture can stand down.
    var onTaskStateMenuShown: (() -> Void)?
    /// Reorder a todo-list item among siblings. `beforeIndex` is nil when appending at end of the sibling group.
    var onCheckboxReordered: ((_ fromIndex: Int, _ beforeIndex: Int?) -> Void)?
    var onCollapsibleReordered: ((_ fromIndex: Int, _ beforeChildIndex: Int?) -> Void)?
    var onCollapsibleToggled: ((_ index: Int, _ open: Bool) -> Void)?
    /// Loads preview content for a tapped `api/attachments/{id}/…` link.
    var loadAttachmentPreview: ((String) async -> AttachmentPreviewItem?)?
    /// Serves the `trinote-img://` images in `html`, and the full-resolution bytes the full-screen
    /// viewer shows when one is tapped.
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    /// When set, the web view registers for in-page find (read-only).
    var findControl: FindOnPageControl?
    /// When false, todo checkboxes stay disabled (no toggle/reorder JS).
    var listInteractionEnabled: Bool = true
    /// The to-do task states the page draws and offers, and what a tap sets.
    var taskStates: TaskStateWebConfig = .plain
    /// When false, skip drag-reorder handles even if list interaction is on (Markdown preview).
    var allowListReorder: Bool = true
    /// When false, skip collapsible-section drag handles (Markdown preview / non-text surfaces).
    var allowCollapsibleReorder: Bool = true
    /// Colors that replace the reader's own (e.g. a presentation theme's), whatever the appearance setting.
    var themeOverride: HTMLThemeColors? = nil
    /// Identifies the note (with its server profile) so its laid-out height is remembered and the body opens at
    /// that height next time (see `NoteBodyLayoutCache`). Nil keeps the placeholder height until the page reports.
    var layoutCacheKey: String? = nil
    /// Bumped together with `html` when the page already shows the change (a collection list row opened or closed
    /// in place): the body is taken as the page's without reloading it, like `checkboxOnlyRevision`.
    var inPlaceRevision: Int = 0
    /// A collection list row is opened for the first time: returns the HTML to insert under its title, nil on failure.
    var collectionRowExpand: ((String) async -> String?)? = nil
    /// A collection list row was opened or closed in the page.
    var onCollectionRowToggled: ((_ noteId: String, _ expanded: Bool) -> Void)? = nil
    /// Underline phone numbers, addresses and tracking numbers and make them open the phone, Maps or the carrier's
    /// page, when the reader's setting is on (see `DetectedDataSettings`).
    var detectsData: Bool = false

    /// Height the body starts at until the page reports its own, when no remembered height fits.
    static let placeholderHeight: CGFloat = 200

    /// The page the read-only web view loads for `body`, for tests of what the wrapper injects.
    @MainActor static func pageForTesting(_ body: String) -> String {
        HTMLNoteWebView.wrapHTML(
            body,
            theme: HTMLThemeColors(lightText: "#1c1c1e", darkText: "#aaaaaa", lightLink: "#007aff", darkLink: "#0a84ff")
        )
    }

    /// Height the page last reported; nil until it does.
    @State private var reportedHeight: CGFloat?
    @State private var fullScreenImage: FullScreenImagePayload?
    @State private var attachmentPreview: AttachmentPreviewItem?
    @AppStorage("colorTheme") private var colorTheme: String = ColorTheme.default.rawValue
    @AppStorage("useCustomTextColor") private var useCustomTextColor: Bool = false
    @AppStorage("customLightTextColor") private var customLightTextColor: String = "#1c1c1e"
    @AppStorage("customDarkTextColor") private var customDarkTextColor: String = "#aaaaaa"
    @AppStorage("noteCheckboxReorderEnabled") private var noteCheckboxReorderEnabled: Bool = true
    @AppStorage(DetectedDataSettings.enabledKey) private var detectedDataEnabled: Bool = DetectedDataSettings.enabledDefault
    @AppStorage(DetectedDataSettings.mapsAppKey) private var detectedDataMapsApp: String = DetectedDataSettings.MapsApp.apple.rawValue
    @AppStorage(CodeDisplaySettings.optionsKey) private var codeBlockOptions: String = ""
    @AppStorage(CodeDisplaySettings.lightThemeKey) private var codeThemeLight: String = CodeTheme.defaultLightID
    @AppStorage(CodeDisplaySettings.darkThemeKey) private var codeThemeDark: String = CodeTheme.defaultDarkID
    @Environment(\.colorScheme) private var colorScheme

    private var codeDisplay: CodeDisplayConfig {
        CodeDisplaySettings.config(optionsText: codeBlockOptions, lightTheme: codeThemeLight, darkTheme: codeThemeDark)
    }

    private var dataDetection: DataDetectionConfig? {
        guard detectsData, detectedDataEnabled else { return nil }
        return DataDetectionConfig(mapsApp: DetectedDataSettings.MapsApp(rawValue: detectedDataMapsApp) ?? .apple)
    }

    private var themeColors: HTMLThemeColors {
        if let themeOverride { return themeOverride }
        let theme = ColorTheme(rawValue: colorTheme) ?? .default
        if useCustomTextColor {
            return HTMLThemeColors(
                lightText: customLightTextColor,
                darkText: customDarkTextColor,
                lightLink: theme.lightLinkColor,
                darkLink: theme.darkLinkColor
            )
        } else {
            return HTMLThemeColors(
                lightText: theme.lightTextColor,
                darkText: theme.darkTextColor,
                lightLink: theme.lightLinkColor,
                darkLink: theme.darkLinkColor
            )
        }
    }

    var body: some View {
        HTMLNoteWebView(
            html: html,
            baseURL: baseURL,
            themeColors: themeColors,
            checkboxReorderEnabled: listInteractionEnabled && allowListReorder && noteCheckboxReorderEnabled,
            listInteractionEnabled: listInteractionEnabled,
            taskStates: taskStates,
            checkboxOnlyRevision: checkboxOnlyRevision,
            onNoteLinkTapped: onNoteLinkTapped,
            onNoteJumpLinkTapped: onNoteJumpLinkTapped,
            onTaskStateSet: onTaskStateSet,
            onEditTaskStates: onEditTaskStates,
            onTaskStateMenuShown: onTaskStateMenuShown,
            onCheckboxReordered: onCheckboxReordered,
            onCollapsibleReordered: onCollapsibleReordered,
            onCollapsibleToggled: onCollapsibleToggled,
            collapsibleReorderEnabled: allowCollapsibleReorder,
            collapsibleTogglePersistEnabled: onCollapsibleToggled != nil,
            onAttachmentLinkTapped: { attachmentId in
                guard let loadAttachmentPreview else { return }
                Task { @MainActor in
                    attachmentPreview = await loadAttachmentPreview(attachmentId)
                }
            },
            imageBytes: imageBytes,
            findControl: findControl,
            colorScheme: colorScheme,
            reportedHeight: reportedHeight,
            layoutCacheKey: layoutCacheKey,
            onHeightChanged: { reportedHeight = $0 },
            onImagePreview: { payload in fullScreenImage = payload },
            inPlaceRevision: inPlaceRevision,
            collectionRowExpand: collectionRowExpand,
            onCollectionRowToggled: onCollectionRowToggled,
            dataDetection: dataDetection,
            codeDisplay: codeDisplay
        )
        .fullScreenCover(item: $fullScreenImage) { payload in
            FullScreenImageViewer(image: payload.image, title: payload.title) {
                fullScreenImage = nil
            }
        }
        .fullScreenCover(item: $attachmentPreview) { item in
            AttachmentPreviewView(item: item) {
                attachmentPreview = nil
            }
        }
    }
}

/// Payload delivered by the read-only HTML's image-tap JS handler. Identifiable so it can be
/// the binding for `.fullScreenCover(item:)`, which gives us a fresh sheet per tap.
struct FullScreenImagePayload: Identifiable {
    let id = UUID()
    let image: OriginalImage
    let title: String?
}

struct HTMLThemeColors: Equatable {
    let lightText: String
    let darkText: String
    let lightLink: String
    let darkLink: String
    /// Headings otherwise take the body text color.
    var headingColor: String? = nil
}

/// Trilium 0.107's help pages use the server's static files with relative URLs (`<img src="assets/v0.107.0/help/…">`,
/// served without a login). The read view's base is the server URL without its trailing slash, or the app bundle when
/// Mermaid or math is drawn, which would resolve them in the wrong folder; they're pointed at the server instead.
enum TriliumServerAssetURLs {
    static func resolving(in html: String, serverBase: URL?) -> String {
        guard let serverBase, html.containsASCII("=\"assets/") else { return html }
        var base = serverBase.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        return html
            .replacingOccurrences(of: "src=\"assets/", with: "src=\"\(base)assets/")
            .replacingOccurrences(of: "href=\"assets/", with: "href=\"\(base)assets/")
    }
}

struct HTMLNoteWebView: UIViewRepresentable {
    let html: String
    let baseURL: URL?
    let themeColors: HTMLThemeColors
    let checkboxReorderEnabled: Bool
    let listInteractionEnabled: Bool
    let taskStates: TaskStateWebConfig
    let checkboxOnlyRevision: Int
    var onNoteLinkTapped: ((String) -> Void)?
    var onNoteJumpLinkTapped: ((String, NoteJumpTarget) -> Void)?
    var onTaskStateSet: ((_ index: Int, _ stateName: String) -> Void)?
    var onEditTaskStates: (() -> Void)?
    var onTaskStateMenuShown: (() -> Void)?
    var onCheckboxReordered: ((_ fromIndex: Int, _ beforeIndex: Int?) -> Void)?
    var onCollapsibleReordered: ((_ fromIndex: Int, _ beforeChildIndex: Int?) -> Void)?
    var onCollapsibleToggled: ((_ index: Int, _ open: Bool) -> Void)?
    var collapsibleReorderEnabled: Bool = false
    var collapsibleTogglePersistEnabled: Bool = false
    var onAttachmentLinkTapped: ((String) -> Void)?
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    var findControl: FindOnPageControl?
    var colorScheme: ColorScheme
    var reportedHeight: CGFloat?
    var layoutCacheKey: String?
    var onHeightChanged: ((CGFloat) -> Void)?
    var onImagePreview: ((FullScreenImagePayload) -> Void)?
    var inPlaceRevision: Int = 0
    var collectionRowExpand: ((String) async -> String?)?
    var onCollectionRowToggled: ((_ noteId: String, _ expanded: Bool) -> Void)?
    var dataDetection: DataDetectionConfig? = nil
    var codeDisplay = CodeDisplayConfig()

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onNoteLinkTapped: onNoteLinkTapped,
            onNoteJumpLinkTapped: onNoteJumpLinkTapped,
            onTaskStateSet: onTaskStateSet,
            onEditTaskStates: onEditTaskStates,
            onTaskStateMenuShown: onTaskStateMenuShown,
            onCheckboxReordered: onCheckboxReordered,
            onCollapsibleReordered: onCollapsibleReordered,
            onCollapsibleToggled: onCollapsibleToggled,
            onAttachmentLinkTapped: onAttachmentLinkTapped,
            imageBytes: imageBytes,
            onHeightChanged: onHeightChanged,
            onImagePreview: onImagePreview
        )
    }

    func makeUIView(context: Context) -> ReadOnlyWebViewportContainer {
        let handler = context.coordinator
        let contentController = WKUserContentController()
        contentController.add(handler, name: "heightUpdate")
        contentController.add(handler, name: "noteLink")
        contentController.add(handler, name: "noteJumpLink")
        contentController.add(handler, name: "attachmentLink")
        contentController.add(handler, name: "taskStateSet")
        contentController.add(handler, name: "taskStateMenu")
        contentController.add(handler, name: "checkboxReorder")
        contentController.add(handler, name: "checkboxDragScroll")
        contentController.add(handler, name: "checkboxDragState")
        contentController.add(handler, name: "collapsibleReorder")
        contentController.add(handler, name: "collapsibleToggle")
        contentController.add(handler, name: "debugLog")
        contentController.add(handler, name: "imagePreview")
        contentController.add(handler, name: "collectionRow")
        contentController.add(handler, name: CodeBlockHTML.copyHandlerName)
        contentController.addScriptMessageHandler(
            DetectedDataMessageHandler(), contentWorld: .page, name: DataDetectionHTML.messageHandlerName
        )

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Videos embedded in a note play in the note, not full screen.
        config.allowsInlineMediaPlayback = true
        // Linked mermaid cards embed `mermaid-viewer.html` via a file:// iframe. WKWebView keeps iframe
        // loads and postMessage working between same-origin file:// documents without any KVC toggles,
        // so we don't set `allowFileAccessFromFileURLs` / `allowUniversalAccessFromFileURLs` here —
        // those are private WebKit preferences that can raise `NSUnknownKeyException` on some iOS
        // versions and broke the entire webview creation (taking canvas/mermaid cards down with it).

        // Images arrive as `trinote-img://` references rather than inlined bytes, so the body handed to
        // this web view stays the size of its text no matter how many photos the note holds.
        if let imageBytes {
            let schemeHandler = TriliumImageSchemeHandler(provider: imageBytes)
            config.setURLSchemeHandler(schemeHandler, forURLScheme: TriliumImageScheme.scheme)
            handler.imageSchemeHandler = schemeHandler
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = handler
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        if #available(iOS 16.4, *) {
            webView.isInspectable = false
        }

        handler.webView = webView
        handler.themeColors = themeColors
        handler.baseURL = baseURL
        handler.collapsibleTogglePersistEnabled = collapsibleTogglePersistEnabled
        handler.checkboxReorderEnabled = checkboxReorderEnabled
        handler.collapsibleReorderEnabled = collapsibleReorderEnabled
        handler.listInteractionEnabled = listInteractionEnabled
        handler.taskStates = taskStates
        handler.checkboxOnlyRevision = checkboxOnlyRevision
        handler.inPlaceRevision = inPlaceRevision
        handler.collectionRowExpand = collectionRowExpand
        handler.onCollectionRowToggled = onCollectionRowToggled
        handler.findControl = findControl
        handler.dataDetection = dataDetection
        handler.codeDisplay = codeDisplay
        handler.lastAppliedColorScheme = colorScheme
        webView.applyTrinoteAppearanceMode()
        let wrapped = Self.wrapHTML(
            TriliumServerAssetURLs.resolving(in: html, serverBase: baseURL),
            theme: themeColors,
            checkboxReorderEnabled: checkboxReorderEnabled,
            listInteractionEnabled: listInteractionEnabled,
            taskStates: taskStates,
            collapsibleReorderEnabled: collapsibleReorderEnabled,
            collapsibleTogglePersistEnabled: collapsibleTogglePersistEnabled,
            dataDetection: dataDetection,
            codeDisplay: codeDisplay
        )
        handler.beginPage(wrapped, layoutCacheKey: layoutCacheKey)
        handler.lastSizedReportedHeight = reportedHeight
        webView.loadHTMLString(wrapped, baseURL: Self.effectiveReadOnlyHTMLBaseURL(body: html, canonicalBase: baseURL))
        handler.loadedHTML = html

        let container = ReadOnlyWebViewportContainer(webView: webView)
        handler.viewportContainer = container
        return container
    }

    func updateUIView(_ container: ReadOnlyWebViewportContainer, context: Context) {
        let webView = container.webView
        let coordinator = context.coordinator
        coordinator.findControl = findControl
        coordinator.onNoteLinkTapped = onNoteLinkTapped
        coordinator.onNoteJumpLinkTapped = onNoteJumpLinkTapped
        coordinator.onTaskStateSet = onTaskStateSet
        coordinator.onEditTaskStates = onEditTaskStates
        coordinator.onTaskStateMenuShown = onTaskStateMenuShown
        coordinator.onCheckboxReordered = onCheckboxReordered
        coordinator.onCollapsibleReordered = onCollapsibleReordered
        coordinator.onCollapsibleToggled = onCollapsibleToggled
        coordinator.onAttachmentLinkTapped = onAttachmentLinkTapped
        coordinator.imageBytes = imageBytes
        coordinator.onHeightChanged = onHeightChanged
        coordinator.onImagePreview = onImagePreview
        coordinator.collectionRowExpand = collectionRowExpand
        coordinator.onCollectionRowToggled = onCollectionRowToggled
        if coordinator.lastSizedReportedHeight != reportedHeight {
            coordinator.lastSizedReportedHeight = reportedHeight
            container.invalidateIntrinsicContentSize()
        }
        findControl?.registerHTMLWebView(webView)
        webView.applyTrinoteAppearanceMode()
        let appearanceChanged = coordinator.lastAppliedColorScheme != colorScheme
        if appearanceChanged {
            coordinator.lastAppliedColorScheme = colorScheme
            let isDark = colorScheme == .dark ? "true" : "false"
            webView.evaluateJavaScript(
                "typeof window.trinoteRerenderMermaid === 'function' && window.trinoteRerenderMermaid(\(isDark));"
            )
        } else if coordinator.lastAppliedColorScheme == nil {
            coordinator.lastAppliedColorScheme = colorScheme
        }

        let htmlChanged = html != coordinator.loadedHTML
        let themeChanged = themeColors != coordinator.themeColors
        let reorderChanged = checkboxReorderEnabled != coordinator.checkboxReorderEnabled
            || collapsibleReorderEnabled != coordinator.collapsibleReorderEnabled
        let listInteractionChanged = listInteractionEnabled != coordinator.listInteractionEnabled
        let cycleChanged = taskStates != coordinator.taskStates
        // The themes and options for code matter only to a page that has some.
        let codeDisplayChanged = codeDisplay != coordinator.codeDisplay && CodeBlockHTML.isUsed(in: html)
        let detectionChanged = dataDetection != coordinator.dataDetection || codeDisplayChanged
        guard htmlChanged || themeChanged || reorderChanged || listInteractionChanged || cycleChanged || detectionChanged
        else { return }

        // A collection list row opened or closed in the page: the page already shows `html`, so take it as
        // loaded (theme changes and process recovery then reload the rows as they are) without reloading now.
        if htmlChanged, !themeChanged, !reorderChanged, !listInteractionChanged, !cycleChanged, !detectionChanged,
           inPlaceRevision != coordinator.inPlaceRevision {
            coordinator.loadedHTML = html
            coordinator.inPlaceRevision = inPlaceRevision
            coordinator.checkboxOnlyRevision = checkboxOnlyRevision
            if coordinator.layoutCacheKey != nil {
                let theme = themeColors
                let options = (checkboxReorderEnabled, listInteractionEnabled, taskStates,
                               collapsibleReorderEnabled, collapsibleTogglePersistEnabled, dataDetection, codeDisplay)
                DispatchQueue.main.async { [weak coordinator] in
                    guard let coordinator, coordinator.loadedHTML == html else { return }
                    let page = Self.wrapHTML(
                        html,
                        theme: theme,
                        checkboxReorderEnabled: options.0,
                        listInteractionEnabled: options.1,
                        taskStates: options.2,
                        collapsibleReorderEnabled: options.3,
                        collapsibleTogglePersistEnabled: options.4,
                        dataDetection: options.5,
                        codeDisplay: options.6
                    )
                    coordinator.pageChangedInPlace(page)
                }
            }
            return
        }

        // Checkbox / Markdown task-state taps already update the live DOM in JS. Reloading the whole
        // note would collapse `.frame(height:)` while images decode again. The view model bumps
        // `checkboxOnlyRevision` for those patches so this stays O(1).
        let revisionChanged = checkboxOnlyRevision != coordinator.checkboxOnlyRevision
        if htmlChanged, !themeChanged, !reorderChanged, !listInteractionChanged, !cycleChanged, !detectionChanged, revisionChanged,
           let previous = coordinator.loadedHTML,
           Self.lengthChangeFitsTaskStateChange(previous: previous, incoming: html) {
            coordinator.loadedHTML = html
            coordinator.checkboxOnlyRevision = checkboxOnlyRevision
            if coordinator.layoutCacheKey != nil {
                // The page now matches `html` without reloading; key its remembered height to that, off the toggle's path.
                let theme = themeColors
                let options = (checkboxReorderEnabled, listInteractionEnabled, taskStates,
                               collapsibleReorderEnabled, collapsibleTogglePersistEnabled, dataDetection, codeDisplay)
                DispatchQueue.main.async { [weak coordinator] in
                    guard let coordinator, coordinator.loadedHTML == html else { return }
                    let page = Self.wrapHTML(
                        html,
                        theme: theme,
                        checkboxReorderEnabled: options.0,
                        listInteractionEnabled: options.1,
                        taskStates: options.2,
                        collapsibleReorderEnabled: options.3,
                        collapsibleTogglePersistEnabled: options.4,
                        dataDetection: options.5,
                        codeDisplay: options.6
                    )
                    coordinator.pageChangedInPlace(page)
                }
            }
            return
        }

        coordinator.loadedHTML = html
        coordinator.themeColors = themeColors
        coordinator.baseURL = baseURL
        coordinator.collapsibleTogglePersistEnabled = collapsibleTogglePersistEnabled
        coordinator.checkboxReorderEnabled = checkboxReorderEnabled
        coordinator.collapsibleReorderEnabled = collapsibleReorderEnabled
        coordinator.listInteractionEnabled = listInteractionEnabled
        coordinator.taskStates = taskStates
        coordinator.checkboxOnlyRevision = checkboxOnlyRevision
        coordinator.inPlaceRevision = inPlaceRevision
        coordinator.dataDetection = dataDetection
        let wrapped = Self.wrapHTML(
            TriliumServerAssetURLs.resolving(in: html, serverBase: baseURL),
            theme: themeColors,
            checkboxReorderEnabled: checkboxReorderEnabled,
            listInteractionEnabled: listInteractionEnabled,
            taskStates: taskStates,
            collapsibleReorderEnabled: collapsibleReorderEnabled,
            collapsibleTogglePersistEnabled: collapsibleTogglePersistEnabled,
            dataDetection: dataDetection,
            codeDisplay: codeDisplay
        )
        coordinator.beginPage(wrapped, layoutCacheKey: layoutCacheKey)
        container.invalidateIntrinsicContentSize()
        webView.loadHTMLString(wrapped, baseURL: Self.effectiveReadOnlyHTMLBaseURL(body: html, canonicalBase: baseURL))
    }

    /// The body is as tall as its page: the height the page reported, else the height remembered for this exact
    /// page at this width, else a placeholder until the page reports.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReadOnlyWebViewportContainer, context: Context) -> CGSize? {
        let coordinator = context.coordinator
        let width = proposal.width ?? uiView.bounds.width
        // Only a real layout width says anything about this page (stacks also probe with zero and infinity).
        let isLayoutWidth = proposal.width != nil && width.isFinite && width > 0
        if let reportedHeight, coordinator.hasReportForCurrentPage || coordinator.layoutCacheKey == nil {
            return CGSize(width: width, height: reportedHeight)
        }
        if isLayoutWidth, let key = coordinator.layoutCacheKey, let signature = coordinator.pageSignature,
           let remembered = NoteBodyLayoutCache.height(forKey: key, width: width, signature: signature) {
            coordinator.heightFromCache = remembered
            uiView.hasKnownHeight = true
            return CGSize(width: width, height: remembered)
        }
        if isLayoutWidth {
            coordinator.heightFromCache = nil
            uiView.hasKnownHeight = false
        }
        return CGSize(width: width, height: reportedHeight ?? HTMLNoteView.placeholderHeight)
    }

    static func dismantleUIView(_ container: ReadOnlyWebViewportContainer, coordinator: Coordinator) {
        coordinator.endCheckboxDrag()
        let uc = container.webView.configuration.userContentController
        uc.removeScriptMessageHandler(forName: "heightUpdate")
        uc.removeScriptMessageHandler(forName: "noteLink")
        uc.removeScriptMessageHandler(forName: "noteJumpLink")
        uc.removeScriptMessageHandler(forName: "attachmentLink")
        uc.removeScriptMessageHandler(forName: "taskStateSet")
        uc.removeScriptMessageHandler(forName: "taskStateMenu")
        uc.removeScriptMessageHandler(forName: "checkboxReorder")
        uc.removeScriptMessageHandler(forName: "checkboxDragScroll")
        uc.removeScriptMessageHandler(forName: "checkboxDragState")
        uc.removeScriptMessageHandler(forName: "collapsibleReorder")
        uc.removeScriptMessageHandler(forName: "collapsibleToggle")
        uc.removeScriptMessageHandler(forName: "debugLog")
        uc.removeScriptMessageHandler(forName: "imagePreview")
        uc.removeScriptMessageHandler(forName: "collectionRow")
        uc.removeScriptMessageHandler(forName: CodeBlockHTML.copyHandlerName)
        uc.removeScriptMessageHandler(forName: DataDetectionHTML.messageHandlerName, contentWorld: .page)
    }

    /// Guards the revision signal: setting one item's state changes its `checked` and the `<li>`'s state attribute and
    /// title, a few hundred characters at most, so a bigger jump means something else changed in the same update and
    /// the WebView really does need reloading.
    private static func lengthChangeFitsTaskStateChange(previous: String, incoming: String) -> Bool {
        abs(incoming.utf16.count - previous.utf16.count) <= 400
    }

    static func wrapHTML(
        _ body: String,
        theme: HTMLThemeColors,
        checkboxReorderEnabled: Bool = false,
        listInteractionEnabled: Bool = true,
        taskStates: TaskStateWebConfig = .plain,
        collapsibleReorderEnabled: Bool = false,
        collapsibleTogglePersistEnabled: Bool = false,
        dataDetection: DataDetectionConfig? = nil,
        codeDisplay: CodeDisplayConfig = CodeDisplayConfig()
    ) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>
        :root { color-scheme: light dark; }
        * { -webkit-text-size-adjust: 100%; }
        \(TriliumInlineIconStyles.css(forHTML: body))
        \(CollectionNoteWebStyles.css(forHTML: body))
        \(theme.headingColor.map { "h1, h2, h3, h4, h5, h6 { color: \($0); }" } ?? "")
        body {
            font: -apple-system-body;
            font-size: 18px;
            line-height: 1.6;
            padding: 16px;
            margin: 0;
            word-wrap: break-word;
            overflow-wrap: break-word;
            background: transparent;
            position: relative;
        }
        @media (prefers-color-scheme: dark) {
            :root { --text-color: \(theme.darkText); --code-bg: rgba(255,255,255,0.06); --border: rgba(255,255,255,0.15); --link-preview-accent: \(theme.darkLink); }
            body { color: \(theme.darkText); }
            a { color: \(theme.darkLink); }
            a.reference-link,
            a[href*="api/attachments/"][href*="/open"] {
              color: \(theme.darkLink);
              background: rgba(10, 132, 255, 0.16);
              border-color: rgba(10, 132, 255, 0.28);
            }
            a.reference-link::before,
            a[href*="api/attachments/"][href*="/open"]::before {
              background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='%230a84ff'%3E%3Cpath d='M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6zm-1 2l5 5h-5V4z'/%3E%3C/svg%3E");
            }
            a.reference-link[href^="#root"]:not([href*="viewMode=attachments"]):not([href*="attachmentId="])::before {
              background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='%230a84ff'%3E%3Cpath d='M6 2a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6H6zm7 1.5L18.5 9H13V3.5z'/%3E%3C/svg%3E");
            }
        }
        @media (prefers-color-scheme: light) {
            :root { --text-color: \(theme.lightText); --code-bg: rgba(0,0,0,0.04); --border: rgba(0,0,0,0.12); --link-preview-accent: \(theme.lightLink); }
            body { color: \(theme.lightText); }
            a { color: \(theme.lightLink); }
        }
        /* Trilium reference links — internal note / attachment chips */
        a.reference-link,
        a[href*="api/attachments/"][href*="/open"] {
          text-decoration: none;
          color: \(theme.lightLink);
          background: rgba(0, 122, 255, 0.10);
          border: 1px solid rgba(0, 122, 255, 0.22);
          border-radius: 6px;
          padding: 1px 8px 1px 6px;
          display: inline;
          box-decoration-break: clone;
          -webkit-box-decoration-break: clone;
          cursor: pointer;
          font-weight: 500;
          touch-action: manipulation;
          -webkit-tap-highlight-color: rgba(0, 122, 255, 0.12);
        }
        a.reference-link::before,
        a[href*="api/attachments/"][href*="/open"]::before {
          content: "";
          display: inline-block;
          width: 0.95em;
          height: 0.95em;
          margin-right: 0.35em;
          vertical-align: -0.12em;
          background: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='%23007aff'%3E%3Cpath d='M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6zm-1 2l5 5h-5V4z'/%3E%3C/svg%3E") center / contain no-repeat;
        }
        a.reference-link[href^="#root"]:not([href*="viewMode=attachments"]):not([href*="attachmentId="])::before {
          background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='%23007aff'%3E%3Cpath d='M6 2a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6H6zm7 1.5L18.5 9H13V3.5z'/%3E%3C/svg%3E");
        }
        img { max-width: 100%; height: auto; border-radius: 6px; }
        /* Inline images open a full-screen viewer when tapped; linked image notes navigate.
           Images inside include cards already have `pointer-events: none`, so the cursor /
           tap-highlight here only affects images that are actually tappable. */
        img {
          cursor: zoom-in;
          -webkit-tap-highlight-color: rgba(0, 122, 255, 0.12);
          touch-action: manipulation;
        }
        img[data-trinote-image-note-id] {
          cursor: pointer;
        }
        .trinote-include__img { cursor: default; }
        figure.image { display: block; clear: both; text-align: center; margin: 0.9em auto; max-width: 100%; overflow: hidden; }
        figure.image img { display: block; margin: 0 auto; max-width: 100%; height: auto; border-radius: 6px; }
        figure.image figcaption {
          word-break: break-word;
          color: #8e8e93; background: rgba(128,128,128,0.06);
          font-size: 0.75em; line-height: 1.4; padding: 6px 10px;
        }
        figure.image.image_resized { max-width: 100%; }
        figure.image.image_resized img { width: 100%; }
        figure.image-style-inline { display: inline-block; margin: 0.3em 0.5em; vertical-align: bottom; }
        figure.image-style-align-left { float: left; margin: 0.5em 1.2em 0.5em 0; max-width: 50%; }
        figure.image-style-align-right { float: right; margin: 0.5em 0 0.5em 1.2em; max-width: 50%; }
        figure.image-style-block-align-center,
        figure.image:not([class*="image-style-"]) { display: table; margin-left: auto; margin-right: auto; clear: both; }
        figure.image-style-block-align-left { display: table; margin-left: 0; margin-right: auto; clear: both; }
        figure.image-style-block-align-right { display: table; margin-left: auto; margin-right: 0; clear: both; }
        figure.image-style-side { float: right; margin: 0.5em 0 0.5em 1.2em; max-width: 50%; }
        pre {
          background: var(--code-bg);
          padding: 12px;
          border-radius: 8px;
          font-size: 14px;
          white-space: pre;
          overflow-x: auto;
          overflow-y: visible;
          -webkit-overflow-scrolling: touch;
        }
        code { background: var(--code-bg); padding: 2px 6px; border-radius: 4px; font-size: 14px; }
        pre code { background: none; padding: 0; }
        .table-scroll-wrapper { overflow-x: auto; -webkit-overflow-scrolling: touch; margin: 8px 0; }
        table caption { caption-side: top; text-align: center; font-size: 0.85em; color: var(--text-color); opacity: 0.6; background: rgba(128,128,128,0.06); padding: 6px 10px; border: 1px solid var(--border); border-bottom: none; border-radius: 6px 6px 0 0; }
        figure.table { margin: 8px 0; display: flex; flex-direction: column; width: 100%; }
        figure.table > figcaption { order: -1; text-align: center; font-size: 0.85em; color: var(--text-color); opacity: 0.6; background: rgba(128,128,128,0.06); padding: 6px 10px; border: 1px solid var(--border); border-bottom: none; border-radius: 6px 6px 0 0; }
        table { border-collapse: separate; border-spacing: 0; width: 100%; }
        th, td { border-right: 1px solid var(--border); border-bottom: 1px solid var(--border); padding: 8px; text-align: left; min-width: 30px; word-wrap: break-word; overflow-wrap: break-word; }
        tr:first-child > th, tr:first-child > td { border-top: 1px solid var(--border); }
        th:first-child, td:first-child { border-left: 1px solid var(--border); }
        th { background: var(--code-bg); font-weight: 600; }
        blockquote { border-left: 4px solid var(--border); margin: 8px 0; padding: 4px 16px; opacity: 0.85; }
        /* Trilium's page break: an otherwise empty div, drawn as the dashed line it is in Trilium. */
        div.page-break { clear: both; margin: 14px 0; border-top: 2px dashed var(--border); height: 0; }
        /* TriliumNext: <aside class="admonition note">; legacy Trinote: div[data-callout-type] */
        aside.admonition, .tiptap-callout, div[data-callout-type] {
          margin: 10px 0; border-radius: 10px; padding: 10px 12px 10px 14px; border: 1px solid;
          background: rgba(128,128,128,0.06);
          display: block;
        }
        aside.admonition > *:first-child, .tiptap-callout > *:first-child, div[data-callout-type] > *:first-child { margin-top: 0; }
        aside.admonition > *:last-child, .tiptap-callout > *:last-child, div[data-callout-type] > *:last-child { margin-bottom: 0; }
        aside.admonition.note, .tiptap-callout--note, div[data-callout-type="note"] { border-color: #4a9eff; }
        aside.admonition.note::before, .tiptap-callout--note::before, div[data-callout-type="note"]::before {
          content: \(PageTexts.cssString(PageTexts.callouts["Note"])); display: block; font-weight: 700; font-size: 0.82em; margin-bottom: 6px; color: #4a9eff;
        }
        aside.admonition.tip, .tiptap-callout--tip, div[data-callout-type="tip"] { border-color: #3fb950; }
        aside.admonition.tip::before, .tiptap-callout--tip::before, div[data-callout-type="tip"]::before {
          content: \(PageTexts.cssString(PageTexts.callouts["Tip"])); display: block; font-weight: 700; font-size: 0.82em; margin-bottom: 6px; color: #3fb950;
        }
        aside.admonition.important, .tiptap-callout--important, div[data-callout-type="important"] { border-color: #a371f7; }
        aside.admonition.important::before, .tiptap-callout--important::before, div[data-callout-type="important"]::before {
          content: \(PageTexts.cssString(PageTexts.callouts["Important"])); display: block; font-weight: 700; font-size: 0.82em; margin-bottom: 6px; color: #a371f7;
        }
        aside.admonition.caution, .tiptap-callout--caution, div[data-callout-type="caution"] { border-color: #f85149; }
        aside.admonition.caution::before, .tiptap-callout--caution::before, div[data-callout-type="caution"]::before {
          content: \(PageTexts.cssString(PageTexts.callouts["Caution"])); display: block; font-weight: 700; font-size: 0.82em; margin-bottom: 6px; color: #f85149;
        }
        aside.admonition.warning, .tiptap-callout--warning, div[data-callout-type="warning"] { border-color: #d29922; }
        aside.admonition.warning::before, .tiptap-callout--warning::before, div[data-callout-type="warning"]::before {
          content: \(PageTexts.cssString(PageTexts.callouts["Warning"])); display: block; font-weight: 700; font-size: 0.82em; margin-bottom: 6px; color: #d29922;
        }
        @media (prefers-color-scheme: dark) {
          aside.admonition, .tiptap-callout, div[data-callout-type] { background: rgba(255,255,255,0.05); }
        }
        /* Trilium collapsible blocks */
        details.trilium-collapsible,
        details:has(> summary) {
          position: relative;
          margin: 10px 0;
          border-radius: 10px;
          overflow: hidden;
          background: rgba(128,128,128,0.08);
        }
        details.trilium-collapsible > summary,
        details:has(> summary) > summary {
          list-style: none;
          cursor: pointer;
          font-weight: 500;
          padding: 10px 40px 10px 36px;
          background: rgba(128,128,128,0.12);
          outline: none;
          position: relative;
          min-height: 1.35em;
          -webkit-user-select: none;
          user-select: none;
        }
        details.trilium-collapsible > summary::-webkit-details-marker,
        details:has(> summary) > summary::-webkit-details-marker { display: none; }
        details.trilium-collapsible > summary::marker,
        details:has(> summary) > summary::marker { content: none; display: none; }
        details.trilium-collapsible > summary::before,
        details:has(> summary) > summary::before {
          content: "";
          position: absolute;
          left: 14px;
          top: 50%;
          width: 0;
          height: 0;
          margin-top: -4px;
          border-top: 5px solid transparent;
          border-bottom: 5px solid transparent;
          border-left: 7px solid currentColor;
          opacity: 0.85;
          pointer-events: none;
          transform: rotate(0deg);
          transform-origin: 35% 50%;
          transition: transform 0.15s ease;
        }
        details.trilium-collapsible[open] > summary::before,
        details:has(> summary)[open] > summary::before {
          transform: rotate(90deg);
        }
        details.trilium-collapsible[open] > summary,
        details:has(> summary)[open] > summary {
          border-bottom: 1px solid var(--border);
        }
        details.trilium-collapsible > *:not(summary),
        details:has(> summary) > *:not(summary) {
          margin-left: 12px;
          margin-right: 12px;
        }
        details.trilium-collapsible > *:not(summary):first-of-type,
        details:has(> summary) > *:not(summary):first-of-type { margin-top: 10px; }
        details.trilium-collapsible > *:not(summary):last-child,
        details:has(> summary) > *:not(summary):last-child { margin-bottom: 10px; }
        details.trilium-collapsible + details.trilium-collapsible,
        details:has(> summary) + details:has(> summary) {
          margin-top: 3px;
        }
        .trinote-collapsible-drag-handle {
          position: absolute;
          right: 4px;
          top: 50%;
          transform: translateY(-50%);
          width: 28px;
          height: 28px;
          display: flex;
          align-items: center;
          justify-content: center;
          opacity: 0.45;
          -webkit-user-select: none;
          user-select: none;
          touch-action: none;
          -webkit-touch-callout: none;
          cursor: grab;
          z-index: 3;
        }
        .trinote-collapsible-drag-handle svg { width: 16px; height: 16px; fill: currentColor; }
        .trinote-collapsible-drag-handle:active { opacity: 0.8; }
        details.trinote-collapsible-dragging { opacity: 0.4; }
        .trinote-collapsible-insert-line {
          position: absolute;
          left: 16px;
          right: 16px;
          height: 3px;
          border-radius: 2px;
          background: \(theme.lightLink);
          pointer-events: none;
          z-index: 10000;
          display: none;
          box-shadow: 0 0 0 1px rgba(0,0,0,0.08);
        }
        @media (prefers-color-scheme: dark) {
          .trinote-collapsible-insert-line { background: \(theme.darkLink); box-shadow: 0 0 0 1px rgba(255,255,255,0.12); }
        }
        h1, h2, h3, h4, h5, h6 { margin-top: 1em; margin-bottom: 0.5em; }
        /* Paragraphs + lists: match editor spacing; CKEditor/Trilium often use empty <p> for “double break” between lists */
        p { margin: 0.65em 0; }
        ul, ol {
          padding-left: 24px;
          margin: 0.75em 0;
        }
        li > ul, li > ol {
          margin-top: 0.35em;
          margin-bottom: 0.35em;
        }
        p:empty {
          min-height: 1.5em;
        }
        p:has(> br:only-child) {
          min-height: 1.5em;
        }
        ul.todo-list { list-style: none; padding-left: 0; }
        /* Nested (indented) todo lists must keep their indentation, not collapse flat */
        li ul.todo-list { padding-left: 24px; }
        ul.todo-list li { margin: 4px 0; }
        .todo-list__label { display: flex; align-items: flex-start; gap: 8px; cursor: default; }
        .todo-list__label__description { flex: 1; min-width: 0; transition: opacity 0.15s, text-decoration 0.15s; }
        /* What follows an item's text stands under the text, not under its box. */
        ul.todo-list > li > :is(p, pre, .trinote-code, blockquote, aside, details) { margin-left: 26px; }
        /* Trilium to-do task states: the boxes for every state (TaskStateStyles). */
        \(taskStates.css)
        ul.todo-list li > .todo-list__label input[type="checkbox"] { margin-top: 6px; }
        \(listInteractionEnabled ? """
        /* A hold on a to-do row opens the state menu, so iOS mustn't start a text selection there. */
        ul.todo-list .todo-list__label { -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; cursor: pointer; }
        .trinote-include ul.todo-list .todo-list__label { -webkit-user-select: auto; user-select: auto; cursor: default; }
        .trinote-include .todo-list__label input[type="checkbox"] { pointer-events: none; cursor: default; }
        """ : """
        /* Static preview: no write-back — match include-note disabled look */
        .todo-list__label input[type="checkbox"] { pointer-events: none; opacity: 0.55; cursor: default; }
        """)
        body.trinote-list-reorder ul > li,
        body.trinote-list-reorder ol > li {
          position: relative;
          padding-right: 32px;
        }
        .trinote-todo-drag-handle {
          position: absolute;
          right: 0;
          top: 2px;
          width: 28px;
          height: 28px;
          display: flex;
          align-items: center;
          justify-content: center;
          opacity: 0.38;
          -webkit-user-select: none;
          user-select: none;
          touch-action: none;
          -webkit-touch-callout: none;
          cursor: grab;
          z-index: 2;
        }
        .trinote-todo-drag-handle svg { width: 18px; height: 18px; fill: currentColor; }
        .trinote-todo-drag-handle:active { opacity: 0.7; }
        li.trinote-todo-dragging { opacity: 0.4; }
        .trinote-todo-insert-line {
          position: absolute;
          left: 16px;
          right: 16px;
          height: 3px;
          border-radius: 2px;
          background: \(theme.lightLink);
          pointer-events: none;
          z-index: 10000;
          display: none;
          box-shadow: 0 0 0 1px rgba(0,0,0,0.08);
        }
        @media (prefers-color-scheme: dark) {
          .trinote-todo-insert-line { background: \(theme.darkLink); box-shadow: 0 0 0 1px rgba(255,255,255,0.12); }
        }
        /* Trilium / CKEditor font-size spans */
        .text-tiny { font-size: 0.7em; }
        .text-small { font-size: 0.85em; }
        .text-big { font-size: 1.4em; }
        .text-huge { font-size: 1.8em; }
        hr { border: none; border-top: 1px solid var(--border); margin: 16px 0; clear: both; }
        .math-tex { overflow-x: auto; }
        mark.trinote-find-hit { background-color: rgba(255, 204, 0, 0.45); color: inherit; padding: 0; }
        mark.trinote-find-hit-active { background-color: rgba(255, 149, 0, 0.72); color: inherit; padding: 0; }
        /* Resolved Trilium include-note previews */
        .trinote-include {
          display: block; margin: 12px 0; border-radius: 10px; border: 1px solid var(--border);
          background: rgba(128,128,128,0.08); overflow: hidden;
        }
        .trinote-include * { -webkit-touch-callout: none; }
        .trinote-include__header {
          display: flex; align-items: center; justify-content: space-between; gap: 8px;
          padding: 8px 10px; border-bottom: 1px solid var(--border); font-size: 0.92em; font-weight: 600;
        }
        .trinote-include__title { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
        button.trinote-include__open {
          flex-shrink: 0;
          appearance: none;
          -webkit-appearance: none;
          font: inherit;
          font-weight: 600;
          font-size: 0.88em;
          margin: 0;
          padding: 6px 12px;
          border-radius: 8px;
          border: 1px solid var(--border);
          background: rgba(128,128,128,0.18);
          color: inherit;
          cursor: pointer;
          -webkit-tap-highlight-color: rgba(0, 122, 255, 0.12);
          touch-action: manipulation;
          user-select: none;
          white-space: nowrap;
        }
        button.trinote-include__open:active { opacity: 0.72; }
        @media (prefers-color-scheme: dark) {
          button.trinote-include__open { background: rgba(255,255,255,0.08); }
        }
        .trinote-include__body { padding: 8px 10px 10px; font-size: 0.95em; }
        .trinote-include__body[data-box-size="small"] { max-height: 10em; overflow: hidden; }
        .trinote-include__body[data-box-size="medium"] { max-height: 20em; overflow: auto; -webkit-overflow-scrolling: touch; }
        .trinote-include__body[data-box-size="resizable"] { max-height: var(--trinote-include-height, 20em); overflow: auto; -webkit-overflow-scrolling: touch; }
        .trinote-include[data-box-size="compact"] .trinote-include__header { border-bottom: none; }
        .trinote-include[data-box-size="expandable"] .trinote-include__title::before { content: '\\25B8\\00A0'; }
        .trinote-include[data-box-size="expandable"][data-expanded] .trinote-include__title::before { content: '\\25BE\\00A0'; }
        .trinote-include[data-box-size="expandable"]:not([data-expanded]) .trinote-include__header { border-bottom: none; }
        .trinote-include[data-box-size="expandable"]:not([data-expanded]) .trinote-include__body { display: none; }
        .trinote-include[data-hide-title] .trinote-include__header { border-bottom: none; justify-content: flex-end; padding: 6px 8px 0; }
        .trinote-include[data-hide-title] .trinote-include__title { display: none; }
        .trinote-include[style*="--trinote-include-width"] { width: var(--trinote-include-width); max-width: 100%; margin-left: auto; margin-right: auto; }
        .trinote-include[data-position="left"] { margin-left: 0; margin-right: auto; }
        .trinote-include[data-position="right"] { margin-left: auto; margin-right: 0; }
        .trinote-include[data-position="wrap-left"] { float: left; margin: 4px 14px 8px 0; max-width: 50%; }
        .trinote-include[data-position="wrap-right"] { float: right; margin: 4px 0 8px 14px; max-width: 50%; }
        .trinote-include__caption { padding: 2px 10px 8px; font-size: 0.85em; opacity: 0.72; text-align: center; }
        .trinote-include__broken { opacity: 0.65; font-style: italic; }
        @keyframes trinote-block-flash { 0%, 55% { background-color: rgba(128,128,128,0.3); } 100% { background-color: transparent; } }
        .trinote-block-flash { animation: trinote-block-flash 1.7s ease-out; border-radius: 4px; }
        .trinote-include__inner--text { font-size: 0.95em; }
        .trinote-include__inner--text p:first-child { margin-top: 0; }
        .trinote-include__inner--text p:last-child { margin-bottom: 0; }
        .trinote-include__img {
          max-width: 100%; border-radius: 6px; border: 1px solid var(--border);
          background: rgba(255,255,255,0.02);
          display: block; margin: 0 auto;
          pointer-events: none;
        }
        /* Linked canvas previews (raster/SVG served by Trilium as an <img>): match read-only CanvasNoteView
           (CanvasSVGWebView). Light mode: white export on its own. Dark mode: rgb(28,28,30) pad + invert
           filter so the white "paper" flips dark. Linked mermaid include cards are pre-rendered to inline
           SVG via `MermaidRenderer` (same `mermaid-viewer.html` as `MermaidNoteView`), so no extra pad
           or invert is applied here. */
        section.trinote-include[data-note-type="canvas"] .trinote-include__inner--image,
        section.trinote-include[data-note-type="handwriting"] .trinote-include__inner--image,
        section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--image {
          padding: 0;
          border-radius: 8px;
          background: transparent;
        }
        section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--mermaid {
          padding: 0;
          border-radius: 8px;
          background: transparent;
          /* Wide diagrams scroll horizontally instead of being squashed into the card width. */
          overflow-x: auto;
          -webkit-overflow-scrolling: touch;
        }
        /* mermaid emits `<svg width="100%" style="max-width:<natural>px" viewBox="…">`. Letting `width`
           fall back to `auto` makes WebKit size the SVG to its viewBox-intrinsic width, so wide diagrams
           render at full size and overflow the card horizontally instead of shrinking text/edges. */
        section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--mermaid svg {
          width: auto;
          max-width: none;
          height: auto;
          display: block;
        }
        /* Mermaid `dark` paints pie1 as #1f2020, matching iOS dark backgrounds. */
        @media (prefers-color-scheme: dark) {
          path.pieCircle[fill="#1f2020"],
          path.pieCircle[fill="#1F2020"] { fill: #100A0A !important; }
        }
        @media (prefers-color-scheme: dark) {
          section.trinote-include[data-note-type="canvas"] .trinote-include__inner--image,
          section.trinote-include[data-note-type="handwriting"] .trinote-include__inner--image,
          section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--image {
            background: rgb(28, 28, 30);
            border-radius: 8px;
          }
          section.trinote-include[data-note-type="canvas"] .trinote-include__inner--image img:not(.trinote-svg-own-dark),
          section.trinote-include[data-note-type="canvas"] .trinote-include__inner--image svg,
          section.trinote-include[data-note-type="handwriting"] .trinote-include__inner--image img:not(.trinote-svg-own-dark),
          section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--image img,
          section.trinote-include[data-note-type="mermaid"] .trinote-include__inner--image svg {
            filter: invert(0.88) hue-rotate(180deg);
            background: transparent;
          }
        }
        /* A picture that stays light in a dark theme is dark ink: it needs its light paper. */
        .trinote-include .trinote-include__inner--image img.trinote-svg-light { background: #fff; }
        .trinote-include img, .trinote-include svg { pointer-events: none; }
        .trinote-include__children { margin: 0; padding-left: 1.2em; }
        .text-with-ellipsis a { display: inline-block; max-width: 100%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; vertical-align: bottom; }
        .text-with-ellipsis .tn-icon { margin-inline-end: 4px; }
        .trinote-include__mindmap-root {
          font-weight: 600; padding: 6px 8px; border: 1px solid var(--border); border-radius: 6px;
          background: rgba(128,128,128,0.08); display: inline-block; max-width: 100%;
          word-wrap: break-word; overflow-wrap: break-word;
        }
        .trinote-include__mindmap-children {
          margin: 8px 0 0 0; padding-left: 1.2em;
        }
        .trinote-include__mindmap-children li { margin: 2px 0; }
        .trinote-include__filelink { font-weight: 600; }
        .trinote-include__filemeta { font-size: 0.82em; opacity: 0.7; margin-top: 4px; }
        .trinote-include .todo-list__label input[type="checkbox"]:not([data-trilium-task-state]) { pointer-events: none; opacity: 0.55; }
        .trinote-include .todo-list__label input[type="checkbox"][data-trilium-task-state] { pointer-events: none; }
        /* Inline `<div class="mermaid">` blocks: same horizontal-scroll behavior as linked mermaid cards
           so wide diagrams stay readable instead of being scaled down to the column width. */
        .mermaid { overflow-x: auto; -webkit-overflow-scrolling: touch; }
        .mermaid svg { width: auto; max-width: none; height: auto; display: block; }
        /* KaTeX (Trilium math): inherit body color; display blocks scroll on small widths */
        .trinote-katex-inline { display: inline-block; max-width: 100%; vertical-align: middle; }
        .katex-display.trinote-katex-rendered, .trinote-katex-rendered.katex-display {
          margin: 0.75em 0; overflow-x: auto; -webkit-overflow-scrolling: touch; text-align: center;
        }
        .katex { color: inherit; }
        @media (prefers-color-scheme: dark) {
          .katex { color: var(--text-color); }
        }
        </style>
        \(Self.katexStylesheetLinkIfNeeded(for: body))
        </head>
        <body>
        <script>\(PageTexts.readingScript)</script>
        \(body)
        \(ContentEmbedHTML.readingViewSnippet(forBody: body))
        \(LinkPreviewHTML.readingViewSnippet(forBody: body))
        \(CollectionNoteWebStyles.script(forHTML: body))
        \(TaskStateWebConfig.bundledScript.map { "<script>\n\($0)\ntrinoteTaskStates.configure(\(taskStates.json));\n</script>" } ?? "")
        \(DataDetectionHTML.readingViewSnippet(dataDetection))
        <script>
        window.__trinoteFind = (function() {
            var HIGHLIGHT = 'trinote-find-hit';
            var ACTIVE = 'trinote-find-hit-active';
            var marks = [];
            var activeIdx = -1;
            function clear() {
                document.querySelectorAll('mark.' + HIGHLIGHT).forEach(function(m) {
                    var p = m.parentNode;
                    if (!p) return;
                    while (m.firstChild) p.insertBefore(m.firstChild, m);
                    p.removeChild(m);
                    p.normalize();
                });
                marks = [];
                activeIdx = -1;
            }
            function collectTextNodes(root) {
                var list = [];
                var w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
                    acceptNode: function(node) {
                        if (!node.nodeValue) return NodeFilter.FILTER_REJECT;
                        var el = node.parentElement;
                        if (!el) return NodeFilter.FILTER_REJECT;
                        if (el.closest('script, style')) return NodeFilter.FILTER_REJECT;
                        if (el.closest('mark.' + HIGHLIGHT)) return NodeFilter.FILTER_REJECT;
                        return NodeFilter.FILTER_ACCEPT;
                    }
                });
                var n;
                while (n = w.nextNode()) list.push(n);
                return list;
            }
            // Colouring splits code into pieces, so a match in a code block may run over several text nodes: the
            // block is searched as one text, and the pieces after a match's first are kept with it.
            function search(query) {
                clear();
                if (!query || query.length === 0) return;
                var q = query.toLowerCase();
                var groups = [];
                collectTextNodes(document.body).forEach(function(node) {
                    var code = node.parentElement.closest('.trinote-code pre > code');
                    var last = groups[groups.length - 1];
                    if (code && last && last.code === code) last.nodes.push(node);
                    else groups.push({ code: code, nodes: [node] });
                });
                groups.forEach(function(group) {
                    var lower = group.nodes.map(function(node) { return node.nodeValue; }).join('').toLowerCase();
                    var starts = [];
                    for (var at = lower.indexOf(q); at !== -1; at = lower.indexOf(q, at + q.length)) starts.push(at);
                    if (starts.length === 0) return;
                    var next = 0;
                    var offset = 0;
                    group.nodes.forEach(function(textNode) {
                        var text = textNode.nodeValue;
                        var end = offset + text.length;
                        var frag = null;
                        var pos = offset;
                        while (next < starts.length && starts[next] < end) {
                            var from = Math.max(starts[next], offset);
                            var to = Math.min(starts[next] + q.length, end);
                            if (!frag) frag = document.createDocumentFragment();
                            if (from > pos) frag.appendChild(document.createTextNode(text.substring(pos - offset, from - offset)));
                            var mk = document.createElement('mark');
                            mk.className = HIGHLIGHT;
                            mk.appendChild(document.createTextNode(text.substring(from - offset, to - offset)));
                            frag.appendChild(mk);
                            if (from === starts[next]) {
                                mk._trinotePieces = [mk];
                                marks.push(mk);
                            } else {
                                marks[marks.length - 1]._trinotePieces.push(mk);
                            }
                            pos = to;
                            if (starts[next] + q.length > end) break;
                            next++;
                        }
                        if (frag && textNode.parentNode) {
                            if (pos < end) frag.appendChild(document.createTextNode(text.substring(pos - offset)));
                            textNode.parentNode.replaceChild(frag, textNode);
                        }
                        offset = end;
                    });
                });
                if (marks.length > 0) {
                    activeIdx = 0;
                    setActive(0);
                }
            }
            // Brings the match into view inside wide tables, code blocks and included-note boxes. The page
            // itself isn't scrolled here: Swift centers the match in the note's scroll view.
            function revealInNestedScrollers(el) {
                var node = el.parentElement;
                while (node && node !== document.body && node !== document.documentElement) {
                    var canX = node.scrollWidth > node.clientWidth + 1;
                    var canY = node.scrollHeight > node.clientHeight + 1;
                    if (canX || canY) {
                        var cs = window.getComputedStyle(node);
                        var r = el.getBoundingClientRect();
                        var nr = node.getBoundingClientRect();
                        if (canX && /(auto|scroll|hidden)/.test(cs.overflowX) && (r.left < nr.left || r.right > nr.right)) {
                            node.scrollLeft += (r.left + r.width / 2) - (nr.left + nr.width / 2);
                        }
                        if (canY && /(auto|scroll|hidden)/.test(cs.overflowY) && (r.top < nr.top || r.bottom > nr.bottom)) {
                            node.scrollTop += (r.top + r.height / 2) - (nr.top + nr.height / 2);
                        }
                    }
                    node = node.parentElement;
                }
            }
            function setActive(i) {
                marks.forEach(function(m) { m._trinotePieces.forEach(function(p) { p.classList.remove(ACTIVE); }); });
                if (i < 0 || i >= marks.length) return;
                activeIdx = i;
                marks[i]._trinotePieces.forEach(function(p) { p.classList.add(ACTIVE); });
                try { if (window.TrinoteCode) TrinoteCode.revealFolded(marks[i]); } catch (e) {}
                try { if (window.trinoteContentBlocks) trinoteContentBlocks.revealTab(marks[i]); } catch (e) {}
                try { revealInNestedScrollers(marks[i]); } catch (e) {}
            }
            function next() {
                if (marks.length === 0) return;
                setActive((activeIdx + 1) % marks.length);
            }
            function prev() {
                if (marks.length === 0) return;
                setActive((activeIdx - 1 + marks.length) % marks.length);
            }
            function matchCount() { return marks.length; }
            function active1Based() { return marks.length === 0 ? 0 : activeIdx + 1; }
            function activeRectInViewport() {
                if (activeIdx < 0 || activeIdx >= marks.length) return null;
                var r = marks[activeIdx].getBoundingClientRect();
                return { top: r.top, left: r.left, width: r.width, height: r.height };
            }
            function goToMatch(oneBased) {
                if (marks.length === 0) return;
                var i = (oneBased | 0) - 1;
                if (i < 0) i = 0;
                if (i >= marks.length) i = marks.length - 1;
                setActive(i);
            }
            return { search: search, clear: clear, next: next, prev: prev, matchCount: matchCount, active1Based: active1Based, activeRectInViewport: activeRectInViewport, goToMatch: goToMatch };
        })();
        function reportHeight() {
            const h = Math.ceil(Math.max(
                document.body.scrollHeight,
                document.body.offsetHeight,
                document.documentElement.scrollHeight
            ));
            window.webkit.messageHandlers.heightUpdate.postMessage(h);
        }
        window.addEventListener('load', reportHeight);
        new ResizeObserver(reportHeight).observe(document.body);

        function trinoteSendDebug(msg) {
            try { window.webkit.messageHandlers.debugLog.postMessage(String(msg)); } catch (e) {}
        }
        function trinoteParseHashLink(href) {
            var h = (href || '').trim();
            if (!h) return { noteId: '', viewMode: '', attachmentId: '' };
            if (h.charAt(0) === '#') h = h.slice(1);
            var qIdx = h.indexOf('?');
            var pathPart = qIdx >= 0 ? h.slice(0, qIdx) : h;
            var queryPart = qIdx >= 0 ? h.slice(qIdx + 1) : '';
            var parts = pathPart.replace(/^\\/?/, '').split('/').filter(function(s) { return s.length > 0; });
            var noteId = parts.length ? parts[parts.length - 1] : '';
            if (noteId === 'root') noteId = '';
            var viewMode = '';
            var attachmentId = '';
            var block = '';
            var bookmark = '';
            var page = 0;
            var heading = '';
            if (queryPart) {
                queryPart.split('&').forEach(function(pair) {
                    var eq = pair.indexOf('=');
                    if (eq < 0) return;
                    var k = decodeURIComponent(pair.slice(0, eq));
                    var v = decodeURIComponent(pair.slice(eq + 1));
                    if (k === 'viewMode') viewMode = v;
                    if (k === 'attachmentId') attachmentId = v;
                    if (k === 'block') block = v;
                    if (k === 'bookmark') bookmark = v;
                    if (k === 'page') page = parseInt(v, 10) || 0;
                    if (k === 'heading') heading = v;
                });
            }
            return { noteId: noteId, viewMode: viewMode, attachmentId: attachmentId, block: block, bookmark: bookmark, page: page, heading: heading };
        }
        // Shows a link's target (opening any tab or collapsible around it) and flashes it. Returns where to scroll.
        var trinoteJumpTarget = null;
        function trinoteRevealAndFlash(start, end) {
            if (window.trinoteContentBlocks) trinoteContentBlocks.revealTab(start);
            for (var d = start.closest('details'); d; d = d.parentElement ? d.parentElement.closest('details') : null) {
                if (d.open) continue;
                // Opening it to show a target isn't the reader choosing to, so it's not saved.
                d._trinoteRevealing = true;
                d.open = true;
                (function(el) { setTimeout(function() { el._trinoteRevealing = false; }, 300); })(d);
            }
            var flashed = [start];
            if (end !== start && start.parentNode === end.parentNode) {
                for (var n = start.nextElementSibling; n; n = n.nextElementSibling) {
                    flashed.push(n);
                    if (n === end) break;
                }
            } else if (end !== start) {
                flashed.push(end);
            }
            flashed.forEach(function(el) {
                el.classList.remove('trinote-block-flash');
                void el.offsetWidth;
                el.classList.add('trinote-block-flash');
            });
            trinoteJumpTarget = start;
            return start.getBoundingClientRect().top;
        }
        window.trinoteJumpTargetTop = function() {
            return trinoteJumpTarget ? trinoteJumpTarget.getBoundingClientRect().top : null;
        };
        // Blocks of this note, not of the notes shown in its include cards.
        window.trinoteJumpToBlock = function(value) {
            var ids = String(value).split(':');
            var blocks = Array.from(document.querySelectorAll('[data-trilium-block-id]')).filter(function(b) { return !b.closest('.trinote-include'); });
            var find = function(id) { return blocks.find(function(b) { return b.getAttribute('data-trilium-block-id') === id; }); };
            var first = find(ids[0]);
            var last = ids.length > 1 ? find(ids[1]) : first;
            if (!first) return null;
            if (!last) last = first;
            // Written end first when the range was selected upwards.
            if (first !== last && (first.compareDocumentPosition(last) & Node.DOCUMENT_POSITION_PRECEDING)) {
                var swap = first; first = last; last = swap;
            }
            return trinoteRevealAndFlash(first, last);
        };
        window.trinoteJumpToBookmark = function(name) {
            var target = document.getElementById(name);
            if (!target) {
                var named = document.getElementsByName(name);
                target = named.length ? named[0] : null;
            }
            return target ? trinoteRevealAndFlash(target, target) : null;
        };
        function trinoteAttachmentIdFromApiHref(href) {
            var m = (href || '').match(/api\\/attachments\\/([a-zA-Z0-9_-]+)/i);
            return m ? m[1] : '';
        }
        function trinoteHandleLinkClick(e, anchor) {
            var href = (anchor.getAttribute('href') || '').trim();
            if (!href) return false;
            var apiId = trinoteAttachmentIdFromApiHref(href);
            if (apiId) {
                e.preventDefault();
                window.webkit.messageHandlers.attachmentLink.postMessage(apiId);
                return true;
            }
            if (/^#(?:\\/|root(?:[\\/?]|$))/.test(href)) {
                var parsed = trinoteParseHashLink(href);
                if (parsed.viewMode === 'attachments' && parsed.attachmentId) {
                    e.preventDefault();
                    window.webkit.messageHandlers.attachmentLink.postMessage(parsed.attachmentId);
                    return true;
                }
                if (parsed.noteId) {
                    e.preventDefault();
                    if (parsed.block || parsed.bookmark || parsed.page || parsed.heading) {
                        window.webkit.messageHandlers.noteJumpLink.postMessage({
                            noteId: parsed.noteId, block: parsed.block, bookmark: parsed.bookmark, page: parsed.page, heading: parsed.heading
                        });
                    } else {
                        window.webkit.messageHandlers.noteLink.postMessage(parsed.noteId);
                    }
                    return true;
                }
            }
            return false;
        }
        var trinoteLastIncludeNavMs = 0;
        var trinoteLastIncludeNavId = '';
        function trinoteNavigateInclude(inc, reason) {
            var attachmentId = inc.getAttribute('data-attachment-id') || '';
            var id = attachmentId || inc.getAttribute('data-note-id') || '';
            var now = Date.now();
            if (id && id === trinoteLastIncludeNavId && (now - trinoteLastIncludeNavMs) < 400) return;
            trinoteLastIncludeNavMs = now;
            trinoteLastIncludeNavId = id;
            if (attachmentId) window.webkit.messageHandlers.attachmentLink.postMessage(attachmentId);
            else if (id) window.webkit.messageHandlers.noteLink.postMessage(id);
        }

        function trinoteFindImageNoteTarget(el) {
            // Walk up from the tap target — CKEditor wraps <img> in <figure class="image">, so the
            // actual <img> might be a sibling rather than the ancestor.
            if (!el) return null;
            var cur = el;
            while (cur && cur !== document) {
                if (cur.getAttribute) {
                    var id = cur.getAttribute('data-trinote-image-note-id');
                    if (id) return id;
                }
                if (cur.querySelector) {
                    var inner = cur.querySelector('img[data-trinote-image-note-id]');
                    if (inner) {
                        var innerId = inner.getAttribute('data-trinote-image-note-id');
                        if (innerId) return innerId;
                    }
                }
                cur = cur.parentNode;
            }
            return null;
        }

        document.addEventListener('click', function(e) {
            var inc = e.target.closest('.trinote-include');
            if (inc) {
                // Internal `#/noteId` links anywhere in the card take precedence.
                var a = e.target.closest('a');
                if (a && inc.contains(a)) {
                    if (trinoteHandleLinkClick(e, a)) return;
                }
                // Only the explicit "Open" button opens the linked note (not the title row).
                var openBtn = e.target.closest('button.trinote-include__open');
                if (openBtn && inc.contains(openBtn)) {
                    e.preventDefault();
                    trinoteNavigateInclude(inc, 'open-click');
                    return;
                }
                // An expandable box opens from its title row. The page's ResizeObserver reports the new height.
                if (inc.getAttribute('data-box-size') === 'expandable' && e.target.closest('.trinote-include__header')) {
                    if (inc.hasAttribute('data-expanded')) inc.removeAttribute('data-expanded');
                    else inc.setAttribute('data-expanded', '');
                }
                return;
            }
            var imgTarget = trinoteFindImageNoteTarget(e.target);
            if (imgTarget) {
                e.preventDefault();
                window.webkit.messageHandlers.noteLink.postMessage(imgTarget);
                return;
            }
            var anchor = e.target.closest('a');
            if (anchor) {
                trinoteHandleLinkClick(e, anchor);
            }
        }, true);

        // Direct image listener: some iOS WKWebView tap gestures on <img> don't bubble through
        // figure/anchor wrappers via a synthetic click (only pointer/touch events), so dispatch
        // imageLink navigation on pointerup/touchend too — scoped strictly to images with
        // the data-trinote-image-note-id attribute so we don't hijack other taps.
        (function() {
            var imgs = document.querySelectorAll('img[data-trinote-image-note-id]');
            imgs.forEach(function(img) {
                var startedInside = false;
                img.addEventListener('pointerdown', function() { startedInside = true; }, true);
                img.addEventListener('pointerup', function(e) {
                    if (!startedInside) return;
                    startedInside = false;
                    var id = img.getAttribute('data-trinote-image-note-id') || '';
                    if (!id) return;
                    e.preventDefault();
                    window.webkit.messageHandlers.noteLink.postMessage(id);
                }, true);
                img.addEventListener('click', function(e) {
                    var id = img.getAttribute('data-trinote-image-note-id') || '';
                    if (!id) return;
                    e.preventDefault();
                    window.webkit.messageHandlers.noteLink.postMessage(id);
                }, true);
                img.addEventListener('touchend', function(e) {
                    var id = img.getAttribute('data-trinote-image-note-id') || '';
                    if (!id) return;
                    e.preventDefault();
                    window.webkit.messageHandlers.noteLink.postMessage(id);
                }, { passive: false });
            });
        })();

        // Tap any regular <img> in the note (not a linked image-note, not inside an include card,
        // not wrapped in an anchor) to open it full-screen. Images we serve ourselves are handed to
        // native by reference so it can load the original bytes, and a base64 `data:` URI already is
        // the original bytes; anything else (a same-origin or remote URL) is captured from the rendered
        // element via `canvas.toDataURL`, which yields a PNG of the current frame.
        function trinoteImageIsPreviewable(img) {
            if (!img) return false;
            if (img.hasAttribute('data-trinote-image-note-id')) return false;
            if (img.closest('.trinote-include')) return false;
            if (img.closest('a[href]')) return false;
            return true;
        }
        function trinoteSendImagePreview(img) {
            try {
                var rawSrc = img.getAttribute('src') || '';
                if (rawSrc.lastIndexOf('\(TriliumImageScheme.scheme)://', 0) === 0) {
                    window.webkit.messageHandlers.imagePreview.postMessage({
                        ref: rawSrc,
                        alt: img.getAttribute('alt') || ''
                    });
                    return true;
                }
                var dataComma = rawSrc.indexOf(',');
                if (rawSrc.lastIndexOf('data:image/', 0) === 0 && rawSrc.lastIndexOf(';base64', dataComma) > 0) {
                    window.webkit.messageHandlers.imagePreview.postMessage({
                        dataURL: rawSrc,
                        alt: img.getAttribute('alt') || ''
                    });
                    return true;
                }
                var natW = img.naturalWidth || img.width || 0;
                var natH = img.naturalHeight || img.height || 0;
                if (natW <= 0 || natH <= 0) return false;
                var canvas = document.createElement('canvas');
                canvas.width = natW;
                canvas.height = natH;
                var ctx = canvas.getContext('2d');
                if (!ctx) return false;
                ctx.drawImage(img, 0, 0, natW, natH);
                var dataURL;
                try {
                    dataURL = canvas.toDataURL('image/png');
                } catch (e) {
                    // Cross-origin tainted canvases throw on toDataURL — bail silently.
                    trinoteSendDebug('[IMG] toDataURL failed: ' + (e && e.message || e));
                    return false;
                }
                if (!dataURL || dataURL.indexOf('data:') !== 0) return false;
                window.webkit.messageHandlers.imagePreview.postMessage({
                    dataURL: dataURL,
                    alt: img.getAttribute('alt') || ''
                });
                return true;
            } catch (e) {
                trinoteSendDebug('[IMG] preview send failed: ' + (e && e.message || e));
                return false;
            }
        }
        document.addEventListener('click', function(e) {
            var img = e.target && e.target.tagName === 'IMG' ? e.target : null;
            if (!img) return;
            if (!trinoteImageIsPreviewable(img)) return;
            // The earlier handlers (linked image notes, anchors, includes) already returned
            // early via their own `closest()` filters, so reaching here means a plain image.
            if (trinoteSendImagePreview(img)) {
                e.preventDefault();
                e.stopPropagation();
            }
        }, false);

        // Per–Open-button listeners (pointerup + touchend) for iOS WKWebView when no synthetic click fires.
        (function() {
            var openBtns = document.querySelectorAll('button.trinote-include__open');
            openBtns.forEach(function(btn) {
                var card = btn.closest('.trinote-include');
                var tapStartedInside = false;
                btn.addEventListener('pointerdown', function() {
                    tapStartedInside = true;
                }, true);
                btn.addEventListener('pointerup', function(e) {
                    if (!tapStartedInside) return;
                    tapStartedInside = false;
                    if (!card) return;
                    e.preventDefault();
                    trinoteNavigateInclude(card, 'pointerup');
                }, true);
                btn.addEventListener('touchend', function(e) {
                    if (!card) return;
                    e.preventDefault();
                    trinoteNavigateInclude(card, 'touchend');
                }, { passive: false });
            });
        })();

        // To-do checkboxes: a tap sets the next task state, a hold opens the state menu (+ optional list-item reorder)
        (function() {
            if (!\(listInteractionEnabled ? "true" : "false")) return;
            var reorderEnabled = \(checkboxReorderEnabled ? "true" : "false");
            var TS = window.trinoteTaskStates;
            function siblingLis(li) {
                var parent = li.parentElement;
                if (!parent) return [];
                return Array.prototype.filter.call(parent.children, function(c) {
                    return c.tagName === 'LI';
                });
            }
            function listItemIndex(li) {
                if (!li || li.dataset.liIndex == null) return null;
                return parseInt(li.dataset.liIndex, 10);
            }
            function postDragState(active) {
                try { window.webkit.messageHandlers.checkboxDragState.postMessage({ active: !!active }); } catch (e) {}
            }
            // Send document clientY; Swift converts through the WKWebView into window
            // coordinates. (touch.screenY is unreliable in iOS WKWebView and often tracks
            // document Y, which breaks edge detection once the outer ScrollView moves.)
            function postDragScroll(clientY) {
                try { window.webkit.messageHandlers.checkboxDragScroll.postMessage({ clientY: clientY }); } catch (e) {}
            }
            function postReorder(fromIndex, beforeIndex) {
                try {
                    window.webkit.messageHandlers.checkboxReorder.postMessage({
                        fromIndex: fromIndex,
                        beforeIndex: (beforeIndex == null ? null : beforeIndex)
                    });
                } catch (e) {}
            }

            var insertLine = document.createElement('div');
            insertLine.className = 'trinote-todo-insert-line';
            document.body.appendChild(insertLine);

            var drag = null;

            function hideInsertLine() {
                insertLine.style.display = 'none';
            }
            function showInsertLineAt(y) {
                insertLine.style.display = 'block';
                insertLine.style.top = Math.max(0, y - 1) + 'px';
            }
            function updateInsertTarget(clientY) {
                if (!drag) return;
                var siblings = drag.siblings;
                var beforeLi = null;
                var lineY = null;
                for (var i = 0; i < siblings.length; i++) {
                    var s = siblings[i];
                    if (s === drag.li) continue;
                    var rect = s.getBoundingClientRect();
                    var mid = rect.top + rect.height / 2;
                    if (clientY < mid) {
                        beforeLi = s;
                        lineY = window.scrollY + rect.top;
                        break;
                    }
                }
                if (!beforeLi) {
                    var last = null;
                    for (var j = siblings.length - 1; j >= 0; j--) {
                        if (siblings[j] !== drag.li) { last = siblings[j]; break; }
                    }
                    if (last) {
                        var lastRect = last.getBoundingClientRect();
                        lineY = window.scrollY + lastRect.bottom;
                    } else {
                        var selfRect = drag.li.getBoundingClientRect();
                        lineY = window.scrollY + selfRect.bottom;
                    }
                }
                drag.beforeLi = beforeLi;
                if (lineY != null) showInsertLineAt(lineY);
            }
            function endDrag(commit) {
                if (!drag) return;
                var state = drag;
                drag = null;
                hideInsertLine();
                state.li.classList.remove('trinote-todo-dragging');
                postDragState(false);
                if (state.usePointer) {
                    document.removeEventListener('pointermove', onPointerMove, true);
                    document.removeEventListener('pointerup', onPointerUp, true);
                    document.removeEventListener('pointercancel', onPointerCancel, true);
                } else {
                    document.removeEventListener('touchmove', onTouchMove, { capture: true });
                    document.removeEventListener('touchend', onTouchEnd, { capture: true });
                    document.removeEventListener('touchcancel', onTouchCancel, { capture: true });
                }
                if (!commit) return;

                var beforeIndex = state.beforeLi ? listItemIndex(state.beforeLi) : null;
                // No-op when dropping in the original place.
                var next = state.li.nextElementSibling;
                while (next && next.tagName !== 'LI') next = next.nextElementSibling;
                var alreadyThere = (state.beforeLi == null && next == null)
                    || (state.beforeLi != null && next === state.beforeLi);
                if (alreadyThere) return;
                if (state.beforeLi) state.parent.insertBefore(state.li, state.beforeLi);
                else state.parent.appendChild(state.li);
                postReorder(state.fromIndex, beforeIndex);
                try { if (typeof reportHeight === 'function') reportHeight(); } catch (e2) {}
            }
            function onTouchMove(e) {
                if (!drag) return;
                if (e.cancelable) e.preventDefault();
                var t = e.touches[0];
                if (!t) return;
                updateInsertTarget(t.clientY);
                postDragScroll(t.clientY);
            }
            function onTouchEnd(e) {
                if (!drag) return;
                if (e.cancelable) e.preventDefault();
                endDrag(true);
            }
            function onTouchCancel() { endDrag(false); }
            function onPointerMove(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                if (e.cancelable) e.preventDefault();
                updateInsertTarget(e.clientY);
                postDragScroll(e.clientY);
            }
            function onPointerUp(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                endDrag(true);
            }
            function onPointerCancel(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                endDrag(false);
            }
            function beginDrag(li, fromIndex, pointerId, usePointer) {
                if (drag) return;
                var parent = li.parentElement;
                if (!parent) return;
                var siblings = siblingLis(li);
                if (siblings.length < 2) return;
                drag = {
                    li: li,
                    parent: parent,
                    siblings: siblings,
                    fromIndex: fromIndex,
                    beforeLi: null,
                    pointerId: pointerId,
                    usePointer: !!usePointer
                };
                li.classList.add('trinote-todo-dragging');
                postDragState(true);
                if (usePointer) {
                    document.addEventListener('pointermove', onPointerMove, true);
                    document.addEventListener('pointerup', onPointerUp, true);
                    document.addEventListener('pointercancel', onPointerCancel, true);
                } else {
                    document.addEventListener('touchmove', onTouchMove, { capture: true, passive: false });
                    document.addEventListener('touchend', onTouchEnd, { capture: true, passive: false });
                    document.addEventListener('touchcancel', onTouchCancel, { capture: true });
                }
            }

            var handleSvg = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="9" cy="6" r="1.6"/><circle cx="15" cy="6" r="1.6"/><circle cx="9" cy="12" r="1.6"/><circle cx="15" cy="12" r="1.6"/><circle cx="9" cy="18" r="1.6"/><circle cx="15" cy="18" r="1.6"/></svg>';
            var supportsPointer = typeof window.PointerEvent !== 'undefined';

            const boxes = document.querySelectorAll('input[type="checkbox"]');
            var interactiveBoxes = [];
            function postTaskState(cb, name) {
                try {
                    window.webkit.messageHandlers.taskStateSet.postMessage({
                        index: parseInt(cb.dataset.cbIndex, 10),
                        state: name
                    });
                } catch (err) {}
            }
            function setTaskState(cb, name) {
                if (!TS) return;
                TS.applyToItem(cb.closest('li'), cb, name);
                postTaskState(cb, name);
            }
            // The state menu (native) hands the picked state back here.
            window.trinoteSetTaskStateAt = function(index, name) {
                var cb = interactiveBoxes[index];
                if (cb) setTaskState(cb, name);
            };
            boxes.forEach(function(cb) {
                if (cb.closest('.trinote-include')) {
                    cb.setAttribute('disabled', 'disabled');
                    cb.disabled = true;
                    return;
                }
                cb.removeAttribute('disabled');
                cb.disabled = false;
                cb.dataset.cbIndex = String(interactiveBoxes.length);
                interactiveBoxes.push(cb);
                if (!TS) return;
                var li = cb.closest('li');
                var before = null;
                function tap(state, checked, e) {
                    e.preventDefault();
                    e.stopPropagation();
                    var next = TS.afterTap(state, checked);
                    // WebKit may discard `checked` set in the same turn as preventDefault on the input.
                    if (e.target === cb) requestAnimationFrame(function() { setTaskState(cb, next); });
                    else setTaskState(cb, next);
                }
                // Snapshot before the native toggle flips `checked`.
                cb.addEventListener('pointerdown', function() {
                    before = { state: TS.stateOf(li, cb.checked), checked: cb.checked };
                });
                cb.addEventListener('click', function(e) {
                    var snap = before || { state: TS.stateOf(li, !cb.checked), checked: !cb.checked };
                    before = null;
                    tap(snap.state, snap.checked, e);
                });
                var label = cb.closest('.todo-list__label');
                if (label) {
                    label.addEventListener('click', function(e) {
                        if (e.target === cb) return;
                        if (e.target.closest && e.target.closest('a')) return;
                        tap(TS.stateOf(li, cb.checked), cb.checked, e);
                    });
                }
            });
            if (TS && TS.config().menu) {
                TS.attachHold(document.body, {
                    resolve: function(target) {
                        if (!target || !target.closest) return null;
                        if (target.closest('.trinote-include') || target.closest('a')) return null;
                        var label = target.closest('.todo-list__label');
                        var cb = label && label.querySelector('input[type="checkbox"]');
                        return cb && cb.dataset.cbIndex != null ? cb : null;
                    },
                    onHold: function(cb) {
                        var r = cb.getBoundingClientRect();
                        try {
                            window.webkit.messageHandlers.taskStateMenu.postMessage({
                                index: parseInt(cb.dataset.cbIndex, 10),
                                state: TS.stateOf(cb.closest('li'), cb.checked),
                                x: r.left, y: r.top, width: r.width, height: r.height
                            });
                        } catch (err) {}
                    }
                });
            }

            if (!reorderEnabled) return;
            document.body.classList.add('trinote-list-reorder');

            var allLis = document.querySelectorAll('ul > li, ol > li');
            var liIdx = 0;
            allLis.forEach(function(li) {
                if (li.closest('.trinote-include')) return;
                if (li.querySelector(':scope > .trinote-todo-drag-handle')) return;
                li.dataset.liIndex = String(liIdx);
                var fromIndex = liIdx;
                liIdx += 1;

                var handle = document.createElement('span');
                handle.className = 'trinote-todo-drag-handle';
                handle.setAttribute('role', 'button');
                handle.setAttribute('aria-label', trinoteText('Reorder'));
                handle.innerHTML = handleSvg;
                li.appendChild(handle);

                if (supportsPointer) {
                    handle.addEventListener('pointerdown', function(e) {
                        if (e.button != null && e.button !== 0) return;
                        e.preventDefault();
                        e.stopPropagation();
                        beginDrag(li, fromIndex, e.pointerId, true);
                        updateInsertTarget(e.clientY);
                        postDragScroll(e.clientY);
                    }, true);
                } else {
                    handle.addEventListener('touchstart', function(e) {
                        if (!e.touches || !e.touches[0]) return;
                        e.preventDefault();
                        e.stopPropagation();
                        beginDrag(li, fromIndex, null, false);
                        updateInsertTarget(e.touches[0].clientY);
                        postDragScroll(e.touches[0].clientY);
                    }, { capture: true, passive: false });
                }
            });
        })();

        // Collapsible blocks: persist open state + optional drag-reorder among sibling lines
        (function() {
            var reorderEnabled = \(collapsibleReorderEnabled ? "true" : "false");
            var persistEnabled = \(collapsibleTogglePersistEnabled ? "true" : "false");
            if (!reorderEnabled && !persistEnabled) return;

            function isInclude(el) {
                return !!(el && el.closest && el.closest('.trinote-include'));
            }
            function siblingBlocks(el) {
                var parent = el.parentElement;
                if (!parent) return [];
                return Array.prototype.filter.call(parent.children, function(c) {
                    var t = c.tagName;
                    return t !== 'SUMMARY' && t !== 'SCRIPT' && t !== 'STYLE' && t !== 'LINK' && t !== 'META';
                });
            }
            function detailsIndex(el) {
                if (!el || el.dataset.detailsIndex == null) return null;
                return parseInt(el.dataset.detailsIndex, 10);
            }
            function postDragState(active) {
                try { window.webkit.messageHandlers.checkboxDragState.postMessage({ active: !!active }); } catch (e) {}
            }
            function postDragScroll(clientY) {
                try { window.webkit.messageHandlers.checkboxDragScroll.postMessage({ clientY: clientY }); } catch (e) {}
            }
            function postReorder(fromIndex, beforeChildIndex) {
                try {
                    window.webkit.messageHandlers.collapsibleReorder.postMessage({
                        fromIndex: fromIndex,
                        beforeChildIndex: (beforeChildIndex == null ? null : beforeChildIndex)
                    });
                } catch (e) {}
            }

            var insertLine = document.createElement('div');
            insertLine.className = 'trinote-collapsible-insert-line';
            document.body.appendChild(insertLine);

            var drag = null;
            function hideInsertLine() { insertLine.style.display = 'none'; }
            function showInsertLineAt(y) {
                insertLine.style.display = 'block';
                insertLine.style.top = Math.max(0, y - 1) + 'px';
            }
            function updateInsertTarget(clientY) {
                if (!drag) return;
                var siblings = drag.siblings;
                var beforeEl = null;
                var lineY = null;
                for (var i = 0; i < siblings.length; i++) {
                    var s = siblings[i];
                    if (s === drag.el) continue;
                    var rect = s.getBoundingClientRect();
                    var mid = rect.top + rect.height / 2;
                    if (clientY < mid) {
                        beforeEl = s;
                        lineY = window.scrollY + rect.top;
                        break;
                    }
                }
                if (!beforeEl) {
                    var last = null;
                    for (var j = siblings.length - 1; j >= 0; j--) {
                        if (siblings[j] !== drag.el) { last = siblings[j]; break; }
                    }
                    if (last) {
                        var lastRect = last.getBoundingClientRect();
                        lineY = window.scrollY + lastRect.bottom;
                    } else {
                        var selfRect = drag.el.getBoundingClientRect();
                        lineY = window.scrollY + selfRect.bottom;
                    }
                }
                drag.beforeEl = beforeEl;
                if (lineY != null) showInsertLineAt(lineY);
            }
            function endDrag(commit) {
                if (!drag) return;
                var state = drag;
                drag = null;
                hideInsertLine();
                state.el.classList.remove('trinote-collapsible-dragging');
                state.el._trinoteDragging = false;
                postDragState(false);
                if (state.usePointer) {
                    document.removeEventListener('pointermove', onPointerMove, true);
                    document.removeEventListener('pointerup', onPointerUp, true);
                    document.removeEventListener('pointercancel', onPointerCancel, true);
                } else {
                    document.removeEventListener('touchmove', onTouchMove, { capture: true });
                    document.removeEventListener('touchend', onTouchEnd, { capture: true });
                    document.removeEventListener('touchcancel', onTouchCancel, { capture: true });
                }
                if (!commit) return;
                var beforeChildIndex = state.beforeEl ? state.siblings.indexOf(state.beforeEl) : null;
                var next = state.el.nextElementSibling;
                while (next && (next.tagName === 'SUMMARY' || next.tagName === 'SCRIPT' || next.tagName === 'STYLE')) {
                    next = next.nextElementSibling;
                }
                var alreadyThere = (state.beforeEl == null && next == null)
                    || (state.beforeEl != null && next === state.beforeEl);
                if (alreadyThere) return;
                if (state.beforeEl) state.parent.insertBefore(state.el, state.beforeEl);
                else state.parent.appendChild(state.el);
                postReorder(state.fromIndex, beforeChildIndex);
                try { if (typeof reportHeight === 'function') reportHeight(); } catch (e2) {}
            }
            function onTouchMove(e) {
                if (!drag) return;
                if (e.cancelable) e.preventDefault();
                var t = e.touches[0];
                if (!t) return;
                updateInsertTarget(t.clientY);
                postDragScroll(t.clientY);
            }
            function onTouchEnd(e) {
                if (!drag) return;
                if (e.cancelable) e.preventDefault();
                endDrag(true);
            }
            function onTouchCancel() { endDrag(false); }
            function onPointerMove(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                if (e.cancelable) e.preventDefault();
                updateInsertTarget(e.clientY);
                postDragScroll(e.clientY);
            }
            function onPointerUp(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                endDrag(true);
            }
            function onPointerCancel(e) {
                if (!drag || drag.pointerId != null && e.pointerId !== drag.pointerId) return;
                endDrag(false);
            }
            function beginDrag(el, fromIndex, pointerId, usePointer) {
                if (drag) return;
                var parent = el.parentElement;
                if (!parent) return;
                var siblings = siblingBlocks(el);
                if (siblings.length < 2) return;
                drag = {
                    el: el,
                    parent: parent,
                    siblings: siblings,
                    fromIndex: fromIndex,
                    beforeEl: null,
                    pointerId: pointerId,
                    usePointer: !!usePointer
                };
                el.classList.add('trinote-collapsible-dragging');
                el._trinoteDragging = true;
                postDragState(true);
                if (usePointer) {
                    document.addEventListener('pointermove', onPointerMove, true);
                    document.addEventListener('pointerup', onPointerUp, true);
                    document.addEventListener('pointercancel', onPointerCancel, true);
                } else {
                    document.addEventListener('touchmove', onTouchMove, { capture: true, passive: false });
                    document.addEventListener('touchend', onTouchEnd, { capture: true, passive: false });
                    document.addEventListener('touchcancel', onTouchCancel, { capture: true });
                }
            }

            var handleSvg = '<svg viewBox="0 0 24 24" aria-hidden="true">'
                + '<path d="M12 3.2L7.8 8h8.4L12 3.2z"/>'
                + '<circle cx="7.5" cy="10.5" r="1.15"/><circle cx="12" cy="10.5" r="1.15"/><circle cx="16.5" cy="10.5" r="1.15"/>'
                + '<circle cx="7.5" cy="13.5" r="1.15"/><circle cx="12" cy="13.5" r="1.15"/><circle cx="16.5" cy="13.5" r="1.15"/>'
                + '<path d="M12 20.8L16.2 16H7.8L12 20.8z"/>'
                + '</svg>';
            var supportsPointer = typeof window.PointerEvent !== 'undefined';

            var all = document.querySelectorAll('details');
            var idx = 0;
            all.forEach(function(d) {
                if (isInclude(d)) return;
                d.classList.add('trilium-collapsible');
                d.dataset.detailsIndex = String(idx);
                var fromIndex = idx;
                idx += 1;

                if (persistEnabled) {
                    d.addEventListener('toggle', function() {
                        if (d._trinoteDragging || d._trinoteRevealing) return;
                        try {
                            window.webkit.messageHandlers.collapsibleToggle.postMessage({
                                index: fromIndex,
                                open: !!d.open
                            });
                        } catch (err) {}
                    });
                }

                if (!reorderEnabled) return;
                var summary = d.querySelector(':scope > summary');
                if (!summary) return;
                if (summary.querySelector(':scope > .trinote-collapsible-drag-handle')) return;
                var handle = document.createElement('span');
                handle.className = 'trinote-collapsible-drag-handle';
                handle.setAttribute('role', 'button');
                handle.setAttribute('aria-label', trinoteText('Reorder Collapsible Block'));
                handle.innerHTML = handleSvg;
                summary.appendChild(handle);

                if (supportsPointer) {
                    handle.addEventListener('pointerdown', function(e) {
                        if (e.button != null && e.button !== 0) return;
                        e.preventDefault();
                        e.stopPropagation();
                        beginDrag(d, fromIndex, e.pointerId, true);
                        updateInsertTarget(e.clientY);
                        postDragScroll(e.clientY);
                    }, true);
                } else {
                    handle.addEventListener('touchstart', function(e) {
                        if (!e.touches || !e.touches[0]) return;
                        e.preventDefault();
                        e.stopPropagation();
                        beginDrag(d, fromIndex, null, false);
                        updateInsertTarget(e.touches[0].clientY);
                        postDragScroll(e.touches[0].clientY);
                    }, { capture: true, passive: false });
                }
                handle.addEventListener('click', function(e) {
                    e.preventDefault();
                    e.stopPropagation();
                }, true);
            });
        })();

        // Wrap tables in a horizontally-scrollable container.
        // If a table is inside <figure class="table">, wrap the whole figure.
        (function() {
            document.querySelectorAll('table').forEach(function(tbl) {
                var target = tbl;
                if (tbl.parentElement && tbl.parentElement.tagName === 'FIGURE' && tbl.parentElement.classList.contains('table')) {
                    target = tbl.parentElement;
                }
                if (target.parentElement && target.parentElement.classList.contains('table-scroll-wrapper')) return;
                var wrapper = document.createElement('div');
                wrapper.className = 'table-scroll-wrapper';
                target.parentNode.insertBefore(wrapper, target);
                wrapper.appendChild(target);
            });
            reportHeight();
        })();
        </script>
        \(CodeBlockHTML.readingViewSnippet(body: body, config: codeDisplay))
        \(Self.katexSnippetIfNeeded(for: body))
        \(Self.mermaidSnippetIfNeeded(for: body))
        </body>
        </html>
        """
    }

    /// True when the note HTML contains a Trilium/CKEditor mermaid block (`class="mermaid"` / `class='mermaid'`).
    /// Linked mermaid include cards use pre-rendered inline SVG (`trinote-include__inner--mermaid`) and do
    /// **not** match this — they must not force the bundle `baseURL` or load `vendor/mermaid.min.js`.
    private static func htmlContainsInlineMermaidBlocks(_ html: String) -> Bool {
        // The regex scans the whole body, which is several megabytes once image data URIs are inlined.
        guard html.containsASCIICaseInsensitive("mermaid") else { return false }
        // Trilium stores diagrams in a note as code blocks; `content-blocks.js` turns them into `.mermaid` divs.
        if html.containsASCIICaseInsensitive("language-mermaid") { return true }
        guard let regex = try? NSRegularExpression(pattern: #"(?i)class\s*=\s*["']mermaid["']"#, options: []) else {
            return false
        }
        let range = NSRange(location: 0, length: (html as NSString).length)
        return regex.firstMatch(in: html, options: [], range: range) != nil
    }

    /// Loads bundled `vendor/mermaid.min.js` when the body has inline `<div class="mermaid">` blocks only.
    /// Linked mermaid notes are pre-rendered in `MermaidRenderer` / `mermaid-viewer.html` before load.
    private static func mermaidSnippetIfNeeded(for body: String) -> String {
        guard htmlContainsInlineMermaidBlocks(body) else { return "" }
        return #"""
        <script src="vendor/mermaid.min.js"></script>
        <script>
        (function() {
          function trinoteSendDebug(msg) {
            try { window.webkit.messageHandlers.debugLog.postMessage(String(msg)); } catch (e) {}
          }
          // Strip `width="100%"` / inline `max-width` from mermaid SVG output so wide diagrams render at
          // viewBox-intrinsic width and the `.mermaid` container's `overflow-x: auto` provides horizontal
          // scroll. WebKit treats the `width` presentation attribute as authoritative over CSS `width: auto`.
          function trinoteFixMermaidSvgWidth(svg) {
            if (typeof svg !== 'string' || svg.length === 0) return svg;
            var out = svg;
            out = out.replace(/(<svg\b[^>]*?)\swidth\s*=\s*(["'])[^"']*\2/i, '$1');
            out = out.replace(/(<svg\b[^>]*?)\sheight\s*=\s*(["'])[^"']*\2/i, '$1');
            out = out.replace(/(<svg\b[^>]*?\sstyle\s*=\s*)(["'])([^"']*)\2/i, function(_m, pre, q, css) {
              var cleaned = css
                .replace(/(?:^|;)\s*max-width\s*:[^;]*/gi, '')
                .replace(/(?:^|;)\s*min-width\s*:[^;]*/gi, '')
                .replace(/(?:^|;)\s*width\s*:[^;]*/gi, '')
                .replace(/(?:^|;)\s*height\s*:[^;]*/gi, '')
                .replace(/^\s*;+\s*/, '')
                .replace(/\s*;+\s*$/, '')
                .trim();
              return pre + q + cleaned + q;
            });
            return out;
          }
          function renderAllMermaid(isDarkOverride) {
            try {
              if (!window.mermaid) return;
              var isDark = (typeof isDarkOverride === 'boolean')
                ? isDarkOverride
                : window.matchMedia('(prefers-color-scheme: dark)').matches;
              mermaid.initialize({
                startOnLoad: false,
                // Mermaid 12 defaults to the ELK layout and the `neo` look; pin the pre-12 ones as Trilium
                // v0.106 does, so stored diagrams keep their layout. Front matter still overrides either.
                layout: 'dagre',
                look: 'classic',
                securityLevel: 'strict',
                theme: isDark ? 'dark' : 'default',
                fontFamily: '-apple-system, system-ui, sans-serif',
                themeVariables: isDark ? {
                  pie1: '#100A0A',
                  pie2: '#3D1931',
                  pie3: '#3C4548',
                  pie4: '#1A1214',
                  pie5: '#2A2428',
                  pie6: '#4A2038',
                  pie7: '#243038',
                  pie8: '#2C1818',
                  pie9: '#352030',
                  pie10: '#1C2428',
                  pie11: '#3A2830',
                  pie12: '#2C2C30',
                  pieStrokeColor: '#000000',
                  pieOuterStrokeColor: '#000000',
                  pieOpacity: '1'
                } : undefined
              });
              var nodes = document.querySelectorAll('.mermaid:not([data-trinote-mermaid-rendered])');
              nodes.forEach(function(node, idx) {
                var source = node.getAttribute('data-trinote-mermaid-source') || node.textContent || '';
                node.setAttribute('data-trinote-mermaid-source', source);
                node.setAttribute('data-trinote-mermaid-rendered', '1');
                var id = 'trinote-mmd-' + idx + '-' + Math.random().toString(36).slice(2, 8);
                function applyResult(svgString) {
                  node.innerHTML = trinoteFixMermaidSvgWidth(svgString);
                }
                try {
                  var out = mermaid.render(id, source);
                  if (out && typeof out.then === 'function') {
                    out.then(function(r) { applyResult((r && r.svg) ? r.svg : String(r)); })
                       .catch(function(err) {
                         trinoteSendDebug('[MMD-INLINE] render reject #' + idx + ' err=' + (err && err.message || err));
                       });
                  } else if (out && out.svg) {
                    applyResult(out.svg);
                  } else if (typeof out === 'string') {
                    applyResult(out);
                  }
                } catch (e) {
                  trinoteSendDebug('[MMD-INLINE] render throw #' + idx + ' err=' + (e && e.message || e));
                }
              });
            } catch (e) {
              trinoteSendDebug('[MMD-INLINE] renderAllMermaid throw err=' + (e && e.message || e));
            }
          }
          window.trinoteRerenderMermaid = function(isDark) {
            document.querySelectorAll('.mermaid[data-trinote-mermaid-source]').forEach(function(node) {
              node.removeAttribute('data-trinote-mermaid-rendered');
              node.textContent = node.getAttribute('data-trinote-mermaid-source') || '';
            });
            renderAllMermaid(isDark);
          };
          try {
            var mql = window.matchMedia('(prefers-color-scheme: dark)');
            var onScheme = function(e) {
              var isDark = e && typeof e.matches === 'boolean' ? e.matches : undefined;
              window.trinoteRerenderMermaid(isDark);
            };
            if (mql.addEventListener) mql.addEventListener('change', onScheme);
            else if (mql.addListener) mql.addListener(onScheme);
          } catch (e) {}
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', renderAllMermaid);
          else renderAllMermaid();
        })();
        </script>
        """#
    }

    /// Use the app bundle as the document base when bundled `vendor/…` scripts are referenced (code, Mermaid, KaTeX) so
    /// WKWebView resolves `vendor/*.js` from the app bundle instead of the note’s canonical base URL.
    private static func effectiveReadOnlyHTMLBaseURL(body: String, canonicalBase: URL?) -> URL? {
        guard readOnlyHTMLNeedsBundleBaseURL(body: body) else { return canonicalBase }
        return Bundle.main.bundleURL
    }

    /// True when the wrapper will inject `vendor/code-view.js`, `vendor/mermaid.min.js` or `vendor/katex/…` for this body.
    ///
    /// Asks the body rather than the wrapped document: the two are equivalent (only a note body carries
    /// `class="mermaid"` or math markup — the wrapper's own `.mermaid` / `.math-tex` CSS rules don't match
    /// either detector), but the body lets those detectors bail on a cheap byte probe instead of running a
    /// regex over the whole document.
    private static func readOnlyHTMLNeedsBundleBaseURL(body: String) -> Bool {
        if CodeBlockHTML.isUsed(in: body) { return true }
        if htmlContainsInlineMermaidBlocks(body),
           Bundle.main.url(forResource: "mermaid.min", withExtension: "js", subdirectory: "vendor") != nil {
            return true
        }
        if TriliumMathHTMLSupport.bodyContainsTriliumMathMarkers(body),
           TriliumMathHTMLSupport.katexJavaScriptIsBundled() {
            return true
        }
        return false
    }

    private static func katexStylesheetLinkIfNeeded(for body: String) -> String {
        guard TriliumMathHTMLSupport.bodyContainsTriliumMathMarkers(body),
              TriliumMathHTMLSupport.katexJavaScriptIsBundled() else { return "" }
        return #"<link rel="stylesheet" href="vendor/katex/katex.min.css">"#
    }

    /// KaTeX JS + in-place render for `<script type="math/tex">` and `span.math-tex` (ckeditor5-math shapes).
    private static func katexSnippetIfNeeded(for body: String) -> String {
        guard TriliumMathHTMLSupport.bodyContainsTriliumMathMarkers(body),
              TriliumMathHTMLSupport.katexJavaScriptIsBundled() else { return "" }
        return #"""
        <script src="vendor/katex/katex.min.js"></script>
        <script>
        (function() {
          function trinoteRenderTriliumMath() {
            if (!window.katex) return;
            function renderToHTML(tex, displayMode) {
              try {
                return katex.renderToString(tex, { displayMode: displayMode, throwOnError: false });
              } catch (e) {
                return null;
              }
            }
            document.querySelectorAll('script[type^="math/tex"]').forEach(function(sc) {
              var type = sc.getAttribute('type') || '';
              var display = /mode\s*=\s*display/i.test(type);
              var tex = (sc.textContent || '').trim();
              if (!tex) {
                if (sc.parentNode) sc.parentNode.removeChild(sc);
                return;
              }
              var html = renderToHTML(tex, display);
              var host = document.createElement('span');
              host.className = display ? 'katex-display trinote-katex-rendered' : 'trinote-katex-inline trinote-katex-rendered';
              if (html != null) host.innerHTML = html;
              else host.textContent = tex;
              sc.parentNode.replaceChild(host, sc);
            });
            document.querySelectorAll('span.math-tex').forEach(function(sp) {
              var raw = (sp.textContent || '').trim();
              if (!raw) return;
              var display = false;
              var tex = raw;
              if (raw.length >= 4 && raw.charCodeAt(0) === 92 && raw.charAt(1) === '[' &&
                  raw.charCodeAt(raw.length - 2) === 92 && raw.charAt(raw.length - 1) === ']') {
                display = true;
                tex = raw.slice(2, -2).trim();
              } else if (raw.length >= 4 && raw.charCodeAt(0) === 92 && raw.charAt(1) === '(' &&
                  raw.charCodeAt(raw.length - 2) === 92 && raw.charAt(raw.length - 1) === ')') {
                tex = raw.slice(2, -2).trim();
              } else if (raw.length >= 4 && raw.indexOf('$$') === 0 && raw.lastIndexOf('$$') === raw.length - 2) {
                display = true;
                tex = raw.slice(2, -2).trim();
              } else if (raw.length >= 2 && raw.charAt(0) === '$' && raw.charAt(raw.length - 1) === '$' && raw.indexOf('$$') !== 0) {
                tex = raw.slice(1, -1).trim();
              }
              if (!tex) return;
              var html = renderToHTML(tex, display);
              var host = document.createElement('span');
              host.className = display ? 'katex-display trinote-katex-rendered' : 'trinote-katex-inline trinote-katex-rendered';
              if (html != null) host.innerHTML = html;
              else host.textContent = tex;
              sp.parentNode.replaceChild(host, sp);
            });
            try { if (typeof reportHeight === 'function') reportHeight(); } catch (e0) {}
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', trinoteRenderTriliumMath);
          else trinoteRenderTriliumMath();
        })();
        </script>
        """#
    }

    /// Trilium internal links use `#/<id>` or `#root/…/<id>`; the note id is always the last path segment.
    private static func noteIdFromTriliumHashLink(url: URL) -> String? {
        TriliumHashLinkNavigation.parse(url: url)?.noteId
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        weak var viewportContainer: ReadOnlyWebViewportContainer?
        var loadedHTML: String?
        /// The page's canonical base URL and the last wrap option not kept elsewhere: what reloading the page after its
        /// process ended needs, along with `loadedHTML` and the options below.
        var baseURL: URL?
        var collapsibleTogglePersistEnabled = false
        private let processRecovery = WebContentProcessRecovery(label: "Read-only note")
        var themeColors: HTMLThemeColors?
        var checkboxReorderEnabled: Bool = false
        var collapsibleReorderEnabled: Bool = false
        var listInteractionEnabled: Bool = true
        var taskStates: TaskStateWebConfig = .plain
        var checkboxOnlyRevision: Int = 0
        var inPlaceRevision: Int = 0
        var collectionRowExpand: ((String) async -> String?)?
        var onCollectionRowToggled: ((_ noteId: String, _ expanded: Bool) -> Void)?
        weak var findControl: FindOnPageControl?
        var dataDetection: DataDetectionConfig?
        var codeDisplay = CodeDisplayConfig()
        var lastAppliedColorScheme: ColorScheme?
        var onNoteLinkTapped: ((String) -> Void)?
        var onNoteJumpLinkTapped: ((String, NoteJumpTarget) -> Void)?
        var onTaskStateSet: ((_ index: Int, _ stateName: String) -> Void)?
        var onEditTaskStates: (() -> Void)?
        var onTaskStateMenuShown: (() -> Void)?
        var onCheckboxReordered: ((_ fromIndex: Int, _ beforeIndex: Int?) -> Void)?
        var onCollapsibleReordered: ((_ fromIndex: Int, _ beforeChildIndex: Int?) -> Void)?
        var onCollapsibleToggled: ((_ index: Int, _ open: Bool) -> Void)?
        var onAttachmentLinkTapped: ((String) -> Void)?
        var imageBytes: TriliumImageSchemeHandler.ByteProvider?
        /// Held so the handler outlives the configuration that registered it.
        var imageSchemeHandler: TriliumImageSchemeHandler?
        var onHeightChanged: ((CGFloat) -> Void)?
        var onImagePreview: ((FullScreenImagePayload) -> Void)?

        // MARK: Remembered height (`NoteBodyLayoutCache`)

        var layoutCacheKey: String?
        /// `NoteBodyLayoutCache.signature(ofPage:…)` of the page showing; nil without a `layoutCacheKey`.
        var pageSignature: UInt64?
        /// The page's `load` has finished (images in), so the height it reports is the one worth remembering.
        var pageLoaded = false
        /// The remembered height the current page opened at, while it applies.
        var heightFromCache: CGFloat?
        /// The page showing has reported a height (heights from the previous page don't count).
        var hasReportForCurrentPage = false
        var lastReportedHeight: CGFloat?
        var lastSizedReportedHeight: CGFloat?

        func beginPage(_ page: String, layoutCacheKey: String?) {
            self.layoutCacheKey = layoutCacheKey
            pageSignature = layoutCacheKey == nil ? nil : Self.signature(ofPage: page)
            pageLoaded = false
            heightFromCache = nil
            hasReportForCurrentPage = false
            viewportContainer?.hasKnownHeight = false
        }

        /// A checkbox toggle patched the page in place: the same height now belongs to the updated page.
        func pageChangedInPlace(_ page: String) {
            guard layoutCacheKey != nil else { return }
            pageSignature = Self.signature(ofPage: page)
            if pageLoaded, let lastReportedHeight { rememberHeight(lastReportedHeight) }
        }

        private func rememberHeight(_ height: CGFloat) {
            guard let key = layoutCacheKey, let pageSignature,
                  let width = viewportContainer?.bounds.width, width > 0 else { return }
            NoteBodyLayoutCache.store(height: height, forKey: key, width: width, signature: pageSignature)
        }

        private static func signature(ofPage page: String) -> UInt64 {
            NoteBodyLayoutCache.signature(
                ofPage: page,
                contentSizeCategory: UIApplication.shared.preferredContentSizeCategory.rawValue
            )
        }

        private weak var enclosingScrollView: UIScrollView?
        private var enclosingScrollWasEnabled: Bool?
        private var dragScrollDisplayLink: CADisplayLink?
        /// Finger Y in window coordinates (not document / screenY).
        private var dragScrollWindowY: CGFloat?
        /// -1 scroll up, 0 idle, +1 scroll down. Kept sticky with hysteresis so edge
        /// autoscroll does not chatter or reverse from tiny coordinate jitter.
        private var dragScrollDirection: Int = 0

        private static let dragScrollEdgeBand: CGFloat = 72
        private static let dragScrollExitSlop: CGFloat = 36
        private static let dragScrollMaxStep: CGFloat = 16

        init(
            onNoteLinkTapped: ((String) -> Void)?,
            onNoteJumpLinkTapped: ((String, NoteJumpTarget) -> Void)?,
            onTaskStateSet: ((_ index: Int, _ stateName: String) -> Void)?,
            onEditTaskStates: (() -> Void)?,
            onTaskStateMenuShown: (() -> Void)?,
            onCheckboxReordered: ((_ fromIndex: Int, _ beforeIndex: Int?) -> Void)?,
            onCollapsibleReordered: ((_ fromIndex: Int, _ beforeChildIndex: Int?) -> Void)?,
            onCollapsibleToggled: ((_ index: Int, _ open: Bool) -> Void)?,
            onAttachmentLinkTapped: ((String) -> Void)?,
            imageBytes: TriliumImageSchemeHandler.ByteProvider?,
            onHeightChanged: ((CGFloat) -> Void)?,
            onImagePreview: ((FullScreenImagePayload) -> Void)?
        ) {
            self.onNoteLinkTapped = onNoteLinkTapped
            self.onNoteJumpLinkTapped = onNoteJumpLinkTapped
            self.onTaskStateSet = onTaskStateSet
            self.onEditTaskStates = onEditTaskStates
            self.onTaskStateMenuShown = onTaskStateMenuShown
            self.onCheckboxReordered = onCheckboxReordered
            self.onCollapsibleReordered = onCollapsibleReordered
            self.onCollapsibleToggled = onCollapsibleToggled
            self.onAttachmentLinkTapped = onAttachmentLinkTapped
            self.imageBytes = imageBytes
            self.onHeightChanged = onHeightChanged
            self.onImagePreview = onImagePreview
        }

        /// The state menu a held checkbox opens, as a popover at the box (`rect` is in the page's viewport, which is
        /// the web view's own bounds). The picked state goes back through the page, which posts `taskStateSet`.
        private func showTaskStateMenu(index: Int, current: String, rect: CGRect, in webView: WKWebView) {
            let states = taskStates.menuStates
            guard !states.isEmpty else { return }
            onTaskStateMenuShown?()
            TaskStateMenuPresenter.present(
                states: states,
                current: current,
                from: webView,
                rect: rect,
                onPick: { [weak webView] name in
                    guard let webView, name != current,
                          let literal = try? JSONEncoder().encode(name),
                          let argument = String(data: literal, encoding: .utf8)
                    else { return }
                    webView.evaluateJavaScript("window.trinoteSetTaskStateAt && window.trinoteSetTaskStateAt(\(index), \(argument));")
                },
                onEditStates: onEditTaskStates
            )
        }

        /// iOS ended the page's process, often while the app is in the background. WebKit's own reload brings a page
        /// loaded from a string back blank, which left the note white until it was opened in the editor. So load it
        /// again from the body it shows (checkbox taps patched in included), at the height it had: the height
        /// filter in `heightUpdate` ignores the shorter heights reported before its images are back in.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            endCheckboxDrag()
            processRecovery.pageProcessEnded { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.reloadPage(in: webView)
            }
        }

        private func reloadPage(in webView: WKWebView) {
            guard let html = loadedHTML, let themeColors else { return }
            pageLoaded = false
            if let lastReportedHeight { heightFromCache = lastReportedHeight }
            let page = HTMLNoteWebView.wrapHTML(
                TriliumServerAssetURLs.resolving(in: html, serverBase: baseURL),
                theme: themeColors,
                checkboxReorderEnabled: checkboxReorderEnabled,
                listInteractionEnabled: listInteractionEnabled,
                taskStates: taskStates,
                collapsibleReorderEnabled: collapsibleReorderEnabled,
                collapsibleTogglePersistEnabled: collapsibleTogglePersistEnabled,
                dataDetection: dataDetection,
                codeDisplay: codeDisplay
            )
            webView.loadHTMLString(
                page,
                baseURL: HTMLNoteWebView.effectiveReadOnlyHTMLBaseURL(body: html, canonicalBase: baseURL)
            )
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "heightUpdate":
                if let height = message.body as? CGFloat, height > 0 {
                    // Opened at the remembered height: an early layout from before the images are in would only
                    // shrink the note for a moment. The height after `load` settles it (see `didFinish`).
                    if !pageLoaded, let remembered = heightFromCache, height <= remembered + 0.5 { return }
                    hasReportForCurrentPage = true
                    lastReportedHeight = height
                    viewportContainer?.hasKnownHeight = pageLoaded
                    viewportContainer?.resync()
                    onHeightChanged?(height)
                    if pageLoaded { rememberHeight(height) }
                }
            case "noteLink":
                if let noteId = message.body as? String {
                    onNoteLinkTapped?(noteId)
                }
            case "noteJumpLink":
                guard let body = message.body as? [String: Any], let noteId = body["noteId"] as? String, !noteId.isEmpty else { return }
                if let onNoteJumpLinkTapped {
                    func text(_ key: String) -> String? { (body[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
                    let page = (body["page"] as? NSNumber)?.intValue
                    onNoteJumpLinkTapped(noteId, NoteJumpTarget(
                        block: text("block"), bookmark: text("bookmark"), page: page.flatMap { $0 >= 1 ? $0 : nil }, heading: text("heading")
                    ))
                } else {
                    onNoteLinkTapped?(noteId)
                }
            case "collectionRow":
                guard let body = message.body as? [String: Any],
                      let noteId = body["noteId"] as? String, !noteId.isEmpty,
                      let action = body["action"] as? String else { return }
                if action == "toggle" {
                    onCollectionRowToggled?(noteId, body["expanded"] as? Bool ?? false)
                } else if action == "expand", let expand = collectionRowExpand {
                    Task { @MainActor [weak self] in
                        let html = await expand(noteId)
                        guard let self, let webView = self.webView,
                              let idLiteral = try? JSONEncoder().encode(noteId),
                              let idJS = String(data: idLiteral, encoding: .utf8) else { return }
                        if let html, let htmlLiteral = try? JSONEncoder().encode(html),
                           let htmlJS = String(data: htmlLiteral, encoding: .utf8) {
                            webView.evaluateJavaScript("window.trinoteCollection && window.trinoteCollection.hydrate(\(idJS), \(htmlJS));", completionHandler: nil)
                        } else {
                            webView.evaluateJavaScript("window.trinoteCollection && window.trinoteCollection.hydrateFailed(\(idJS));", completionHandler: nil)
                        }
                    }
                }
            case "attachmentLink":
                if let attachmentId = message.body as? String, !attachmentId.isEmpty {
                    onAttachmentLinkTapped?(attachmentId)
                }
            case "debugLog":
                if let s = message.body as? String {
                    Log.ui.debug("[INCLUDE] HTMLNoteView JS: \(s, privacy: .public)")
                }
            case "taskStateSet":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let index = Self.intFromScriptValue(dict["index"]),
                      let state = dict["state"] as? String, !state.isEmpty
                else { return }
                onTaskStateSet?(index, state)
            case "taskStateMenu":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let index = Self.intFromScriptValue(dict["index"]),
                      let webView
                else { return }
                let current = (dict["state"] as? String) ?? TaskStateCatalog.noneName
                let rect = CGRect(
                    x: Self.cgFloatFromScriptValue(dict["x"]) ?? 0,
                    y: Self.cgFloatFromScriptValue(dict["y"]) ?? 0,
                    width: Self.cgFloatFromScriptValue(dict["width"]) ?? 18,
                    height: Self.cgFloatFromScriptValue(dict["height"]) ?? 18
                )
                showTaskStateMenu(index: index, current: current, rect: rect, in: webView)
            case "checkboxReorder":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let fromIndex = Self.intFromScriptValue(dict["fromIndex"])
                else { return }
                let beforeIndex: Int?
                if dict["beforeIndex"] == nil || dict["beforeIndex"] is NSNull {
                    beforeIndex = nil
                } else {
                    beforeIndex = Self.intFromScriptValue(dict["beforeIndex"])
                }
                onCheckboxReordered?(fromIndex, beforeIndex)
            case "collapsibleReorder":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let fromIndex = Self.intFromScriptValue(dict["fromIndex"])
                else { return }
                let beforeChildIndex: Int?
                if dict["beforeChildIndex"] == nil || dict["beforeChildIndex"] is NSNull {
                    beforeChildIndex = nil
                } else {
                    beforeChildIndex = Self.intFromScriptValue(dict["beforeChildIndex"])
                }
                onCollapsibleReordered?(fromIndex, beforeChildIndex)
            case "collapsibleToggle":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let index = Self.intFromScriptValue(dict["index"]),
                      let open = Self.boolFromScriptValue(dict["open"])
                else { return }
                onCollapsibleToggled?(index, open)
            case "checkboxDragState":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let active = Self.boolFromScriptValue(dict["active"])
                else { return }
                if active {
                    beginCheckboxDrag()
                } else {
                    endCheckboxDrag()
                }
            case "checkboxDragScroll":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let clientY = Self.cgFloatFromScriptValue(dict["clientY"]),
                      let webView
                else { return }
                // Map document clientY through the (full-height) web view into the window.
                // This stays correct while the outer SwiftUI ScrollView moves under the finger.
                let windowY = webView.convert(CGPoint(x: webView.bounds.midX, y: clientY), to: nil).y
                dragScrollWindowY = windowY
            case CodeBlockHTML.copyHandlerName:
                guard let text = message.body as? String else { return }
                UIPasteboard.general.string = text
            case "imagePreview":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body) else { return }
                let title = (dict["alt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                // Scheme-served images are fetched natively instead of captured out of the page: their
                // canvas is cross-origin tainted, and re-encoding a full-resolution photo to PNG just to
                // pass it back over the bridge cost tens of megabytes per tap.
                if let ref = dict["ref"] as? String,
                   let reference = TriliumImageScheme.anyReference(fromURLString: ref) {
                    guard let imageBytes else { return }
                    Task { [weak self] in
                        guard let data = await imageBytes(reference.routeType, reference.entityId),
                              let image = OriginalImage(data: data)
                        else { return }
                        self?.onImagePreview?(FullScreenImagePayload(image: image, title: title))
                    }
                    return
                }
                guard let dataURL = dict["dataURL"] as? String,
                      let image = Self.imageFromDataURL(dataURL)
                else { return }
                onImagePreview?(FullScreenImagePayload(image: image, title: title))
            default:
                break
            }
        }

        func beginCheckboxDrag() {
            guard let webView else { return }
            // Always re-resolve: the representable can move in the hierarchy between drags.
            enclosingScrollView = Self.findEnclosingScrollView(from: webView)
            guard let scrollView = enclosingScrollView else { return }
            dragScrollWindowY = nil
            dragScrollDirection = 0
            if enclosingScrollWasEnabled == nil {
                enclosingScrollWasEnabled = scrollView.isScrollEnabled
                scrollView.isScrollEnabled = false
            }
            if dragScrollDisplayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(handleDragScrollTick))
                link.add(to: .main, forMode: .common)
                dragScrollDisplayLink = link
            }
        }

        func endCheckboxDrag() {
            dragScrollDisplayLink?.invalidate()
            dragScrollDisplayLink = nil
            dragScrollWindowY = nil
            dragScrollDirection = 0
            if let scrollView = enclosingScrollView, let wasEnabled = enclosingScrollWasEnabled {
                scrollView.isScrollEnabled = wasEnabled
            }
            enclosingScrollWasEnabled = nil
        }

        @objc private func handleDragScrollTick() {
            guard let scrollView = enclosingScrollView, let windowY = dragScrollWindowY else { return }

            let window = webView?.window
            let bounds = window?.bounds ?? UIScreen.main.bounds
            let safe = window?.safeAreaInsets ?? .zero
            let topEdge = bounds.minY + safe.top + Self.dragScrollEdgeBand
            let bottomEdge = bounds.maxY - safe.bottom - Self.dragScrollEdgeBand
            let topExit = topEdge + Self.dragScrollExitSlop
            let bottomExit = bottomEdge - Self.dragScrollExitSlop

            // Sticky direction with hysteresis: enter near the edge, leave only after
            // moving clearly back into the middle so autoscroll does not reverse mid-drag.
            var direction = dragScrollDirection
            if direction == -1 {
                if windowY > topExit { direction = 0 }
            } else if direction == 1 {
                if windowY < bottomExit { direction = 0 }
            }
            if direction == 0 {
                if windowY < topEdge {
                    direction = -1
                } else if windowY > bottomEdge {
                    direction = 1
                }
            }
            dragScrollDirection = direction
            guard direction != 0 else { return }

            let intensity: CGFloat
            if direction < 0 {
                intensity = min(1, max(0.2, (topEdge - windowY) / Self.dragScrollEdgeBand))
            } else {
                intensity = min(1, max(0.2, (windowY - bottomEdge) / Self.dragScrollEdgeBand))
            }
            let dy = CGFloat(direction) * Self.dragScrollMaxStep * intensity

            let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let newY = min(max(0, scrollView.contentOffset.y + dy), maxY)
            if abs(newY - scrollView.contentOffset.y) > 0.5 {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: newY), animated: false)
            }
        }

        private static func findEnclosingScrollView(from view: UIView) -> UIScrollView? {
            var current: UIView? = view.superview
            while let c = current {
                // Prefer the outer SwiftUI ScrollView, not the WKWebView's own scroll view.
                if let sv = c as? UIScrollView, sv !== (view as? WKWebView)?.scrollView {
                    return sv
                }
                current = c.superview
            }
            return nil
        }

        private static func cgFloatFromScriptValue(_ value: Any?) -> CGFloat? {
            switch value {
            case let cg as CGFloat: return cg
            case let d as Double: return CGFloat(d)
            case let f as Float: return CGFloat(f)
            case let n as NSNumber: return CGFloat(truncating: n)
            case let i as Int: return CGFloat(i)
            default: return nil
            }
        }

        /// Decodes a `data:image/...;base64,...` URI delivered from the read-only HTML.
        private static func imageFromDataURL(_ dataURL: String) -> OriginalImage? {
            guard dataURL.hasPrefix("data:") else { return nil }
            guard let comma = dataURL.firstIndex(of: ","),
                  dataURL[..<comma].contains(";base64") else { return nil }
            let base64 = String(dataURL[dataURL.index(after: comma)...])
            guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) else { return nil }
            return OriginalImage(data: data)
        }

        /// WKWebView often delivers `postMessage` numbers as `NSNumber` / `Double`, so `as? Int` fails silently.
        private static func dictionaryFromScriptMessageBody(_ body: Any) -> [String: Any]? {
            if let d = body as? [String: Any] { return d }
            guard let ns = body as? [AnyHashable: Any] else { return nil }
            var out: [String: Any] = [:]
            for (k, v) in ns {
                let key: String?
                if let s = k as? String {
                    key = s
                } else if let s = k as? NSString {
                    key = s as String
                } else {
                    key = nil
                }
                guard let key else { continue }
                out[key] = v
            }
            return out
        }

        private static func intFromScriptValue(_ value: Any?) -> Int? {
            switch value {
            case let i as Int: return i
            case let n as NSNumber: return n.intValue
            case let d as Double: return Int(d)
            case let s as String: return Int(s)
            default: return nil
            }
        }

        private static func boolFromScriptValue(_ value: Any?) -> Bool? {
            switch value {
            case let b as Bool: return b
            case let n as NSNumber: return n.boolValue
            case let i as Int: return i != 0
            default: return nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageLoaded = true
            // The page reported during `load`, before this flag flipped; report again so that height counts.
            webView.evaluateJavaScript("typeof reportHeight === 'function' && reportHeight();")
            findControl?.registerHTMLWebView(webView)
            findControl?.reapplyHTMLSearchIfNeeded()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }

            if navigationAction.navigationType == .linkActivated {
                if url.scheme?.lowercased() == "triliuminclude", url.host?.lowercased() == "file" {
                    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let segs = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
                    if let nid = segs.first, !nid.isEmpty {
                        onNoteLinkTapped?(nid)
                        return .cancel
                    }
                }

                let urlString = url.absoluteString
                if urlString.contains("#/") || urlString.localizedCaseInsensitiveContains("#root/") {
                    if let parsed = TriliumHashLinkNavigation.parse(url: url),
                       parsed.viewMode == "attachments",
                       let attachmentId = parsed.attachmentId,
                       !attachmentId.isEmpty {
                        onAttachmentLinkTapped?(attachmentId)
                        return .cancel
                    }
                    if let noteId = HTMLNoteWebView.noteIdFromTriliumHashLink(url: url), !noteId.isEmpty {
                        if let target = TriliumHashLinkNavigation.parse(url: url)?.jumpTarget, let onNoteJumpLinkTapped {
                            onNoteJumpLinkTapped(noteId, target)
                        } else {
                            onNoteLinkTapped?(noteId)
                        }
                        return .cancel
                    }
                }

                // Fragment-only intra-note jump (CKEditor 5 bookmark / Trilium v0.103+ anchor link),
                // e.g. `<a href="#Rights">`. Scroll to the target element directly; the default
                // WKWebView behaviour would otherwise navigate the entire document which loses our
                // SwiftUI state. Falls back to UIApplication for unknown schemes if no target exists.
                if let fragment = url.fragment,
                   !fragment.isEmpty,
                   HTMLNoteAnchorRouting.urlIsFragmentOnly(url, against: webView.url) {
                    scrollToAnchor(fragment, in: webView)
                    return .cancel
                }

                if let ref = TriliumAttachmentURLParser.entityReference(from: url),
                   ref.routeType == "attachments" {
                    onAttachmentLinkTapped?(ref.entityId)
                    return .cancel
                }

                // A `trilium://` link to a note opens like a link inside the note.
                if case .note(let noteId, let target) = TriliumAppLink(url) {
                    if let attachmentId = target?.attachmentId {
                        onAttachmentLinkTapped?(attachmentId)
                    } else if let target, let onNoteJumpLinkTapped {
                        onNoteJumpLinkTapped(noteId, target)
                    } else {
                        onNoteLinkTapped?(noteId)
                    }
                    return .cancel
                }

                ExternalLink.open(url)
                return .cancel
            }

            return .allow
        }

        /// Scrolls the note to a named anchor (`<a id="…">` or `<a name="…">`). The note's outer scroll view
        /// does the scrolling: the page itself can't scroll (see `ReadOnlyWebViewport`).
        private func scrollToAnchor(_ fragment: String, in webView: WKWebView) {
            let escaped = fragment
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            let js = """
            (function(){
                var f = '\(escaped)';
                var t = document.getElementById(f)
                     || document.querySelector('a[name="' + f + '"]')
                     || document.querySelector('[data-anchor-id="' + f + '"]');
                if (!t) return null;
                return t.getBoundingClientRect().top;
            })();
            """
            webView.evaluateJavaScript(js) { [weak webView] result, _ in
                guard let webView, let top = Self.cgFloatFromScriptValue(result) else { return }
                Task { @MainActor in
                    FindOnPageControl.scrollOuterScrollView(for: webView, toShowTopOf: top)
                }
            }
        }

    }
}

/// Helpers for routing tapped anchor links inside the read-only `HTMLNoteView`.
/// Extracted from the private `Coordinator` so they can be unit-tested via `@testable`.
enum HTMLNoteAnchorRouting {
    /// True when the link target differs from the current document only by its `#fragment`
    /// (or has no path/host at all — the typical `href="#anchor"` case from CKEditor 5
    /// bookmarks / Trilium v0.103+ anchors).
    static func urlIsFragmentOnly(_ url: URL, against current: URL?) -> Bool {
        if url.host == nil, url.path.isEmpty || url.path == "/" { return true }
        guard let current else { return false }
        return url.scheme == current.scheme
            && url.host == current.host
            && url.path == current.path
            && url.query == current.query
    }
}
