import Foundation

/// Trilium's Archive: the note's own `#archived` label, which leaves it out of searches, collections and maps.
enum NoteArchiving {
    static let labelName = "archived"

    /// The menu item's title for a note that is archived, or not.
    static func menuTitle(isArchived: Bool) -> String {
        isArchived
            ? String(localized: "Unarchive", comment: "Menu item: take an archived note out of the archive")
            : String(localized: "Archive", comment: "Menu item (verb): archive this note, which leaves it out of searches and collections")
    }

    static func menuSystemImage(isArchived: Bool) -> String { isArchived ? "tray.and.arrow.up" : "archivebox" }

    /// Writes the label and refreshes the cached copy of the note.
    @MainActor
    static func setArchived(_ isArchived: Bool, noteId: String, appState: AppState) async throws {
        guard appState.isOnline, let client = appState.client, let profileId = appState.activeProfile?.id else {
            throw APIError.networkUnavailable
        }
        let serverId = appState.serverNoteId(for: noteId)
        try await client.changeNoteAttributes(noteId: serverId, [.label(labelName, isArchived ? "" : nil)])
        let fresh = try await client.getNote(serverId)
        let persistence = PersistenceManager.shared
        try? persistence.cacheNoteIfAllowed(from: fresh, serverProfileId: profileId, policy: CacheExclusionPolicy())
        try? persistence.pruneCachedAttributes(
            noteId: serverId, keeping: Set(fresh.attributes.map(\.attributeId)), serverProfileId: profileId
        )
        try? persistence.commitBatch()
    }
}

extension NoteItem {
    /// Whether the note itself is archived; one under an archived note may count as archived too.
    var hasOwnArchivedLabel: Bool {
        attributes.contains { $0.type == .label && $0.noteId == noteId && $0.name == NoteArchiving.labelName }
    }
}
