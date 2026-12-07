import AppIntents
import Foundation
import SwiftData

// The Workspace and Note pickers of Trinote's Shortcuts actions. They read the notes synced to this device, so they
// work offline and without the app's window.

// MARK: - Workspace

/// A `#workspace` note, as the tree's Workspaces menu lists them.
struct WorkspaceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Workspace", comment: "Shortcuts parameter type: a Trilium workspace note")
    )
    static let defaultQuery = WorkspaceEntityQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct WorkspaceEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WorkspaceEntity] {
        let wanted = Set(identifiers)
        return try await ShortcutNotePicker.workspaces().filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WorkspaceEntity] {
        try await ShortcutNotePicker.workspaces()
    }
}

// MARK: - Note

/// A text note to append to.
struct NoteEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Note", comment: "Shortcuts parameter type: a Trilium note")
    )
    static let defaultQuery = NoteEntityQuery()

    let id: String
    let title: String
    /// Where it is: its parent's title.
    let location: String?

    var displayRepresentation: DisplayRepresentation {
        if let location {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(location)")
        }
        return DisplayRepresentation(title: "\(title)")
    }
}

struct NoteEntityQuery: EntityStringQuery {
    /// Append to Note's Workspace narrows the list to that workspace's notes.
    @IntentParameterDependency<AppendToNoteIntent>(\.$workspace)
    var appendToNote

    func entities(for identifiers: [String]) async throws -> [NoteEntity] {
        try await ShortcutNotePicker.notes(ids: identifiers)
    }

    func entities(matching string: String) async throws -> [NoteEntity] {
        try await ShortcutNotePicker.notes(matching: string, workspaceNoteId: appendToNote?.workspace.id)
    }

    func suggestedEntities() async throws -> [NoteEntity] {
        try await ShortcutNotePicker.suggestedNotes(workspaceNoteId: appendToNote?.workspace.id)
    }
}

// MARK: - Lookup

/// The synced notes behind the pickers.
@MainActor
enum ShortcutNotePicker {
    static let resultLimit = 50

    static func workspaces() async throws -> [WorkspaceEntity] {
        guard let profileId = try? await ShortcutSession.activeProfileId() else { return [] }
        return HoistWorkspaces.cached(
            profileId: profileId,
            protectedSessionActive: ProtectedNotesKey.shared.hasKey
        ).map { WorkspaceEntity(id: $0.noteId, title: $0.title) }
    }

    static func notes(ids: [String]) async throws -> [NoteEntity] {
        guard let profileId = try? await ShortcutSession.activeProfileId() else { return [] }
        let persistence = PersistenceManager.shared
        let found = (try? persistence.fetchCachedNotes(ids: ids, serverProfileId: profileId)) ?? [:]
        return ids.compactMap { found[$0] }.map { entity(for: $0, profileId: profileId, persistence: persistence) }
    }

    /// Text notes whose title contains `text` (protected ones only while their titles can be read), or the note with
    /// that exact ID, which is how a locked protected note can be picked.
    static func notes(matching text: String, workspaceNoteId: String?) async throws -> [NoteEntity] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedNotes(workspaceNoteId: workspaceNoteId) }
        guard let profileId = try? await ShortcutSession.activeProfileId() else { return [] }
        return notes(matching: query, workspaceNoteId: workspaceNoteId, profileId: profileId)
    }

    static func notes(
        matching query: String,
        workspaceNoteId: String?,
        profileId: String,
        persistence: PersistenceManager = .shared
    ) -> [NoteEntity] {
        var candidates: [CachedNote] = []
        if let exact = try? persistence.fetchCachedNote(id: query, serverProfileId: profileId) {
            candidates.append(exact)
        }
        candidates += (try? persistence.fetchCachedNotes(titleContaining: query, serverProfileId: profileId, limit: 400)) ?? []
        candidates += persistence.protectedNotesWithReadableTitle(containing: query, serverProfileId: profileId)
        return entities(from: candidates, workspaceNoteId: workspaceNoteId, profileId: profileId, persistence: persistence)
    }

    /// Recently opened text notes; with a workspace, its notes when none of the recent ones are in it.
    static func suggestedNotes(workspaceNoteId: String?) async throws -> [NoteEntity] {
        guard let profileId = try? await ShortcutSession.activeProfileId() else { return [] }
        let persistence = PersistenceManager.shared
        let recentIds = ((try? persistence.fetchRecentNotes(serverProfileId: profileId, limit: 100)) ?? []).map(\.noteId)
        let recent = (try? persistence.fetchCachedNotes(ids: recentIds, serverProfileId: profileId)) ?? [:]
        var results = entities(
            from: recentIds.compactMap { recent[$0] },
            workspaceNoteId: workspaceNoteId,
            profileId: profileId,
            persistence: persistence
        )
        if results.isEmpty, let workspaceNoteId {
            let subtree = persistence.cachedSubtreeNoteIdsInOrder(rootNoteId: workspaceNoteId, serverProfileId: profileId)
            let notes = (try? persistence.fetchCachedNotes(ids: Array(subtree.prefix(400)), serverProfileId: profileId)) ?? [:]
            results = entities(
                from: subtree.prefix(400).compactMap { notes[$0] },
                workspaceNoteId: workspaceNoteId,
                profileId: profileId,
                persistence: persistence
            )
        }
        return results
    }

    /// Text notes only, without system notes, inside the workspace when one is given, once each, at most
    /// `resultLimit`.
    private static func entities(
        from notes: [CachedNote],
        workspaceNoteId: String?,
        profileId: String,
        persistence: PersistenceManager
    ) -> [NoteEntity] {
        let workspace = workspaceNoteId.map { persistence.cachedSubtreeNoteIds(rootNoteId: $0, serverProfileId: profileId) }
        var seen = Set<String>()
        var results: [NoteEntity] = []
        for note in notes where note.noteType == "text" && !note.noteId.hasPrefix("_") {
            if let workspace, !workspace.contains(note.noteId) { continue }
            guard seen.insert(note.noteId).inserted else { continue }
            results.append(entity(for: note, profileId: profileId, persistence: persistence))
            if results.count >= resultLimit { break }
        }
        return results
    }

    private static func entity(for note: CachedNote, profileId: String, persistence: PersistenceManager) -> NoteEntity {
        let parent = note.parentNoteIds.first.flatMap { parentId -> CachedNote? in
            guard parentId != "none" else { return nil }
            return try? persistence.fetchCachedNote(id: parentId, serverProfileId: profileId)
        }
        return NoteEntity(id: note.noteId, title: note.readableTitle, location: parent?.readableTitle)
    }
}

extension PersistenceManager {
    /// Protected notes whose readable title contains `text`; none while protected notes are locked (their titles are
    /// stored encrypted).
    func protectedNotesWithReadableTitle(containing text: String, serverProfileId: String) -> [CachedNote] {
        guard ProtectedNotesKey.shared.hasKey else { return [] }
        let profileId = serverProfileId
        let rows = (try? context.fetch(FetchDescriptor<CachedNote>(
            predicate: #Predicate { $0.serverProfileId == profileId && $0.isProtected == true }
        ))) ?? []
        return rows.filter { $0.hasReadableTitle && $0.readableTitle.localizedStandardContains(text) }
    }
}
