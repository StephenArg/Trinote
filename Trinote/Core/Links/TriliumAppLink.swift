import Foundation

/// A `trilium://` link, which opens a note, a search or a day of the journal in the Trilium app someone uses (Trilium
/// v0.109's `app_links.ts`). It comes from outside and carries no server: it only navigates, on the server in use, and
/// never changes a note.
enum TriliumAppLink: Equatable, Sendable {
    /// `trilium://notes/<note id or path>`, with the place in the note its query names.
    case note(noteId: String, target: NoteJumpTarget?)
    /// `trilium://search?q=…`.
    case search(String)
    /// `trilium://calendar/days/today`.
    case today
    /// `trilium://calendar/days/YYYY-MM-DD`.
    case day(String)

    static let scheme = "trilium"
    /// The longest search, block, heading or bookmark.
    private static let maxParameterLength = 1024

    init?(_ url: URL) {
        self.init(url.absoluteString)
    }

    init?(_ link: String) {
        guard let match = link.wholeMatch(of: /(?<scheme>[A-Za-z][A-Za-z0-9+.\-]*):\/\/(?<host>[^\/?#]*)(?<path>[^?#]*)(?:\?(?<query>[^#]*))?(?:#.*)?/),
              match.scheme.lowercased() == Self.scheme else { return nil }
        let segments = match.path.split(separator: "/").map(String.init)
        var parameters: [String: String] = [:]
        for pair in (match.query ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let name = Self.decoded(parts[0])
            if parameters[name] == nil { parameters[name] = parts.count > 1 ? Self.decoded(parts[1]) : "" }
        }

        switch match.host.lowercased() {
        case "notes":
            guard let noteId = segments.last, segments.allSatisfy(Self.isEntityId) else { return nil }
            self = .note(noteId: noteId, target: Self.target(parameters))
        case "search":
            let query = parameters["q"] ?? ""
            guard segments.isEmpty, Self.isPlain(query) else { return nil }
            self = .search(query)
        case "calendar":
            guard segments.count == 2, segments[0] == "days" else { return nil }
            if segments[1].lowercased() == "today" {
                self = .today
            } else if Self.isDate(segments[1]) {
                self = .day(segments[1])
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    /// The link to a note, or `nil` for one the server hasn't given an id yet.
    static func link(toNote noteId: String) -> String? {
        isEntityId(noteId) && !noteId.isOfflineLocalNoteId ? "\(scheme)://notes/\(noteId)" : nil
    }

    /// The link Trilium stores inside a note for the same place: `#root/<note id>?block=…`.
    static func noteHref(noteId: String, target: NoteJumpTarget?) -> String {
        var query: [(String, String)] = []
        if let block = target?.block { query.append(("block", block)) }
        if let heading = target?.heading { query.append(("heading", heading)) }
        if let bookmark = target?.bookmark { query.append(("bookmark", bookmark)) }
        if let page = target?.page { query.append(("page", String(page))) }
        if let attachmentId = target?.attachmentId { query += [("viewMode", "attachments"), ("attachmentId", attachmentId)] }
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        let text = query.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? $0.1)" }.joined(separator: "&")
        return "#root/\(noteId)" + (text.isEmpty ? "" : "?" + text)
    }

    static var copyTitle: String { String(localized: "Copy Link to Note", comment: "Note and tree menus: copies a trilium:// link") }

    private static func target(_ parameters: [String: String]) -> NoteJumpTarget? {
        func value(_ name: String) -> String? {
            parameters[name].flatMap { !$0.isEmpty && isPlain($0) ? $0 : nil }
        }
        var target = NoteJumpTarget()
        target.block = value("block").flatMap { $0.wholeMatch(of: /[A-Za-z0-9_\-]+(?::[A-Za-z0-9_\-]+)?/) == nil ? nil : $0 }
        target.heading = value("heading")
        target.bookmark = value("bookmark")
        target.page = value("page").flatMap { $0.wholeMatch(of: /[1-9][0-9]{0,5}/) == nil ? nil : Int($0) }
        if parameters["viewMode"] == "attachments" { target.attachmentId = value("attachmentId").flatMap { isEntityId($0) ? $0 : nil } }
        return target == NoteJumpTarget() ? nil : target
    }

    private static func decoded(_ text: String) -> String {
        let spaced = text.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    private static func isPlain(_ text: String) -> Bool {
        text.utf16.count <= maxParameterLength && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func isEntityId(_ text: String) -> Bool {
        (4...128).contains(text.utf8.count) && text.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95
        }
    }

    /// Whether `text` is a day of the calendar written `YYYY-MM-DD`.
    private static func isDate(_ text: String) -> Bool {
        guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter.date(from: text).map(formatter.string(from:)) == text
    }
}
