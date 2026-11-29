import Foundation

/// Which journal a hoisted note uses. A hoisted note with its own journal (`#workspaceCalendarRoot`, else a
/// `#calendarRoot`, nearest to it first) keeps Today, the Calendar tab and journal captures inside it; otherwise, or
/// with nothing hoisted, the main journal is used. Unlike Trilium's server, any hoisted note counts, not only
/// `#workspace` notes, so the app asks the server for that journal by id (`calendarRootId`).
@MainActor
enum JournalScope {
    /// Labels that make a note in the hoisted subtree its journal, in order of preference.
    static let calendarRootLabels = ["workspaceCalendarRoot", "calendarRoot"]

    /// The hoisted note's own journal from the synced notes; nil when nothing is hoisted or it has none.
    static func cachedScopedRootId(
        hoistedNoteId: String?,
        profileId: String,
        persistence: PersistenceManager = .shared
    ) -> String? {
        guard let hoistedNoteId else { return nil }
        let subtree = persistence.cachedSubtreeNoteIdsInOrder(rootNoteId: hoistedNoteId, serverProfileId: profileId)
        for label in calendarRootLabels {
            let labelled = Set(persistence.cachedNoteIds(withLabel: label, serverProfileId: profileId))
            guard !labelled.isEmpty else { continue }
            if let rootId = subtree.first(where: { noteId in
                labelled.contains(noteId) && (try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId)) != nil
            }) {
                return rootId
            }
        }
        return nil
    }

    /// The hoisted note's own journal: synced notes first, then a search of its subtree on the server.
    static func scopedRootId(
        hoistedNoteId: String?,
        profileId: String,
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager = .shared
    ) async -> String? {
        guard let hoistedNoteId else { return nil }
        if let cached = cachedScopedRootId(hoistedNoteId: hoistedNoteId, profileId: profileId, persistence: persistence) {
            return cached
        }
        guard let client, !hoistedNoteId.isOfflineLocalNoteId else { return nil }
        for label in calendarRootLabels {
            let ids = (try? await client.searchNoteIds(query: "#\(label)", ancestorNoteId: hoistedNoteId)) ?? []
            if let rootId = ids.first(where: { !$0.hasPrefix("_") }) { return rootId }
        }
        return nil
    }

    /// The active server's hoisted journal, asking the server only while it can be reached.
    static func scopedRootId(appState: AppState) async -> String? {
        guard let profileId = appState.activeProfile?.id else { return nil }
        return await scopedRootId(
            hoistedNoteId: appState.hoistedNoteId,
            profileId: profileId,
            client: appState.isOnline ? appState.client : nil
        )
    }

    /// For Shortcuts that run on their own session: the hoist remembered for `profileId`.
    static func scopedRootId(profileId: String, client: any TriliumClientProtocol) async -> String? {
        await scopedRootId(
            hoistedNoteId: HoistedNoteStore.load(profileId: profileId)?.noteId,
            profileId: profileId,
            client: client
        )
    }

    /// The journal the Calendar tab shows from the synced notes: the hoisted note's own, else the main one.
    static func cachedCalendarRootId(hoistedNoteId: String?, profileId: String) -> String? {
        cachedScopedRootId(hoistedNoteId: hoistedNoteId, profileId: profileId)
            ?? TodaysJournalNote.cachedJournalRootId(profileId: profileId)
    }

    /// Today's synced day note (`#dateNote=<day>`) in the journal in use: inside `scopedRootId`'s subtree, or for the
    /// main journal one that isn't in a workspace's own journal (`#workspaceCalendarRoot`).
    static func cachedDayNoteId(
        day: String,
        scopedRootId: String?,
        profileId: String,
        persistence: PersistenceManager = .shared
    ) -> String? {
        let candidates = persistence.cachedNoteIds(withLabel: "dateNote", value: day, serverProfileId: profileId)
        guard !candidates.isEmpty else { return nil }
        if let scopedRootId {
            let subtree = persistence.cachedSubtreeNoteIds(rootNoteId: scopedRootId, serverProfileId: profileId)
            return candidates.first { subtree.contains($0) }
        }
        let workspaceJournals = persistence.cachedNoteIds(withLabel: "workspaceCalendarRoot", serverProfileId: profileId)
        guard !workspaceJournals.isEmpty else { return candidates.first }
        var elsewhere = Set<String>()
        for rootId in workspaceJournals {
            elsewhere.formUnion(persistence.cachedSubtreeNoteIds(rootNoteId: rootId, serverProfileId: profileId))
        }
        return candidates.first { !elsewhere.contains($0) }
    }
}
