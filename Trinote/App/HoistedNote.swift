import Foundation

/// The hoisted note (Trilium's "Hoist note"), kept per server profile: the tree, pickers, journal, inbox, templates
/// and search start at it until the user goes back to All Notes. Nothing stored means nothing is hoisted.
enum HoistedNoteStore {
    private static func key(profileId: String) -> String {
        "trinote.hoistedNote." + profileId
    }

    static func load(profileId: String, defaults: UserDefaults = .standard) -> NoteReference? {
        guard let data = defaults.data(forKey: key(profileId: profileId)) else { return nil }
        return try? JSONDecoder().decode(NoteReference.self, from: data)
    }

    static func save(_ note: NoteReference, profileId: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(note) else { return }
        defaults.set(data, forKey: key(profileId: profileId))
    }

    static func remove(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileId: profileId))
    }

    /// A note made offline got its server id: stay hoisted on it.
    static func remapOfflineId(from: String, to: String, profileId: String, defaults: UserDefaults = .standard) {
        guard let hoisted = load(profileId: profileId, defaults: defaults), hoisted.noteId == from else { return }
        save(NoteReference(noteId: to, title: hoisted.title), profileId: profileId, defaults: defaults)
    }
}

extension AppState {
    /// The hoisted note's id, or nil when the whole tree is shown.
    var hoistedNoteId: String? { hoistedNote?.noteId }

    /// Hoists `noteId` for the active server; the tree rebuilds on it at once.
    func hoist(noteId: String, title: String) {
        guard let profileId = activeProfile?.id, noteId != TriliumTreeConstants.rootNoteId else { return }
        let title = PersistenceManager.shared.storableTitle(title, noteId: noteId, serverProfileId: profileId)
        let reference = NoteReference(noteId: noteId, title: title)
        HoistedNoteStore.save(reference, profileId: profileId)
        hoistedNote = reference
    }

    /// Back to All Notes.
    func unhoist() {
        if let profileId = activeProfile?.id { HoistedNoteStore.remove(profileId: profileId) }
        hoistedNote = nil
    }

    /// Keeps the remembered title current (shown in pickers, search scope and the Workspaces menu).
    func refreshHoistedNoteTitle(noteId: String, title: String) {
        guard let profileId = activeProfile?.id, let current = hoistedNote, current.noteId == noteId else { return }
        let title = PersistenceManager.shared.storableTitle(title, noteId: noteId, serverProfileId: profileId)
        guard !title.isEmpty, current.title != title else { return }
        let reference = NoteReference(noteId: noteId, title: title)
        HoistedNoteStore.save(reference, profileId: profileId)
        hoistedNote = reference
    }

    /// Unhoists when the hoisted note was found missing (deleted on the server, or its content is gone).
    func unhoistIfHoistedNoteIsGone() {
        guard let hoisted = hoistedNoteId, let profileId = activeProfile?.id else { return }
        if GhostNoteTracker.shared.contains(hoisted, serverProfileId: profileId) { unhoist() }
    }

    /// Unhoists when `noteIds` (being deleted, with their subtrees) include the hoisted note or one of its ancestors.
    /// Call it while the cache still holds the deleted notes.
    func unhoistIfDeleting(_ noteIds: [String]) {
        guard let hoisted = hoistedNoteId, let profileId = activeProfile?.id else { return }
        if noteIds.contains(hoisted) {
            unhoist()
            return
        }
        for noteId in noteIds where noteId != TriliumTreeConstants.rootNoteId {
            if !PersistenceManager.shared.notePathUnderTreeParent(noteId: hoisted, treeParentNoteId: noteId, serverProfileId: profileId).isEmpty {
                unhoist()
                return
            }
        }
    }
}

/// Notes labeled `#workspace` (Trilium's workspaces, templates left out), for the tree's Workspaces menu.
@MainActor
enum HoistWorkspaces {
    /// From the synced notes, by title, as Trilium's `#workspace #!template` finds them: notes with `#workspace` of
    /// their own or inherited (a workspace template's notes are workspaces), but not template notes themselves.
    static func cached(
        profileId: String,
        protectedSessionActive: Bool,
        persistence: PersistenceManager = .shared
    ) -> [NoteReference] {
        let templates = Set(persistence.cachedNoteIds(withLabel: "template", serverProfileId: profileId))
        let references = persistence.cachedNoteIdsIncludingInheritedLabel("workspace", serverProfileId: profileId)
            .filter { !$0.hasPrefix("_") && !templates.contains($0) }
            .compactMap { noteId -> NoteReference? in
                guard let note = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId) else { return nil }
                let title = NoteItem.maskedStoredTitle(
                    note.readableTitle,
                    isProtected: note.isProtected,
                    protectedSessionActive: protectedSessionActive
                )
                return NoteReference(noteId: noteId, title: title)
            }
        return sorted(references)
    }

    /// As Trilium lists them (`#workspace #!template`) when online, else from the synced notes.
    static func load(appState: AppState) async -> [NoteReference] {
        guard let profileId = appState.activeProfile?.id else { return [] }
        let protectedSessionActive = appState.protectedSessionActive
        if let client = appState.client, appState.isOnline {
            do {
                let ids = try await client.searchNoteIds(query: "#workspace #!template", ancestorNoteId: nil)
                    .filter { !$0.hasPrefix("_") }
                guard !ids.isEmpty else { return [] }
                let wanted = Set(ids)
                let tree = try await client.batchTreeLoad(noteIds: ids)
                let references = tree.notes
                    .filter { wanted.contains($0.noteId) && $0.isDeleted != true }
                    .map { note in
                        NoteReference(
                            noteId: note.noteId,
                            title: NoteItem.maskedStoredTitle(
                                note.title,
                                isProtected: note.isProtected,
                                protectedSessionActive: protectedSessionActive
                            )
                        )
                    }
                return sorted(references)
            } catch {
                Log.api.warning("Workspace lookup failed, using synced notes: \(error)")
            }
        }
        return cached(profileId: profileId, protectedSessionActive: protectedSessionActive)
    }

    private static func sorted(_ references: [NoteReference]) -> [NoteReference] {
        var seen = Set<String>()
        return references
            .filter { seen.insert($0.noteId).inserted }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}
