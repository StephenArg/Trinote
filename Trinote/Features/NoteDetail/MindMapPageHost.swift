import WebKit

/// Where a link on a mind map leads, after Trilium's `getNodeLinkHref`: to a note (`#root/…`) or to an address, where a
/// bare host (`example.com`) means `https`.
enum MindMapLink {
    static func target(of link: String) -> CanvasLink? {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let target = CanvasLink(link) {
            // In `example.com:8080` the host would pass for a scheme.
            guard case .other(let url) = target, url.scheme?.contains(".") == true else { return target }
        }
        guard let url = URL(string: "https://" + link), url.host()?.contains(".") == true else { return nil }
        return .other(url)
    }
}

/// What both mind map pages (`mindmap-common.js`) ask of the app: how to draw the icons on the nodes, the titles of
/// linked notes, and opening links.
@MainActor
final class MindMapPageHost: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    private enum Message {
        static let openLink = "mindmapOpenLink"
        static let icons = "mindmapIcons"
        static let noteTitle = "mindmapNoteTitle"
    }

    var openNote: (_ noteId: String) -> Void = { _ in }
    var noteTitle: (_ noteId: String) async -> String? = { _ in nil }

    func install(in controller: WKUserContentController) {
        controller.add(self, name: Message.openLink)
        controller.addScriptMessageHandler(self, contentWorld: .page, name: Message.icons)
        controller.addScriptMessageHandler(self, contentWorld: .page, name: Message.noteTitle)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let link = message.body as? String else { return }
        switch MindMapLink.target(of: link) {
        case .note(let noteId): openNote(noteId)
        case .other(let url): ExternalLink.open(url)
        case nil: Log.ui.info("Not opened: a link on a mind map that leads nowhere")
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        switch message.name {
        case Message.icons:
            let styles = Self.iconStyles(for: message.body as? [String] ?? [])
            replyHandler(["classes": styles.classes, "css": styles.css], nil)
        case Message.noteTitle:
            guard let noteId = message.body as? String else { return replyHandler(nil, nil) }
            Task { replyHandler(await noteTitle(noteId), nil) }
        default:
            replyHandler(nil, nil)
        }
    }

    /// Those of `icons` that are icons of a pack, by Trilium's rule (a known pack's prefix and one name), and the styles
    /// that draw them. The others are emoji or words, and stay as they are.
    static func iconStyles(for icons: [String]) -> (classes: [String], css: String) {
        let classes = icons.filter { icon in
            let parts = icon.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty else { return false }
            return parts[0] == IconPackBootstrapParser.bundledPrefix || IconPackRegistry.shared.pack(prefix: parts[0]) != nil
        }
        let html = classes.map { "<span class=\"tn-icon \($0)\"></span>" }.joined()
        return (classes, TriliumInlineIconStyles.css(forHTML: html))
    }
}
