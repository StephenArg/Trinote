import SwiftUI
import WebKit
import ObjectiveC

// MARK: - WKWebView with “Paste URL” when clipboard has both image and URL

final class TrinoteEditorWebView: WKWebView {
    var onAugmentEditMenu: ((UIMenuBuilder) -> Void)?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        if #available(iOS 16.0, *) {
            onAugmentEditMenu?(builder)
        }
    }
}

enum RichTextEditorBridgeRequest: Equatable {
    case pickIncludeNote
    /// Insert menu: a heading or paragraph to link to, or to embed as an excerpt.
    case pickBlockReference(excerpt: Bool)
    /// Insert menu: a link to a video or audio file.
    case pickMediaURL
    /// A note excerpt's ⋮ button. `raw` is the stored embed, `rect` the button in the web view.
    case excerptMenu(pos: Int, noteId: String, title: String, raw: String, canEdit: Bool, isExcerpt: Bool, rect: CGRect)
    /// An aside's ⋯ button. `position` is its `data-position` ('' for centred), `color` its background colour
    /// ('' for none), `rect` the button in the web view.
    case asideMenu(pos: Int, position: String, color: String, rect: CGRect)
    /// A code block's button. `language` is its code block language ('' when it has none), `text` its code.
    case codeBlockMenu(pos: Int, language: String, text: String, settings: CodeBlockSettings)
    /// A `trilium://notes/…` link was pasted: answered with `pasteNoteLink`, once the note's title is known.
    case pasteNoteLink(noteId: String, target: NoteJumpTarget?)
    /// Its blocks couldn't be opened, after the user turned on Editable.
    case excerptLoadFailed
    /// A link to a note (or to blocks of it) is to become an embed again; answered with `convertNoteLinkToEmbed`.
    case noteLinkToEmbed(from: Int, href: String, noteId: String, block: String, title: String)
    /// Editable turned on: the excerpt's blocks are wanted, answered with `applyExcerptContent`.
    case excerptLoad(requestId: String, noteId: String, block: String)
    /// An excerpt was edited: `html` goes to `block` of the note, answered with `excerptSaved`.
    case excerptSave(key: String, noteId: String, block: String, newBlock: String, html: String)
    /// Toolbar Icon button: pick a Boxicons glyph to insert as a Trilium inline icon.
    case pickInlineIcon
    case resolveNoteTitle(noteId: String)
    case openNote(noteId: String)
    /// Stable id from the TipTap NodeView; native resolves HTML and calls `applyIncludeNotePreviewJSON` for that host only.
    case includePreview(previewId: String, noteId: String, boxSize: String, rawEmbed: String?)
    /// Long-press on an attachment chip in the editor; `pos` is the ProseMirror document position.
    case renameAttachment(attachmentId: String, noteId: String, title: String, pos: Int)
    /// A link may become a Trilium link preview: fetch its details and answer with `editorBridge.applyLinkPreviewJSON`
    /// for `requestId`. `explicit` when the user picked the conversion from the link's menu; otherwise the URL was
    /// pasted or autolinked.
    case linkPreview(requestId: String, url: String, explicit: Bool)
    /// "Open Link" in a link preview's menu. Only http(s) URLs are sent.
    case openExternalURL(URL)
    /// Edit States in a to-do item's state menu.
    case editTaskStates
}

/// Pending toolbar-style attachment chip to insert once the TipTap bridge is ready.
struct EditorAttachmentInsert: Equatable, Sendable {
    let noteId: String
    let attachmentId: String
    let title: String
}

struct RichTextEditorView: UIViewRepresentable {
    let initialHTML: String
    /// A new value makes the open editor start again from `initialHTML` (another version of the note).
    var contentIdentity: NoteDetailViewModel.EditorIdentity?
    var onContentChanged: ((String) -> Void)?
    var onPickImage: (() -> Void)?
    /// `#editor-container` scroll metrics: `scrollTop` increases when scrolling down; `verticallyScrollable` is false when the body fits without scrolling.
    var onEditorScroll: ((CGFloat, Bool) -> Void)?
    /// Fires on user edits (throttled in JS to ~1/frame) so native UI can react before debounced `contentChanged`.
    var onTypingActivity: (() -> Void)?
    /// Called when the table context toolbar shows or hides.
    var onTableToolsVisibilityChanged: ((Bool) -> Void)?
    /// Called when the in-editor save button (e.g. on the table toolbar) is tapped, with fresh HTML and editor scroll fraction (0–1).
    /// `html` is nil when JS serialization failed (`html: null` in the bridge payload).
    var onRequestSave: ((String?, CGFloat) -> Void)?
    /// Include-note toolbar / node view → native (picker, title resolution, open linked note).
    var onEditorBridgeRequest: ((RichTextEditorBridgeRequest) -> Void)?
    /// Non-image file pasted from clipboard → upload as attachment and insert link.
    var onPasteFile: ((Data, String, String) -> Void)?
    /// Serves `trinote-img://` pictures the editor displays instead of inlined bytes.
    var imageBytes: TriliumImageSchemeHandler.ByteProvider?
    @Binding var imageToInsert: String?
    /// When set, inserts an attachment reference chip once the editor is ready (share-import / deferred upload).
    @Binding var attachmentToInsert: EditorAttachmentInsert?
    /// Optional binding so the parent view can hold a reference to the underlying WKWebView
    /// (e.g. to call `evaluateJavaScript` for fetching fresh editor content before save).
    var webViewBinding: Binding<WKWebView?>?
    /// Fraction (0–1) the read-only view was scrolled; the editor scrolls to this position after loading.
    var initialScrollFraction: CGFloat = 0
    /// When `true`, Image–Code block tools live in the top toolbar below the nav header.
    var insertToolsAtTop: Bool = false
    var onInsertToolsAtTopChanged: ((Bool) -> Void)?
    /// The editor's own serialization of the note once it has loaded and rendered (autosave's baseline).
    var onContentLoaded: ((String) -> Void)?
    /// Hides the table toolbar's Save, like the floating one: Settings → Autosave → Hide Save Button, or
    /// Autosave has nothing left to save.
    var hidesSaveButton: Bool = false
    /// What the editor may do with Trilium link previews; it sends `.linkPreview` requests through
    /// `onEditorBridgeRequest`.
    var linkPreviews: LinkPreviewSupport = .none
    /// The server stores columns, tabs, block links and excerpts, so the Insert menu is offered.
    var contentBlocks: Bool = false
    /// The server stores aside blocks (Trilium v0.108+), so the Insert menu offers one.
    var asides: Bool = false
    /// The to-do task states the editor draws and offers, and what a tap sets.
    var taskStates: TaskStateWebConfig = .plain
    /// iPhone sideways with the on-screen keyboard up: one toolbar row with a Hide Keyboard button at its end.
    var landscapeTyping: Bool = false
    /// The same button upright, where the tab bar comes back once the keyboard is down.
    var offersHideKeyboard: Bool = false
    /// The on-screen keyboard came up for this editor (`true`) or went down or moved elsewhere (`false`). A hardware
    /// keyboard's shortcut bar doesn't count.
    var onHoldsKeyboardChanged: ((Bool) -> Void)?

    @AppStorage(CodeDisplaySettings.optionsKey) private var codeBlockOptions = ""
    @AppStorage(CodeDisplaySettings.lightThemeKey) private var codeThemeLight = CodeTheme.defaultLightID
    @AppStorage(CodeDisplaySettings.darkThemeKey) private var codeThemeDark = CodeTheme.defaultDarkID

    /// How code blocks are drawn: Trilium's options and this device's themes.
    private var codeDisplay: CodeDisplayConfig {
        CodeDisplaySettings.config(optionsText: codeBlockOptions, lightTheme: codeThemeLight, darkTheme: codeThemeDark)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            initialHTML: initialHTML,
            contentIdentity: contentIdentity,
            onContentChanged: onContentChanged,
            onPickImage: onPickImage,
            onEditorScroll: onEditorScroll,
            onTypingActivity: onTypingActivity,
            onTableToolsVisibilityChanged: onTableToolsVisibilityChanged,
            onRequestSave: onRequestSave,
            onEditorBridgeRequest: onEditorBridgeRequest,
            onPasteFile: onPasteFile,
            initialScrollFraction: initialScrollFraction,
            insertToolsAtTop: insertToolsAtTop,
            onContentLoaded: onContentLoaded,
            hidesSaveButton: hidesSaveButton,
            linkPreviews: linkPreviews,
            taskStates: taskStates,
            codeDisplay: codeDisplay
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let contentController = WKUserContentController()
        contentController.add(coordinator, name: "editorReady")
        contentController.add(coordinator, name: "contentChanged")
        contentController.add(coordinator, name: "pickImage")
        contentController.add(coordinator, name: "editorScroll")
        contentController.add(coordinator, name: "editorTypingActivity")
        contentController.add(coordinator, name: "tableToolsVisible")
        contentController.add(coordinator, name: "requestSave")
        contentController.add(coordinator, name: "editorRequest")
        contentController.add(coordinator, name: "debugLog")
        contentController.add(coordinator, name: "pasteImageRequest")
        contentController.add(coordinator, name: "insertToolsAtTopChanged")
        contentController.addUserScript(PageTexts.editorScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if let imageBytes {
            config.setURLSchemeHandler(
                TriliumImageSchemeHandler(provider: imageBytes),
                forURLScheme: TriliumImageScheme.scheme
            )
        }

        let webView = TrinoteEditorWebView(frame: .zero, configuration: config)
        webView.onAugmentEditMenu = { [weak coordinator] builder in
            coordinator?.augmentEditorMenu(builder)
        }
        webView.navigationDelegate = coordinator
        Self.applyEditorSurfaceColors(to: webView)
        webView.clipsToBounds = false
        webView.scrollView.clipsToBounds = false
        // Scroll only inside the page (#editor-container). If the WKWebView scroll view scrolls,
        // the flex toolbar can be partially clipped / scrolled off-screen.
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.keyboardDismissMode = .interactive
        // Avoid iOS adjusting the scroll view in a way that shears the top few CSS pixels of the page.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentInset = .zero
        webView.scrollView.scrollIndicatorInsets = .zero

        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        coordinator.webView = webView
        coordinator.startKeyboardToolbarGapTracking()
        Self.removeInputAccessoryView(from: webView)

        if let binding = webViewBinding {
            // Next turn, as SwiftUI state can't change during this update. An editor already taken down by then must
            // not be handed over, or the note screen would keep its web view (and save through it).
            DispatchQueue.main.async { [weak coordinator, weak webView] in
                guard let webView, coordinator?.webView === webView else { return }
                binding.wrappedValue = webView
            }
        }

        if let fileURL = Bundle.main.url(forResource: "editor", withExtension: "html") {
            webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onContentChanged = onContentChanged
        coordinator.onPickImage = onPickImage
        coordinator.onEditorScroll = onEditorScroll
        coordinator.onTypingActivity = onTypingActivity
        coordinator.onTableToolsVisibilityChanged = onTableToolsVisibilityChanged
        coordinator.onRequestSave = onRequestSave
        coordinator.onEditorBridgeRequest = onEditorBridgeRequest
        coordinator.webViewBinding = webViewBinding
        coordinator.onPasteFile = onPasteFile
        coordinator.onInsertToolsAtTopChanged = onInsertToolsAtTopChanged
        coordinator.syncInsertToolsAtTop(insertToolsAtTop)
        coordinator.onContentLoaded = onContentLoaded
        coordinator.syncSaveButtonHidden(hidesSaveButton)
        coordinator.syncLinkPreviews(linkPreviews)
        coordinator.syncContentBlocks(contentBlocks)
        coordinator.syncAsides(asides)
        coordinator.syncTaskStates(taskStates)
        coordinator.syncCodeDisplay(codeDisplay)
        coordinator.onHoldsKeyboardChanged = onHoldsKeyboardChanged
        coordinator.syncLandscapeTyping(landscapeTyping)
        coordinator.syncOffersHideKeyboard(offersHideKeyboard)
        coordinator.syncContent(initialHTML, identity: contentIdentity)
        Self.applyEditorSurfaceColors(to: webView)

        let sv = webView.scrollView
        if sv.contentOffset != .zero {
            sv.setContentOffset(.zero, animated: false)
        }
        sv.contentInsetAdjustmentBehavior = .never
        sv.contentInset = .zero
        sv.scrollIndicatorInsets = .zero

        if let dataUri = imageToInsert {
            coordinator.insertImage(dataUri)
            DispatchQueue.main.async { self.imageToInsert = nil }
        }
        if let attachment = attachmentToInsert {
            coordinator.insertAttachmentLink(
                noteId: attachment.noteId,
                attachmentId: attachment.attachmentId,
                title: attachment.title
            )
            DispatchQueue.main.async { self.attachmentToInsert = nil }
        }
    }

    /// Pixel-match `editor.html` :root `--bg` / `--editor-bg` (not `systemBackground`, which can differ
    /// slightly and show a hairline next to the keyboard’s rounded top edge).
    private static func applyEditorSurfaceColors(to webView: WKWebView) {
        let bg = UIColor.trinoteEditorCanvas
        webView.isOpaque = true
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        if #available(iOS 15.0, *) {
            webView.underPageBackgroundColor = bg
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopKeyboardToolbarGapTracking()
        coordinator.webView = nil
        let uc = webView.configuration.userContentController
        uc.removeScriptMessageHandler(forName: "editorReady")
        uc.removeScriptMessageHandler(forName: "contentChanged")
        uc.removeScriptMessageHandler(forName: "pickImage")
        uc.removeScriptMessageHandler(forName: "editorScroll")
        uc.removeScriptMessageHandler(forName: "editorTypingActivity")
        uc.removeScriptMessageHandler(forName: "tableToolsVisible")
        uc.removeScriptMessageHandler(forName: "requestSave")
        uc.removeScriptMessageHandler(forName: "editorRequest")
        uc.removeScriptMessageHandler(forName: "debugLog")
        uc.removeScriptMessageHandler(forName: "pasteImageRequest")
        uc.removeScriptMessageHandler(forName: "insertToolsAtTopChanged")
    }

    // MARK: - Remove iOS form navigation bar (up/down/done)

    private static func removeInputAccessoryView(from webView: WKWebView) {
        guard let contentView = webView.scrollView.subviews.first(where: {
            String(describing: type(of: $0)).hasPrefix("WKContent")
        }) else { return }

        let targetClass: AnyClass = type(of: contentView)
        let childName = "_TriliumNoAccessory_\(NSStringFromClass(targetClass))"

        if let existing = NSClassFromString(childName) {
            object_setClass(contentView, existing)
            return
        }

        guard let subclass = objc_allocateClassPair(targetClass, childName, 0) else { return }

        let selector = #selector(getter: UIResponder.inputAccessoryView)
        let block: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
        let imp = imp_implementationWithBlock(block)
        let types = method_getTypeEncoding(class_getInstanceMethod(UIResponder.self, selector)!)
        class_addMethod(subclass, selector, imp, types)

        objc_registerClassPair(subclass)
        object_setClass(contentView, subclass)
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onContentChanged: ((String) -> Void)?
        var onPickImage: (() -> Void)?
        var onEditorScroll: ((CGFloat, Bool) -> Void)?
        var onTypingActivity: (() -> Void)?
        var onTableToolsVisibilityChanged: ((Bool) -> Void)?
        var onRequestSave: ((String?, CGFloat) -> Void)?
        var onEditorBridgeRequest: ((RichTextEditorBridgeRequest) -> Void)?
        var webViewBinding: Binding<WKWebView?>?
        var onPasteFile: ((Data, String, String) -> Void)?
        var onInsertToolsAtTopChanged: ((Bool) -> Void)?
        var onContentLoaded: ((String) -> Void)?
        private var initialHTML: String
        private var contentIdentity: NoteDetailViewModel.EditorIdentity?
        private var editorReady = false
        private var pendingContent: String?
        private var pendingAttachmentInsert: EditorAttachmentInsert?
        /// Photos picked while the page wasn't ready (mostly while it reloads after its process ended).
        private var pendingImageInserts: [String] = []
        /// The newest body the page sent, as the page holds it (images still as `trinote-img://`), so a page
        /// reloaded after its process ended can show the edits instead of the note as it opened.
        private var latestHTML: String?
        /// The page is reloading after its process ended; its next `editorReady` restores `latestHTML`.
        private var isRecovering = false
        /// `onContentLoaded` has had the first page's serialization (autosave's baseline).
        private var hasReportedLoadedContent = false
        private let processRecovery = WebContentProcessRecovery(label: "Text editor")
        private var keyboardToolbarGapObservers: [NSObjectProtocol] = []
        private var pendingKeyboardToolbarGapPoints: CGFloat?
        private let initialScrollFraction: CGFloat
        private var insertToolsAtTop = false
        private var appliedInsertToolsAtTop: Bool?
        private var hidesSaveButton = false
        private var appliedHidesSaveButton: Bool?
        private var linkPreviews = LinkPreviewSupport.none
        private var contentBlocks = false
        private var appliedContentBlocks: Bool?
        private var asides = false
        private var appliedAsides: Bool?
        private var appliedLinkPreviews: LinkPreviewSupport?
        private var taskStates = TaskStateWebConfig.plain
        private var appliedTaskStates: TaskStateWebConfig?
        private var codeDisplay = CodeDisplayConfig()
        private var appliedCodeDisplay: CodeDisplayConfig?
        var onHoldsKeyboardChanged: ((Bool) -> Void)?
        private var holdsKeyboard = false
        private var landscapeTyping = false
        private var appliedLandscapeTyping: Bool?
        private var offersHideKeyboard = false
        private var appliedOffersHideKeyboard: Bool?

        /// Visual gap between HTML formatting toolbar and keyboard (CSS px ≈ points in WKWebView).
        private static let keyboardToolbarGapPoints: CGFloat = 10
        /// Minimum intersection height (points) of keyboard frame with the web view before showing the gap.
        private static let keyboardOverlapThreshold: CGFloat = 60

        init(
            initialHTML: String,
            contentIdentity: NoteDetailViewModel.EditorIdentity? = nil,
            onContentChanged: ((String) -> Void)?,
            onPickImage: (() -> Void)?,
            onEditorScroll: ((CGFloat, Bool) -> Void)?,
            onTypingActivity: (() -> Void)? = nil,
            onTableToolsVisibilityChanged: ((Bool) -> Void)? = nil,
            onRequestSave: ((String?, CGFloat) -> Void)? = nil,
            onEditorBridgeRequest: ((RichTextEditorBridgeRequest) -> Void)? = nil,
            onPasteFile: ((Data, String, String) -> Void)? = nil,
            initialScrollFraction: CGFloat = 0,
            insertToolsAtTop: Bool = false,
            onContentLoaded: ((String) -> Void)? = nil,
            hidesSaveButton: Bool = false,
            linkPreviews: LinkPreviewSupport = .none,
            taskStates: TaskStateWebConfig = .plain,
            codeDisplay: CodeDisplayConfig = CodeDisplayConfig()
        ) {
            self.initialHTML = initialHTML
            self.contentIdentity = contentIdentity
            self.onContentChanged = onContentChanged
            self.onPickImage = onPickImage
            self.onEditorScroll = onEditorScroll
            self.onTypingActivity = onTypingActivity
            self.onTableToolsVisibilityChanged = onTableToolsVisibilityChanged
            self.onRequestSave = onRequestSave
            self.onEditorBridgeRequest = onEditorBridgeRequest
            self.onPasteFile = onPasteFile
            self.initialScrollFraction = initialScrollFraction
            self.insertToolsAtTop = insertToolsAtTop
            self.onContentLoaded = onContentLoaded
            self.hidesSaveButton = hidesSaveButton
            self.linkPreviews = linkPreviews
            self.taskStates = taskStates
            self.codeDisplay = codeDisplay
        }

        /// Another version of the note replaces the one the editor opened with, at the same scroll position. What this
        /// page sent before belongs to the old version, so a page that has to reload starts from the new one.
        func syncContent(_ html: String, identity: NoteDetailViewModel.EditorIdentity?) {
            guard identity != contentIdentity else { return }
            contentIdentity = identity
            initialHTML = html
            latestHTML = nil
            hasReportedLoadedContent = false
            guard editorReady, let webView else { return }
            webView.evaluateJavaScript("window.editorBridge.getScrollFraction()") { [weak self] result, _ in
                guard let self, self.contentIdentity == identity else { return }
                self.setContent(html)
                self.scrollToFraction(CGFloat((result as? NSNumber)?.doubleValue ?? 0))
                self.reportLoadedContent()
            }
        }

        func syncInsertToolsAtTop(_ atTop: Bool) {
            insertToolsAtTop = atTop
            guard appliedInsertToolsAtTop != atTop else { return }
            setInsertToolsAtTop(atTop)
        }

        func syncSaveButtonHidden(_ hidden: Bool) {
            hidesSaveButton = hidden
            guard appliedHidesSaveButton != hidden else { return }
            setSaveButtonHidden(hidden)
        }

        func syncLinkPreviews(_ support: LinkPreviewSupport) {
            linkPreviews = support
            guard appliedLinkPreviews != support else { return }
            setLinkPreviews(support)
        }

        func syncContentBlocks(_ available: Bool) {
            contentBlocks = available
            guard appliedContentBlocks != available else { return }
            setContentBlocks(available)
        }

        private func setContentBlocks(_ available: Bool) {
            guard editorReady, let webView else { return }
            appliedContentBlocks = available
            webView.evaluateJavaScript("window.editorBridge.setContentBlockSupport(\(available))") { _, error in
                if let error { Log.api.error("setContentBlockSupport failed: \(error)") }
            }
        }

        func syncAsides(_ available: Bool) {
            asides = available
            guard appliedAsides != available else { return }
            setAsides(available)
        }

        private func setAsides(_ available: Bool) {
            guard editorReady, let webView else { return }
            appliedAsides = available
            webView.evaluateJavaScript("window.editorBridge.setAsideSupport(\(available))") { _, error in
                if let error { Log.api.error("setAsideSupport failed: \(error)") }
            }
        }

        func syncTaskStates(_ config: TaskStateWebConfig) {
            taskStates = config
            guard appliedTaskStates != config else { return }
            setTaskStates(config)
        }

        func syncCodeDisplay(_ config: CodeDisplayConfig) {
            codeDisplay = config
            guard appliedCodeDisplay != config else { return }
            setCodeDisplay(config)
        }

        private func setCodeDisplay(_ config: CodeDisplayConfig) {
            guard editorReady, let webView else { return }
            appliedCodeDisplay = config
            webView.evaluateJavaScript("window.editorBridge.setCodeDisplay(\(config.editorJSON))") { _, error in
                if let error { Log.api.error("setCodeDisplay failed: \(error)") }
            }
        }

        func syncLandscapeTyping(_ on: Bool) {
            landscapeTyping = on
            guard appliedLandscapeTyping != on else { return }
            setLandscapeTyping(on)
        }

        private func setLandscapeTyping(_ on: Bool) {
            guard editorReady, let webView else { return }
            appliedLandscapeTyping = on
            webView.evaluateJavaScript("window.editorBridge.setLandscapeTyping(\(on))") { _, error in
                if let error { Log.api.error("setLandscapeTyping failed: \(error)") }
            }
        }

        func syncOffersHideKeyboard(_ on: Bool) {
            offersHideKeyboard = on
            guard appliedOffersHideKeyboard != on else { return }
            setOffersHideKeyboard(on)
        }

        private func setOffersHideKeyboard(_ on: Bool) {
            guard editorReady, let webView else { return }
            appliedOffersHideKeyboard = on
            webView.evaluateJavaScript("window.editorBridge.setHideKeyboardButton(\(on))") { _, error in
                if let error { Log.api.error("setHideKeyboardButton failed: \(error)") }
            }
        }

        /// Reports whether the on-screen keyboard is up for this editor: it's up, and the page (or a field in it)
        /// has the focus rather than a prompt or sheet over the note.
        /// `keyboardFrameEnd` is nil when the keyboard is going down.
        private func reportHoldsKeyboard(keyboardFrameEnd: CGRect?) {
            var holds = false
            if let webView, LandscapeTyping.softwareKeyboardRaised(keyboardFrameEnd: keyboardFrameEnd) {
                holds = Self.containsFirstResponder(webView)
            }
            guard holds != holdsKeyboard else { return }
            holdsKeyboard = holds
            onHoldsKeyboardChanged?(holds)
        }

        @MainActor
        private static func containsFirstResponder(_ view: UIView) -> Bool {
            view.isFirstResponder || view.subviews.contains(where: containsFirstResponder)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "editorReady":
                let recovering = isRecovering
                isRecovering = false
                let html = EditorReloadRecovery.content(
                    pending: pendingContent,
                    latest: recovering ? latestHTML : nil,
                    initial: initialHTML
                )
                pendingContent = nil
                editorReady = true
                setContent(html)
                if recovering {
                    Log.ui.info("Editor page reloaded after its process ended; restored \(self.latestHTML == nil ? "the opened note" : "the latest edits")")
                }
                setKeyboardToolbarGap(pendingKeyboardToolbarGapPoints ?? 0)
                pendingKeyboardToolbarGapPoints = nil
                setFloatingChipScrollClearance(
                    NoteDetailFloatingChipLayout.scrollClearance(findBarPresented: false, editing: true)
                )
                if initialScrollFraction > 0 {
                    scrollToFraction(initialScrollFraction)
                }
                setInsertToolsAtTop(insertToolsAtTop)
                setLandscapeTyping(landscapeTyping)
                setOffersHideKeyboard(offersHideKeyboard)
                setSaveButtonHidden(hidesSaveButton)
                setLinkPreviews(linkPreviews)
                setContentBlocks(contentBlocks)
                setAsides(asides)
                setTaskStates(taskStates)
                setCodeDisplay(codeDisplay)
                // A share-import attachment or photo inserted on load is an edit, so it mustn't end up in the
                // baseline; nor may edits restored into a reloaded page.
                let reportsBaseline = recovering
                    ? EditorReloadRecovery.reportsLoadedContentAfterReload(
                        alreadyReported: hasReportedLoadedContent,
                        receivedChanges: latestHTML != nil
                    )
                    : true
                if reportsBaseline, pendingAttachmentInsert == nil, pendingImageInserts.isEmpty {
                    reportLoadedContent()
                }
                if let pending = pendingAttachmentInsert {
                    pendingAttachmentInsert = nil
                    insertAttachmentLink(
                        noteId: pending.noteId,
                        attachmentId: pending.attachmentId,
                        title: pending.title
                    )
                }
                let images = pendingImageInserts
                pendingImageInserts.removeAll()
                images.forEach(insertImage)

            case "contentChanged":
                if let html = message.body as? String {
                    latestHTML = html
                    onContentChanged?(html)
                }

            case "pickImage":
                onPickImage?()

            case "editorTypingActivity":
                let callback = onTypingActivity
                DispatchQueue.main.async {
                    callback?()
                }

            case "editorScroll":
                var y: CGFloat?
                var verticallyScrollable = true
                if let dict = message.body as? [String: Any] {
                    if let n = dict["scrollTop"] as? NSNumber {
                        y = CGFloat(truncating: n)
                    } else if let d = dict["scrollTop"] as? Double {
                        y = CGFloat(d)
                    }
                    if let b = dict["verticallyScrollable"] as? Bool {
                        verticallyScrollable = b
                    }
                } else if let d = message.body as? Double {
                    y = CGFloat(d)
                } else if let n = message.body as? NSNumber {
                    y = CGFloat(truncating: n)
                }
                if let y {
                    let callback = onEditorScroll
                    DispatchQueue.main.async {
                        callback?(y, verticallyScrollable)
                    }
                }

            case "tableToolsVisible":
                let visible = (message.body as? Bool) == true
                let callback = onTableToolsVisibilityChanged
                DispatchQueue.main.async {
                    callback?(visible)
                }

            case "requestSave":
                let html: String?
                let scrollFraction: CGFloat
                if let dict = message.body as? [String: Any] {
                    switch dict["html"] {
                    case is NSNull, nil:
                        html = nil
                    case let s as String:
                        html = s
                    default:
                        html = nil
                    }
                    if let n = dict["scrollFraction"] as? NSNumber {
                        scrollFraction = CGFloat(truncating: n)
                    } else if let d = dict["scrollFraction"] as? Double {
                        scrollFraction = CGFloat(d)
                    } else {
                        scrollFraction = 0
                    }
                } else if let s = message.body as? String {
                    html = s
                    scrollFraction = 0
                } else {
                    html = nil
                    scrollFraction = 0
                }
                if let callback = onRequestSave {
                    DispatchQueue.main.async { callback(html, scrollFraction) }
                }

            case "debugLog":
                if let msg = message.body as? String {
                    Log.ui.debug("[EDITOR-JS] \(msg, privacy: .public)")
                }

            case "pasteImageRequest":
                let mode: String
                if let dict = Self.dictionaryFromScriptMessageBody(message.body),
                   let m = dict["mode"] as? String {
                    mode = m
                } else {
                    mode = "embed"
                }
                DispatchQueue.main.async { [weak self] in
                    self?.handlePasteFromPasteboard(mode: mode)
                }

            case "insertToolsAtTopChanged":
                let atTop: Bool
                if let b = message.body as? Bool {
                    atTop = b
                } else if let n = message.body as? NSNumber {
                    atTop = n.boolValue
                } else {
                    break
                }
                insertToolsAtTop = atTop
                appliedInsertToolsAtTop = atTop
                let placementCallback = onInsertToolsAtTopChanged
                DispatchQueue.main.async {
                    placementCallback?(atTop)
                }

            case "editorRequest":
                guard let dict = Self.dictionaryFromScriptMessageBody(message.body),
                      let action = dict["action"] as? String else { break }
                // A request comes from the live editor. The note screen's handle to it can be cleared while it stays
                // open (a tab change as it appears), and then its menus and saves would find no editor: give it back.
                if let binding = webViewBinding, let webView {
                    DispatchQueue.main.async { [weak webView] in
                        if let webView, binding.wrappedValue !== webView { binding.wrappedValue = webView }
                    }
                }
                let callback = onEditorBridgeRequest
                switch action {
                case "pickIncludeNote":
                    DispatchQueue.main.async { callback?(.pickIncludeNote) }
                case "pickBlockReference":
                    let excerpt = (dict["excerpt"] as? Bool) == true
                    DispatchQueue.main.async { callback?(.pickBlockReference(excerpt: excerpt)) }
                case "pickMediaURL":
                    DispatchQueue.main.async { callback?(.pickMediaURL) }
                case "excerptMenu":
                    if let pos = (dict["pos"] as? NSNumber)?.intValue, let nid = dict["noteId"] as? String,
                       let raw = dict["raw"] as? String {
                        func number(_ key: String) -> CGFloat { CGFloat((dict[key] as? NSNumber)?.doubleValue ?? 0) }
                        let title = dict["title"] as? String ?? ""
                        let canEdit = dict["canEdit"] as? Bool ?? false
                        let isExcerpt = dict["isExcerpt"] as? Bool ?? false
                        let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                        DispatchQueue.main.async {
                            callback?(.excerptMenu(pos: pos, noteId: nid, title: title, raw: raw, canEdit: canEdit, isExcerpt: isExcerpt, rect: rect))
                        }
                    }
                case "asideMenu":
                    if let pos = (dict["pos"] as? NSNumber)?.intValue {
                        func number(_ key: String) -> CGFloat { CGFloat((dict[key] as? NSNumber)?.doubleValue ?? 0) }
                        let position = dict["position"] as? String ?? ""
                        let color = dict["color"] as? String ?? ""
                        let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                        DispatchQueue.main.async {
                            callback?(.asideMenu(pos: pos, position: position, color: color, rect: rect))
                        }
                    }
                case "codeBlockMenu":
                    if let pos = (dict["pos"] as? NSNumber)?.intValue {
                        let settings = CodeBlockSettings(editorValues: dict["settings"] as? [String: Any] ?? [:])
                        let language = dict["language"] as? String ?? ""
                        let text = dict["text"] as? String ?? ""
                        DispatchQueue.main.async {
                            callback?(.codeBlockMenu(pos: pos, language: language, text: text, settings: settings))
                        }
                    }
                case "excerptLoadFailed":
                    DispatchQueue.main.async { callback?(.excerptLoadFailed) }
                case "noteLinkToEmbed":
                    if let from = (dict["from"] as? NSNumber)?.intValue, let href = dict["href"] as? String,
                       let nid = dict["noteId"] as? String, !nid.isEmpty {
                        let block = dict["block"] as? String ?? ""
                        let title = dict["title"] as? String ?? ""
                        DispatchQueue.main.async {
                            callback?(.noteLinkToEmbed(from: from, href: href, noteId: nid, block: block, title: title))
                        }
                    }
                case "excerptLoad":
                    if let requestId = dict["requestId"] as? String, let nid = dict["noteId"] as? String,
                       let block = dict["block"] as? String {
                        DispatchQueue.main.async { callback?(.excerptLoad(requestId: requestId, noteId: nid, block: block)) }
                    }
                case "excerptSave":
                    if let key = dict["key"] as? String, let nid = dict["noteId"] as? String,
                       let block = dict["block"] as? String, let newBlock = dict["newBlock"] as? String,
                       let html = dict["html"] as? String {
                        DispatchQueue.main.async { callback?(.excerptSave(key: key, noteId: nid, block: block, newBlock: newBlock, html: html)) }
                    }
                case "pickInlineIcon":
                    DispatchQueue.main.async { callback?(.pickInlineIcon) }
                case "resolveNoteTitle":
                    if let nid = dict["noteId"] as? String, !nid.isEmpty {
                        DispatchQueue.main.async { callback?(.resolveNoteTitle(noteId: nid)) }
                    }
                case "openNote":
                    if let nid = dict["noteId"] as? String, !nid.isEmpty {
                        DispatchQueue.main.async { callback?(.openNote(noteId: nid)) }
                    }
                case "includePreview":
                    // An embedded attachment has no note id; the stored embed says what to show.
                    let nid = dict["noteId"] as? String ?? ""
                    let rawEmbed = (dict["raw"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let previewId = dict["previewId"] as? String, !previewId.isEmpty, !nid.isEmpty || rawEmbed != nil {
                        let rawBox = (dict["boxSize"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let boxSize = rawBox.isEmpty ? "medium" : rawBox
                        DispatchQueue.main.async {
                            callback?(.includePreview(previewId: previewId, noteId: nid, boxSize: boxSize, rawEmbed: rawEmbed))
                        }
                    }
                case "renameAttachment":
                    if let aid = dict["attachmentId"] as? String, !aid.isEmpty,
                       let nid = dict["noteId"] as? String, !nid.isEmpty,
                       let title = dict["title"] as? String {
                        let pos: Int
                        if let n = dict["pos"] as? Int {
                            pos = n
                        } else if let n = dict["pos"] as? NSNumber {
                            pos = n.intValue
                        } else {
                            break
                        }
                        DispatchQueue.main.async {
                            callback?(.renameAttachment(attachmentId: aid, noteId: nid, title: title, pos: pos))
                        }
                    }
                case "editTaskStates":
                    DispatchQueue.main.async {
                        callback?(.editTaskStates)
                    }
                case "linkPreview":
                    if let requestId = dict["requestId"] as? String, !requestId.isEmpty,
                       let url = dict["url"] as? String, Self.isHTTPURLString(url) {
                        let explicit = (dict["explicit"] as? Bool) ?? ((dict["explicit"] as? NSNumber)?.boolValue ?? false)
                        DispatchQueue.main.async {
                            callback?(.linkPreview(requestId: requestId, url: url, explicit: explicit))
                        }
                    }
                case "openURL":
                    if let raw = dict["url"] as? String, let url = URL(string: raw) {
                        DispatchQueue.main.async { callback?(.openExternalURL(url)) }
                    }
                default:
                    break
                }

            default:
                break
            }
        }

        private static func dictionaryFromScriptMessageBody(_ body: Any) -> [String: Any]? {
            if let d = body as? [String: Any] { return d }
            guard let ns = body as? [AnyHashable: Any] else { return nil }
            var out: [String: Any] = [:]
            for (k, v) in ns {
                if let s = k as? String { out[s] = v }
                else if let s = k as? NSString { out[s as String] = v }
            }
            return out
        }

        func setContent(_ html: String) {
            guard editorReady, let webView else {
                pendingContent = html
                return
            }
            let iconCSS = TriliumInlineIconStyles.css(forHTML: html)
            if !iconCSS.isEmpty,
               let literal = try? JSONEncoder().encode(iconCSS),
               let cssArgument = String(data: literal, encoding: .utf8) {
                webView.evaluateJavaScript("window.editorBridge.setInlineIconStyles(\(cssArgument));") { _, error in
                    if let error { Log.api.error("Failed to set inline icon styles: \(error)") }
                }
            }
            let escaped = html
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
                .replacingOccurrences(of: "${", with: "\\${")
            webView.evaluateJavaScript("window.editorBridge.setContent(`\(escaped)`);") { _, error in
                if let error { Log.api.error("Failed to set editor content: \(error)") }
            }
        }

        func scrollToFraction(_ fraction: CGFloat) {
            guard editorReady, let webView else { return }
            let clamped = min(max(fraction, 0), 1)
            webView.evaluateJavaScript("window.editorBridge.scrollToFraction(\(clamped));") { _, error in
                if let error { Log.api.error("scrollToFraction failed: \(error)") }
            }
        }

        func insertImage(_ dataUri: String) {
            guard editorReady, let webView else {
                // The binding is cleared once handed over, so dropping it here would lose the photo.
                pendingImageInserts.append(dataUri)
                return
            }
            let escaped = dataUri
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            webView.evaluateJavaScript("window.editorBridge.insertImage('\(escaped)');") { _, error in
                if let error { Log.api.error("Failed to insert image: \(error)") }
            }
        }

        func insertAttachmentLink(noteId: String, attachmentId: String, title: String) {
            guard editorReady, let webView else {
                pendingAttachmentInsert = EditorAttachmentInsert(
                    noteId: noteId,
                    attachmentId: attachmentId,
                    title: title
                )
                return
            }
            guard let noteIdData = try? JSONSerialization.data(withJSONObject: noteId, options: [.fragmentsAllowed]),
                  let attachmentIdData = try? JSONSerialization.data(withJSONObject: attachmentId, options: [.fragmentsAllowed]),
                  let titleData = try? JSONSerialization.data(withJSONObject: title, options: [.fragmentsAllowed]),
                  let noteIdJSON = String(data: noteIdData, encoding: .utf8),
                  let attachmentIdJSON = String(data: attachmentIdData, encoding: .utf8),
                  let titleJSON = String(data: titleData, encoding: .utf8)
            else { return }
            webView.evaluateJavaScript(
                "window.editorBridge.insertAttachmentLink(\(noteIdJSON), \(attachmentIdJSON), \(titleJSON));"
            ) { _, error in
                if let error { Log.api.error("Failed to insert attachment link: \(error)") }
            }
        }

        func handlePasteFromPasteboard(mode: String) {
            switch mode {
            case "url":
                guard let url = EditorPasteboardImage.pasteboardURLString() else { return }
                insertPasteboardURL(url)
            default:
                if let payload = EditorPasteboardImage.loadPasteboardImageData() {
                    let uri = "data:\(payload.mime);base64,\(payload.data.base64EncodedString())"
                    insertImage(uri)
                } else if let file = EditorPasteboardImage.loadPasteboardFileData() {
                    onPasteFile?(file.data, file.filename, file.mime)
                } else {
                    pastePlainFallbackFromPasteboard()
                }
            }
        }

        func insertPasteboardURL(_ url: String) {
            guard editorReady, let webView else { return }
            let script = "window.editorBridge.insertPasteboardURL(\(Self.jsJSONString(url)));"
            webView.evaluateJavaScript(script) { _, error in
                if let error { Log.api.error("insertPasteboardURL failed: \(error)") }
            }
        }

        func pastePlainFallbackFromPasteboard() {
            guard editorReady, let webView else { return }
            let plain = EditorPasteboardImage.pasteboardPlainText() ?? ""
            if case .note(let noteId, let target) = TriliumAppLink(plain.trimmingCharacters(in: .whitespacesAndNewlines)) {
                onEditorBridgeRequest?(.pasteNoteLink(noteId: noteId, target: target))
                return
            }
            let html = EditorPasteboardImage.pasteboardHTML() ?? ""
            let script = "window.editorBridge.pastePlainFallback(\(Self.jsJSONString(plain)), \(Self.jsJSONString(html)));"
            webView.evaluateJavaScript(script) { _, error in
                if let error { Log.api.error("pastePlainFallback failed: \(error)") }
            }
        }

        @available(iOS 16.0, *)
        fileprivate func augmentEditorMenu(_ builder: UIMenuBuilder) {
            guard builder.system == .main else { return }
            guard EditorPasteboardImage.pasteboardHasAmbiguousImageAndURL() else { return }
            let title = String(localized: "Paste URL", comment: "Edit menu: paste image URL string instead of embedding bitmap")
            let action = UIAction(title: title) { [weak self] _ in
                self?.handlePasteFromPasteboard(mode: "url")
            }
            builder.insertChild(
                UIMenu(title: "", options: .displayInline, children: [action]),
                atEndOfMenu: .standardEdit
            )
        }

        /// An absolute http(s) URL with a host: the only kind a link preview may point at or open.
        static func isHTTPURLString(_ value: String) -> Bool {
            guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty
            else { return false }
            return true
        }

        private static func jsJSONString(_ value: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "''"
            }
            return encoded
        }

        func getContent(completion: @escaping (String?) -> Void) {
            guard editorReady, let webView else { completion(nil); return }
            webView.evaluateJavaScript("window.editorBridge.getContent()") { result, _ in
                completion(result as? String)
            }
        }

        func startKeyboardToolbarGapTracking() {
            guard keyboardToolbarGapObservers.isEmpty else { return }
            let center = NotificationCenter.default
            keyboardToolbarGapObservers.append(
                center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
                    let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    MainActor.assumeIsolated {
                        self?.syncKeyboardToolbarGap(keyboardFrameEnd: frame)
                        self?.reportHoldsKeyboard(keyboardFrameEnd: frame)
                    }
                }
            )
            keyboardToolbarGapObservers.append(
                center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.setKeyboardToolbarGap(0)
                        self?.reportHoldsKeyboard(keyboardFrameEnd: nil)
                    }
                }
            )
        }

        func stopKeyboardToolbarGapTracking() {
            keyboardToolbarGapObservers.forEach { NotificationCenter.default.removeObserver($0) }
            keyboardToolbarGapObservers.removeAll()
            guard let webView, editorReady else { return }
            webView.evaluateJavaScript("window.editorBridge.setKeyboardToolbarGap(0)", completionHandler: nil)
        }

        private func syncKeyboardToolbarGap(keyboardFrameEnd: CGRect?) {
            guard let webView, let frame = keyboardFrameEnd else { return }
            let keyboardInWebView = webView.convert(frame, from: nil)
            let overlap = webView.bounds.intersection(keyboardInWebView).height
            let gap = overlap > Self.keyboardOverlapThreshold ? Self.keyboardToolbarGapPoints : 0
            setKeyboardToolbarGap(gap)
        }

        private func setKeyboardToolbarGap(_ gapPoints: CGFloat) {
            let clamped = max(0, min(32, gapPoints))
            guard editorReady, let webView else {
                pendingKeyboardToolbarGapPoints = clamped
                return
            }
            let px = Int(clamped.rounded())
            webView.evaluateJavaScript("window.editorBridge.setKeyboardToolbarGap(\(px))") { _, error in
                if let error { Log.api.error("setKeyboardToolbarGap failed: \(error)") }
            }
        }

        private func setFloatingChipScrollClearance(_ points: CGFloat) {
            let px = Int(max(0, points).rounded())
            guard editorReady, let webView else { return }
            webView.evaluateJavaScript("window.editorBridge.setFloatingChipScrollClearance(\(px))") { _, error in
                if let error { Log.api.error("setFloatingChipScrollClearance failed: \(error)") }
            }
        }

        private func setInsertToolsAtTop(_ atTop: Bool) {
            appliedInsertToolsAtTop = atTop
            guard editorReady, let webView else { return }
            let js = atTop ? "true" : "false"
            webView.evaluateJavaScript("window.editorBridge.setInsertToolsAtTop(\(js))") { _, error in
                if let error { Log.api.error("setInsertToolsAtTop failed: \(error)") }
            }
        }

        private func setSaveButtonHidden(_ hidden: Bool) {
            guard editorReady, let webView else { return }
            appliedHidesSaveButton = hidden
            webView.evaluateJavaScript("window.editorBridge.setSaveButtonHidden(\(hidden ? "true" : "false"))") { _, error in
                if let error { Log.api.error("setSaveButtonHidden failed: \(error)") }
            }
        }

        private func setTaskStates(_ config: TaskStateWebConfig) {
            guard editorReady, let webView,
                  let cssLiteral = try? JSONEncoder().encode(config.css),
                  let css = String(data: cssLiteral, encoding: .utf8)
            else { return }
            appliedTaskStates = config
            webView.evaluateJavaScript("window.editorBridge.setTaskStates(\(config.json), \(css))") { _, error in
                if let error { Log.api.error("setTaskStates failed: \(error)") }
            }
        }

        private func setLinkPreviews(_ support: LinkPreviewSupport) {
            guard editorReady, let webView else { return }
            appliedLinkPreviews = support
            let script = "window.editorBridge.setLinkPreviewSupport(\(support.available), \(support.auto))"
            webView.evaluateJavaScript(script) { _, error in
                if let error { Log.api.error("setLinkPreviewSupport failed: \(error)") }
            }
        }

        /// Hands the loaded note, as the editor serializes it, to `onContentLoaded`. Waits two frames because
        /// table captions are put back a frame after `setContent`.
        private func reportLoadedContent() {
            guard onContentLoaded != nil, let webView else { return }
            let js = """
            return await new Promise(function (resolve) {
              requestAnimationFrame(function () {
                requestAnimationFrame(function () {
                  try { resolve(window.editorBridge.getContent()); } catch (e) { resolve(null); }
                });
              });
            });
            """
            webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { [weak self] result in
                guard case .success(let value) = result, let html = value as? String else { return }
                self?.hasReportedLoadedContent = true
                self?.onContentLoaded?(html)
            }
        }

        // MARK: Web content process ended

        /// iOS ends a web view's content process to free memory, often while the app is in the background. Left to
        /// WebKit, the page reloads and this editor shows the note as it was when editing began; the next save then
        /// puts that back on the server over the edits (issue #26). Reload here instead and restore `latestHTML`.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            editorReady = false
            // The table toolbar went with the page; while it was showing, the floating save button was hidden.
            let tableTools = onTableToolsVisibilityChanged
            DispatchQueue.main.async { tableTools?(false) }
            isRecovering = true
            processRecovery.pageProcessEnded { [weak webView] in
                guard let webView, let fileURL = Bundle.main.url(forResource: "editor", withExtension: "html") else { return }
                webView.loadFileURL(fileURL, allowingReadAccessTo: Bundle.main.bundleURL)
            }
        }

        /// Same rule as read-only `HTMLNoteView`: `#/<id>` or `#root/…/<id>` → last path segment (query stripped).
        private static func noteIdFromTriliumHashLink(url: URL) -> String? {
            TriliumHashLinkNavigation.parse(url: url)?.noteId
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url
            else { return .allow }

            if url.scheme?.lowercased() == "triliuminclude", url.host?.lowercased() == "file" {
                let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let segs = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
                if let nid = segs.first, !nid.isEmpty {
                    let callback = onEditorBridgeRequest
                    DispatchQueue.main.async { callback?(.openNote(noteId: nid)) }
                    return .cancel
                }
            }

            if let ref = TriliumAttachmentURLParser.entityReference(from: url),
               ref.routeType == "attachments" {
                return .cancel
            }

            let urlString = url.absoluteString
            if urlString.contains("#/") || urlString.localizedCaseInsensitiveContains("#root/") {
                if let parsed = TriliumHashLinkNavigation.parse(url: url),
                   parsed.viewMode == "attachments",
                   parsed.attachmentId != nil {
                    return .cancel
                }
                if let noteId = Self.noteIdFromTriliumHashLink(url: url), !noteId.isEmpty {
                    let callback = onEditorBridgeRequest
                    DispatchQueue.main.async { callback?(.openNote(noteId: noteId)) }
                    return .cancel
                }
            }

            let callback = onEditorBridgeRequest
            DispatchQueue.main.async { callback?(.openExternalURL(url)) }
            return .cancel
        }
    }
}

extension UIColor {
    /// Must stay in sync with `editor.html` `:root` / `@media (prefers-color-scheme: dark)`.
    static var trinoteEditorCanvas: UIColor {
        UIColor { traitCollection in
            switch traitCollection.userInterfaceStyle {
            case .dark:
                return UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1) // #1c1c1e
            default:
                return UIColor(red: 1, green: 1, blue: 1, alpha: 1) // #ffffff
            }
        }
    }
}
