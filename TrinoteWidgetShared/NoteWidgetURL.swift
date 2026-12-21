import Foundation

/// `trinote://open-note?profile=<server>&note=<note>`: what a note widget opens when tapped.
enum NoteWidgetURL {
    static let scheme = "trinote"
    static let host = "open-note"

    static func url(profileId: String, noteId: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "profile", value: profileId),
            URLQueryItem(name: "note", value: noteId),
        ]
        return components.url
    }

    /// The server and note of an open-note URL; nil for any other URL.
    static func parse(_ url: URL) -> (profileId: String, noteId: String)? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let noteId = items.first(where: { $0.name == "note" })?.value, !noteId.isEmpty
        else { return nil }
        let profileId = items.first(where: { $0.name == "profile" })?.value ?? ""
        return (profileId, noteId)
    }
}
