import Foundation

/// The work behind "Add to Today's Journal" and "Append to Note", apart from the App Intents types so it can be
/// tested.
@MainActor
enum JournalShortcut {
    enum Outcome: Equatable {
        /// Written to the journal note with this title.
        case added(noteTitle: String)
        /// Kept on the device for later, for this reason (offline, signed out, or protected notes locked).
        case savedOnDevice(ShortcutError)
    }

    /// What became of one run: the outcome and the queued capture it was about (for the unlock hand-over).
    struct Capture {
        let outcome: Outcome
        let entryId: UUID
    }

    /// Adds `text` to today's journal note (the workspace's own journal when one is given), or to the end of
    /// `targetNoteId`; keeps it on the device when it can't be added now.
    static func add(
        text: String,
        addTime: Bool,
        workspaceNoteId: String? = nil,
        targetNoteId: String? = nil,
        targetTitle: String? = nil,
        now: Date = Date(),
        queue: JournalCaptureQueue = .shared
    ) async throws -> Capture {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ShortcutError.needsText }
        let profileId = try await ShortcutSession.activeProfileId()
        // Settings' waiting list shows the target; a protected note's title isn't stored readable.
        let storedTitle = targetTitle.map { title in
            guard let targetNoteId, PersistenceManager.isInitialized else { return title }
            return PersistenceManager.shared.storableTitle(title, noteId: targetNoteId, serverProfileId: profileId)
        }
        let typed = JournalCapture.Entry(
            text: trimmed,
            addTime: addTime,
            capturedAt: now,
            profileId: profileId,
            workspaceNoteId: workspaceNoteId,
            targetNoteId: targetNoteId,
            targetTitle: storedTitle
        )
        let entry = sealedIfProtected(typed)
        return Capture(outcome: try await add(entry, typed: typed, queue: queue), entryId: entry.id)
    }

    /// `entry` is what the queue keeps (sealed when its note is protected); `typed` is the same capture as typed, for
    /// writing it at once when the queue can't be saved.
    private static func add(_ entry: JournalCapture.Entry, typed: JournalCapture.Entry, queue: JournalCaptureQueue) async throws -> Outcome {
        let profileId = entry.profileId

        // Saved first, so the text survives the action being stopped half way.
        do {
            try await queue.enqueue(entry)
        } catch {
            Log.sync.error("Couldn't save a journal capture on the device: \(error)")
            let session = try await ShortcutSession.acquire(profileId: profileId)
            do {
                let note = typed.targetNoteId != nil
                    ? try await NoteAppend.append(typed, client: session.client, protectedSessionActive: session.protectedSessionActive)
                    : try await JournalCapture.append(typed, client: session.client, protectedSessionActive: session.protectedSessionActive)
                session.notesChanged([note.noteId])
                return .added(noteTitle: note.title)
            } catch {
                throw ShortcutError.from(error)
            }
        }

        let session: ShortcutSession
        do {
            session = try await ShortcutSession.acquire(profileId: profileId)
        } catch {
            let reason = ShortcutError.from(error)
            guard reason.keepsJournalCapture else {
                try? await queue.remove(id: entry.id)
                throw reason
            }
            return .savedOnDevice(reason)
        }
        let (outcome, writtenNoteIds) = try await write(
            entry,
            client: session.client,
            protectedSessionActive: session.protectedSessionActive,
            queue: queue
        )
        session.notesChanged(writtenNoteIds)
        return outcome
    }

    /// Flushes the queue (earlier captures first, so lines stay in order) and reports what became of `entry`, which
    /// is already queued. A capture that can't be added at all leaves the queue and is thrown, for Shortcuts to show.
    static func write(
        _ entry: JournalCapture.Entry,
        client: any TriliumClientProtocol,
        protectedSessionActive: Bool,
        queue: JournalCaptureQueue
    ) async throws -> (Outcome, Set<String>) {
        let result = await queue.flush(client: client, profileId: entry.profileId, protectedSessionActive: protectedSessionActive)
        if let note = result.written[entry.id] {
            return (.added(noteTitle: note.title), result.writtenNoteIds)
        }
        if let failure = result.failed[entry.id] {
            try? await queue.remove(id: entry.id)
            throw failure
        }
        return (.savedOnDevice(result.waiting[entry.id] ?? result.stoppedBy ?? .offline), result.writtenNoteIds)
    }

    // MARK: - Sealing

    /// Seals `entry`'s text before it's first saved when the synced notes already say its note is protected
    /// (`CaptureSeal`), so it's never stored readable, offline too. Otherwise the flush seals it once the server says
    /// so.
    static func sealedIfProtected(_ entry: JournalCapture.Entry, store: CaptureSeal.Store = .keychain) -> JournalCapture.Entry {
        // Unlocked through the server with no key on the phone: the text goes in now, and sealed it couldn't be opened.
        if AppState.current?.protectedSessionActive == true, ProtectedNotesKey.shared.currentKey == nil { return entry }
        guard !entry.isSealed, destinationLooksProtected(entry),
              let sealed = CaptureSeal.seal(entry.text, profileId: entry.profileId, store: store)
        else { return entry }
        var copy = entry
        copy.sealedText = sealed
        copy.text = ""
        return copy
    }

    /// Whether the synced notes show `entry`'s note as protected: Append to Note's note; for the journal, the day note,
    /// or while it doesn't exist yet its month or year note or the journal itself (see
    /// `JournalCapture.dayNoteWouldBeMadeInProtectedJournal`). False when nothing is synced.
    static func destinationLooksProtected(_ entry: JournalCapture.Entry) -> Bool {
        guard PersistenceManager.isInitialized else { return false }
        let persistence = PersistenceManager.shared
        let profileId = entry.profileId
        func isProtected(_ noteId: String) -> Bool {
            (try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId))?.isProtected ?? false
        }
        if let targetNoteId = entry.targetNoteId {
            return isProtected(targetNoteId)
        }
        // The journal `JournalCapture.append` picks: the workspace's (or the hoisted note's) own, else the main one.
        let hoistedNoteId = entry.workspaceNoteId ?? HoistedNoteStore.load(profileId: profileId)?.noteId
        let scopedRootId = JournalScope.cachedScopedRootId(hoistedNoteId: hoistedNoteId, profileId: profileId)
        if let dayNoteId = JournalScope.cachedDayNoteId(day: entry.isoDay, scopedRootId: scopedRootId, profileId: profileId) {
            return isProtected(dayNoteId)
        }
        let roots = scopedRootId.map { [$0] } ?? persistence.cachedNoteIds(withLabel: "calendarRoot", serverProfileId: profileId)
        let month = String(entry.isoDay.prefix(7))
        let year = String(entry.isoDay.prefix(4))
        for rootId in roots {
            let subtree = persistence.cachedSubtreeNoteIds(rootNoteId: rootId, serverProfileId: profileId)
            let path = persistence.cachedNoteIds(withLabel: "monthNote", value: month, serverProfileId: profileId).filter(subtree.contains)
                + persistence.cachedNoteIds(withLabel: "yearNote", value: year, serverProfileId: profileId).filter(subtree.contains)
                + [rootId]
            if path.contains(where: isProtected) { return true }
        }
        return false
    }
}
