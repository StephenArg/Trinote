import UIKit

/// Opens a link found in a note, a file, a chat or a notification: one rule for all of them. Notes are shared and
/// imported, so a link can come from anyone, and iOS opens whatever app claims its scheme.
enum ExternalLink {
    enum Route: Equatable {
        /// Opens at once: the schemes Trilium's desktop app opens.
        case open
        /// Another app's own scheme (`things:`, `shortcuts:`): opens once the person agrees.
        case ask
        /// A `trilium://` link, shown here.
        case inApp(TriliumAppLink)
        /// Never opens: it runs code, reads files, or signs in somewhere just by being opened.
        case refuse
    }

    /// Trilium's `SHELL_OPEN_EXTERNAL_PROTOCOLS`, without `trilium` itself.
    private static let trusted: Set<String> = [
        "http", "https", "ftp", "ftps", "mailto", "evernote", "facetime", "gemini", "git", "gopher", "imap", "irc", "irc6",
        "jabber", "lastfm", "magnet", "message", "mumble", "nfs", "onenote", "pop", "rmi", "s3", "sftp", "skype", "sms",
        "spotify", "steam", "svn", "udp", "vlc", "vnc", "ws", "wss", "xmpp", "jdbc", "slack", "tel", "zotero", "geo",
        "logseq", "mid", "obsidian", "bookends", "highlights", "callto", "cid",
    ]
    /// What Trilium never hands to the system, what only means something to a web page, and Trinote's own scheme, which
    /// its widgets and share sheet use.
    private static let refused: Set<String> = [
        "file", "data", "smb", "ldap", "ldaps", "jar", "view-source", "javascript", "vbscript", "about", "blob",
        "trinote", "trinote-img", "triliuminclude", "applewebdata",
    ]

    static func route(_ url: URL) -> Route {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .refuse }
        if scheme == TriliumAppLink.scheme { return TriliumAppLink(url).map(Route.inApp) ?? .refuse }
        if trusted.contains(scheme) { return .open }
        return refused.contains(scheme) ? .refuse : .ask
    }

    @MainActor
    static func open(_ url: URL) {
        switch route(url) {
        case .open:
            UIApplication.shared.open(url)
        case .ask:
            askToOpen(url)
        case .inApp(let link):
            AppState.current?.openAppLink(link)
        case .refuse:
            Log.ui.info("Not opened: a link with the scheme \(url.scheme ?? "none")")
        }
    }

    @MainActor
    private static func askToOpen(_ url: URL) {
        let text = url.absoluteString
        let alert = UIAlertController(
            title: String(localized: "Open This Link?", comment: "Alert before a link with another app's own scheme (things:, shortcuts:) opens"),
            message: text.count > 200 ? text.prefix(200) + "…" : text,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Open", comment: "Include note open button"), style: .default) { _ in
            UIApplication.shared.open(url)
        })
        NavigationControllerFinder.topViewController()?.present(alert, animated: true)
    }
}
