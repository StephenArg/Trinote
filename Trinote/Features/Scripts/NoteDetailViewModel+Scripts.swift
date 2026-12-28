import Foundation

extension NoteDetailViewModel {
    /// How the note on screen runs, or `nil` when it has no Run button.
    var scriptRunKind: ScriptRunKind? {
        guard let note, !note.isHandwriting else { return nil }
        return ScriptRunKind.forNote(note)
    }

    /// Runs the note and opens the run sheet. `openNote` opens a note a frontend script asked for, after the sheet
    /// has closed.
    func runScript(openNote: @escaping (String) -> Void) {
        guard let note, let kind = scriptRunKind else { return }
        scriptRunSession?.close()
        let session = ScriptRunSession(kind: kind, note: note, environment: scriptRunEnvironment())
        session.onOpenNote = openNote
        scriptRunSession = session
        session.start()
    }

    private func scriptRunEnvironment() -> ScriptRunEnvironment {
        ScriptRunEnvironment(
            client: { [weak self] in self?.client },
            isOnline: { [weak self] in self?.isOnline ?? false },
            source: { [weak self] in
                guard let self else { return "" }
                return self.isEditing ? self.editableContent : (self.contentString ?? "")
            },
            serverNoteId: { [weak self] in
                guard let self else { return "" }
                return self.appState.serverNoteId(for: self.noteId)
            },
            prepareServerCopy: { [weak self] in
                await self?.prepareScriptForServerRun()
            },
            isServerV0109: { [weak self] in self?.appState.serverIsV0109 ?? false },
            notePath: { [weak self] in
                guard let self else { return nil }
                let ids = self.breadcrumbs.map(\.noteId) + [self.noteId]
                return ids.joined(separator: "/")
            },
            sync: { [weak self] in
                await self?.appState.runIncrementalSync(maxWaitSeconds: 20)
            }
        )
    }

    /// The server runs the note as it has it, so what's shown here has to reach it first: the editor's text is saved
    /// (as Autosave would), and this note's queued upload is sent. Returns why it can't run yet, or `nil`.
    func prepareScriptForServerRun() async -> String? {
        if isEditing {
            autosaveLatestKnownContent()
        }
        guard let profileId = serverProfileId else { return nil }
        let serverId = appState.serverNoteId(for: noteId)
        if serverId.isOfflineLocalNoteId {
            await appState.flushPendingLocalChangesIfPossible()
            if appState.serverNoteId(for: noteId).isOfflineLocalNoteId {
                return ScriptRunSession.notOnServerYetMessage
            }
        }
        if persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
            await appState.flushPendingLocalChangesIfPossible()
            if persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
                return ScriptRunSession.changesNotUploadedMessage
            }
        }
        return nil
    }
}
