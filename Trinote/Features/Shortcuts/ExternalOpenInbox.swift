import UIKit

/// A note to open that was asked for from outside the app's screens (the Open Today's Journal Shortcut), or text a
/// Shortcut saved for a protected note, to add once protected notes are unlocked here.
enum ExternalOpenRequest: Sendable, Equatable {
    case todaysJournal
    case unlockForCapture(UUID)
    /// A note a widget, the Control Center control or the Open Note action asked for (issue #49), on the server
    /// `profileId` (empty: the one in use).
    case note(profileId: String, noteId: String, title: String)
    /// A `trilium://` link.
    case appLink(TriliumAppLink)
}

/// What the notes tree opens for a Shortcut: a note to read, a note to edit (one Create Note just made), or why it
/// couldn't be found.
enum ExternalOpenResult: Equatable {
    case note(NoteNavItem)
    case edit(NoteNavItem)
    /// The search screen with this query.
    case search(String)
    case failed(String)
}

/// Holds an open request until the app can act on it. A Shortcut that opens Trinote can run before the app's state
/// exists (a cold launch), so the request waits here; `AppState` picks it up once it has started.
@MainActor
enum ExternalOpenInbox {
    private static var pending: ExternalOpenRequest?

    static func post(_ request: ExternalOpenRequest) {
        pending = request
    }

    /// Whether a request waits: a cold launch from a widget doesn't restore the last open tab over it.
    static var hasPending: Bool { pending != nil }

    static func take() -> ExternalOpenRequest? {
        defer { pending = nil }
        return pending
    }
}

extension AppState {
    /// Finds the note an outside request asked for and hands it to the notes tree (`pendingExternalOpen`). Runs after
    /// launch and when the Shortcut runs in an app that has already started.
    func handleExternalOpenRequests() async {
        guard !isLoading, let request = ExternalOpenInbox.take() else { return }
        // Signed out, the login screen is what shows.
        guard isAuthenticated, let profileId = activeProfile?.id else { return }
        switch request {
        case .unlockForCapture(let entryId):
            await startShortcutUnlock(entryId: entryId)
        case .note(_, let noteId, _) where noteId.isEmpty:
            // The Open Note control before a note was picked for it: opening Trinote is all it does.
            return
        case .note(let noteProfileId, let noteId, let title):
            await openRequestedNote(profileId: noteProfileId.isEmpty ? profileId : noteProfileId, noteId: noteId, title: title)
        case .appLink(.note(let noteId, let target)):
            if let target { pendingNoteJump = PendingNoteJump(noteId: noteId, target: target) }
            await openRequestedNote(profileId: profileId, noteId: noteId, title: "")
        case .appLink(.search(let query)):
            pendingExternalOpen = .search(query)
        case .appLink(.day(let day)):
            await openLinkedDayNote(day, profileId: profileId)
        case .appLink(.today), .todaysJournal:
            // Already synced: open it at once, even while a cold launch is still restoring the session.
            let day = TodaysJournalNote.localISODay(Date())
            let persistence = PersistenceManager.shared
            let scopedRootId = JournalScope.cachedScopedRootId(hoistedNoteId: hoistedNoteId, profileId: profileId)
            if let noteId = JournalScope.cachedDayNoteId(day: day, scopedRootId: scopedRootId, profileId: profileId) {
                let title = (try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId))?.readableTitle ?? ""
                pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: title))
                return
            }
            await waitForSessionRestore()
            do {
                pendingExternalOpen = .note(try await TodaysJournalNote.find(appState: self))
            } catch {
                pendingExternalOpen = .failed(error.localizedDescription)
            }
        }
    }

    /// Follows a `trilium://` link, from another app or from a note.
    func openAppLink(_ link: TriliumAppLink) {
        ExternalOpenInbox.post(.appLink(link))
        Task { await handleExternalOpenRequests() }
    }

    /// The journal note of a linked day, when there is one. Any page can hold such a link, so a missing note is
    /// offered, never just made (as in Trilium).
    private func openLinkedDayNote(_ day: String, profileId: String) async {
        let scopedRootId = JournalScope.cachedScopedRootId(hoistedNoteId: hoistedNoteId, profileId: profileId)
        if let noteId = JournalScope.cachedDayNoteId(day: day, scopedRootId: scopedRootId, profileId: profileId) {
            let title = (try? PersistenceManager.shared.fetchCachedNote(id: noteId, serverProfileId: profileId))?.readableTitle ?? ""
            pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: title))
            return
        }
        await waitForSessionRestore()
        let missing = String(localized: "The journal has no note for \(day).", comment: "A trilium:// link to a day without a journal note; the date as YYYY-MM-DD")
        guard isOnline, let client else {
            pendingExternalOpen = .failed(missing)
            return
        }
        let found = try? await client.searchNotes(
            query: "#dateNote=\"\(day)\"", fastSearch: true, includeArchived: true, ancestorNoteId: scopedRootId,
            orderBy: nil, orderDirection: nil, limit: 1
        )
        if let note = found?.results.first {
            pendingExternalOpen = .note(NoteNavItem(noteId: note.noteId, title: note.title))
            return
        }
        let alert = UIAlertController(title: missing, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Create"), style: .default) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                do {
                    let note = try await client.getOrCreateDayNote(onISODay: day, calendarRootId: scopedRootId)
                    Task { await self.runIncrementalSync(maxWaitSeconds: 0, downloadChangedBodies: false) }
                    self.pendingExternalOpen = .note(NoteNavItem(noteId: note.noteId, title: note.title))
                } catch {
                    self.pendingExternalOpen = .failed(APIError.from(error).localizedDescription)
                }
            }
        })
        NavigationControllerFinder.topViewController()?.present(alert, animated: true)
    }

    /// Opens a note a widget or Open Note asked for: on its own server (switching to it first, as Settings does), from
    /// the notes on this device or, when it isn't one of them, from the server.
    private func openRequestedNote(profileId: String, noteId: String, title: String) async {
        let persistence = PersistenceManager.shared
        if activeProfile?.id != profileId {
            guard let profile = (try? persistence.fetchServerProfiles())?.first(where: { $0.id == profileId }) else {
                pendingExternalOpen = .failed(String(
                    localized: "The server of this note isn't signed in on this device any more.",
                    comment: "Widget or Open Note: the note's server was removed"
                ))
                return
            }
            do {
                try await activateProfile(profile)
            } catch {
                pendingExternalOpen = .failed(APIError.from(error).localizedDescription)
                return
            }
        }
        if let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId) {
            let readable = cached.readableTitle
            pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: readable.isEmpty ? title : readable))
            return
        }
        await waitForSessionRestore()
        if isOnline, let client, let found = try? await client.getNote(noteId), !found.isDeleted {
            pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: found.title))
            return
        }
        pendingExternalOpen = .failed(String(
            localized: "This note isn't on this device. It may have been deleted, or it hasn't been downloaded yet.",
            comment: "Widget or Open Note: the note can't be found"
        ))
    }

    /// The notes tree has opened (or reported) `pendingExternalOpen`.
    func consumePendingExternalOpen() {
        pendingExternalOpen = nil
    }

    /// A cold launch shows the cached tree while the session is restored in the background; the server can only make
    /// today's note once that is done. Waits up to 10 s.
    func waitForSessionRestore() async {
        for _ in 0..<40 {
            guard isOnline, let client else { return }
            if await client.isSessionValid { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
