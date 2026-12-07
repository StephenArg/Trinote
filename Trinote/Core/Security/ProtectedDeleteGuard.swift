import Foundation

/// Settings → Security → Require Unlock to Delete Protected Notes (issue #44). Trilium lets a locked protected note
/// be deleted, and so does Trinote by default. With this on, deleting a protected note, or a note with a protected
/// note among its sub-notes, needs protected notes unlocked first. Kept per server, since the document password that
/// unlocks them (and turns this off) is that server's.
enum ProtectedDeleteGuard {
    enum Failure: LocalizedError, Equatable {
        case locked

        var errorDescription: String? {
            String(
                localized: "Unlock protected notes to delete this note.",
                comment: "Deleting a protected note, or a note with protected sub-notes, while protected notes are locked"
            )
        }
    }

    private static func key(profileId: String) -> String {
        "trinote.requireUnlockToDeleteProtected." + profileId
    }

    /// Off unless turned on for this server.
    static func isEnabled(profileId: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(profileId: profileId))
    }

    static func setEnabled(_ enabled: Bool, profileId: String, defaults: UserDefaults = .standard) {
        if enabled {
            defaults.set(true, forKey: key(profileId: profileId))
        } else {
            defaults.removeObject(forKey: key(profileId: profileId))
        }
    }

    /// Whether deleting `noteIds` (with their sub-notes) has to wait for protected notes to be unlocked. With the
    /// setting off or protected notes unlocked this reads nothing else.
    @MainActor
    static func needsUnlock(
        noteIds: some Collection<String>,
        appState: AppState,
        persistence: PersistenceManager = .shared,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let profileId = appState.activeProfile?.id,
              isEnabled(profileId: profileId, defaults: defaults),
              !appState.protectedSessionActive,
              !noteIds.isEmpty
        else { return false }
        return persistence.subtreesContainProtectedNote(rootNoteIds: Set(noteIds), serverProfileId: profileId)
    }

    /// For the view models: throws `Failure.locked` when the delete has to wait for an unlock (the prompt was
    /// skipped, or protected notes locked again before the confirmation).
    @MainActor
    static func check(noteIds: some Collection<String>, appState: AppState) throws {
        if needsUnlock(noteIds: noteIds, appState: appState) { throw Failure.locked }
    }
}
