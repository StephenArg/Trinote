import Foundation

// What Trinote's widgets show (issue #49), as the app writes it into the App Group and the widget extension reads it.
// The extension has no access to the notes themselves: the app keeps these copies up to date.

/// A note the widget and control pickers offer.
struct NoteWidgetDirectoryEntry: Codable, Hashable, Sendable {
    let noteId: String
    let profileId: String
    let title: String
    /// Where it is: its parent's title.
    let location: String?
    /// The SF Symbol of its type.
    let symbol: String
}

/// The notes the pickers offer: favorites, then recent notes, then the rest, newest first.
struct NoteWidgetDirectory: Codable, Sendable {
    var entries: [NoteWidgetDirectoryEntry]
    /// The server's name, shown under a note's title when more than one server is signed in.
    var serverName: String?

    static let empty = NoteWidgetDirectory(entries: [], serverName: nil)
}

/// One line of a note's preview.
struct NoteWidgetLine: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case paragraph
        case heading
        case bullet
        case todo
    }

    let kind: Kind
    let text: String
    /// A to-do item's state; nil for other lines.
    var isChecked: Bool?
    /// How deep a list item sits (0 at the top).
    var level: Int = 0
    /// A numbered list item's number ("3."); bullets draw a dot.
    var marker: String?
    /// A to-do item's place among the note's to-do items, counting from 0 in the order they're written (empty ones
    /// too): what a tick in the widget changes. Nil for other lines, and in copies written before ticking existed.
    var todoIndex: Int?
}

/// A to-do item ticked or unticked in a widget, for the app to write into the note.
struct NoteWidgetTodoToggle: Codable, Hashable, Sendable {
    let profileId: String
    let noteId: String
    /// The item's `NoteWidgetLine.todoIndex`.
    let todoIndex: Int
    /// The item's text as the widget showed it: the item is found by it when the note changed meanwhile.
    let text: String
    /// Ticked (true) or unticked.
    let isChecked: Bool
}

/// The widgets' kinds, shared by the app (which reloads them) and the extension (which declares them).
enum NoteWidgetKinds {
    static let note = "com.trinote.widget.note"
    static let openNoteControl = "com.trinote.control.open-note"
}

/// A note as a widget shows it.
struct NoteWidgetSnapshot: Codable, Hashable, Sendable {
    enum State: String, Codable, Sendable {
        /// The preview lines are the note's text.
        case content
        /// A note of a type without text to show (a drawing, a picture, a file…): its type label stands in.
        case noText
        /// A protected note: nothing of it is written outside the app.
        case protected
        /// No longer on this device (deleted, or its server signed out).
        case unavailable
    }

    let noteId: String
    let profileId: String
    let title: String
    let symbol: String
    /// The note's type, as the app names it ("Text", "Canvas", …).
    let typeLabel: String
    let state: State
    let lines: [NoteWidgetLine]
    let updatedAt: Date

    /// The copy with `toggle` shown: what the widget draws until the app has written the tick into the note.
    func applying(_ toggle: NoteWidgetTodoToggle) -> NoteWidgetSnapshot {
        var lines = self.lines
        guard let index = lines.firstIndex(where: { $0.todoIndex == toggle.todoIndex }) else { return self }
        lines[index].isChecked = toggle.isChecked
        return NoteWidgetSnapshot(
            noteId: noteId, profileId: profileId, title: title, symbol: symbol, typeLabel: typeLabel, state: state,
            lines: lines, updatedAt: updatedAt
        )
    }

    /// The same note and content, whenever it was written: what decides whether the widget must be redrawn.
    func hasSameContent(as other: NoteWidgetSnapshot) -> Bool {
        noteId == other.noteId && profileId == other.profileId && title == other.title && symbol == other.symbol
            && typeLabel == other.typeLabel && state == other.state && lines == other.lines
    }
}
