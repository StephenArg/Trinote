import AppIntents
import Foundation

/// A note the widgets, the control and Open Note can point at. The pickers read the list the app writes into the App
/// Group (`NoteWidgetDirectory`), so they work inside the widget extension, which can't read the notes themselves.
struct WidgetNoteEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Note", comment: "Widget and Shortcuts parameter type: a Trilium note")
    )
    static let defaultQuery = WidgetNoteQuery()

    /// `<server>/<note>`: the same note id can be on two servers.
    let id: String
    let profileId: String
    let noteId: String
    let title: String
    let location: String?
    let symbol: String

    init(profileId: String, noteId: String, title: String, location: String?, symbol: String) {
        self.id = Self.id(profileId: profileId, noteId: noteId)
        self.profileId = profileId
        self.noteId = noteId
        self.title = title
        self.location = location
        self.symbol = symbol
    }

    init(_ entry: NoteWidgetDirectoryEntry) {
        self.init(profileId: entry.profileId, noteId: entry.noteId, title: entry.title, location: entry.location, symbol: entry.symbol)
    }

    static func id(profileId: String, noteId: String) -> String {
        "\(profileId)/\(noteId)"
    }

    var displayRepresentation: DisplayRepresentation {
        if let location, !location.isEmpty {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(location)", image: .init(systemName: symbol))
        }
        return DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }
}

struct WidgetNoteQuery: EntityStringQuery {
    static let resultLimit = 60

    func entities(for identifiers: [String]) async throws -> [WidgetNoteEntity] {
        let store = NoteWidgetStore()
        let byId = Dictionary(
            store.readDirectory().entries.map { (WidgetNoteEntity.id(profileId: $0.profileId, noteId: $0.noteId), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return identifiers.compactMap { identifier in
            if let entry = byId[identifier] { return WidgetNoteEntity(entry) }
            // A note the list no longer offers (it holds the newest notes only) still shows while it has a copy.
            let parts = identifier.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, let snapshot = store.readSnapshot(profileId: parts[0], noteId: parts[1]) else { return nil }
            return WidgetNoteEntity(profileId: parts[0], noteId: parts[1], title: snapshot.title, location: nil, symbol: snapshot.symbol)
        }
    }

    func entities(matching string: String) async throws -> [WidgetNoteEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedEntities() }
        return Self.matching(query, in: NoteWidgetStore().readDirectory().entries)
    }

    func suggestedEntities() async throws -> [WidgetNoteEntity] {
        NoteWidgetStore().readDirectory().entries.prefix(Self.resultLimit).map(WidgetNoteEntity.init)
    }

    /// Notes whose title holds `query`, ignoring case and accents, in the list's order (favorites and recent first).
    static func matching(_ query: String, in entries: [NoteWidgetDirectoryEntry]) -> [WidgetNoteEntity] {
        var found: [WidgetNoteEntity] = []
        for entry in entries where entry.title.localizedStandardContains(query) {
            found.append(WidgetNoteEntity(entry))
            if found.count == resultLimit { break }
        }
        return found
    }
}
