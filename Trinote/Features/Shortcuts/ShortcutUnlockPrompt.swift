import SwiftUI

/// A Shortcut saved text for a protected note while protected notes were locked, and the user chose to continue in
/// Trinote: the document password is asked for here, in a hidden field, never in Shortcuts.
struct ShortcutUnlockRequest: Identifiable, Equatable {
    let id = UUID()
    /// The queued capture (`JournalCaptureQueue`).
    let entryId: UUID
    /// The note's title as stored with the capture; nil for today's journal note.
    let targetTitle: String?
}

extension AppState {
    /// From the Shortcut's hand-over: opens the note when the text is already in it, adds it at once when protected
    /// notes are unlocked, and otherwise asks for the password (`RootView`'s `shortcutUnlockPrompt`).
    func startShortcutUnlock(entryId: UUID) async {
        guard let profileId = activeProfile?.id else { return }
        let queue = JournalCaptureQueue.shared
        if let note = await queue.writtenNote(for: entryId) {
            pendingExternalOpen = .note(NoteNavItem(noteId: note.noteId, title: note.title))
            return
        }
        guard let entry = await queue.entry(id: entryId), entry.profileId == profileId else { return }
        if protectedSessionActive {
            await finishShortcutUnlock(entryId: entryId)
        } else {
            shortcutUnlockRequest = ShortcutUnlockRequest(entryId: entryId, targetTitle: entry.targetTitle)
        }
    }

    /// Protected notes are unlocked: adds the saved text and opens the note it went into. Offline it waits on the
    /// device for the server, and says so.
    func finishShortcutUnlock(entryId: UUID) async {
        await waitForSessionRestore()
        await flushShortcutJournalCaptures()
        let queue = JournalCaptureQueue.shared
        if let note = await queue.writtenNote(for: entryId) {
            pendingExternalOpen = .note(NoteNavItem(noteId: note.noteId, title: note.title))
        } else if let entry = await queue.entry(id: entryId) {
            shortcutUnlockNotice = entry.lastError ?? String(
                localized: "Protected notes are unlocked. Your Shortcuts text will be added when Trinote next connects to your server.",
                comment: "After unlocking for a Shortcut while the server can't be reached"
            )
        }
    }
}

extension View {
    /// The password prompt for `AppState.shortcutUnlockRequest`, and what came of it.
    func shortcutUnlockPrompt() -> some View {
        modifier(ShortcutUnlockPromptModifier())
    }
}

private struct ShortcutUnlockPromptModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @State private var password = ""
    @State private var failure: (message: String, retry: ShortcutUnlockRequest)?

    func body(content: Content) -> some View {
        @Bindable var appState = appState
        content
            .alert(
                String(localized: "Unlock Protected Notes", comment: "Alert title: unlock protected notes to add text a Shortcut saved"),
                isPresented: Binding(
                    get: { appState.shortcutUnlockRequest != nil },
                    set: { if !$0 { appState.shortcutUnlockRequest = nil } }
                ),
                presenting: appState.shortcutUnlockRequest
            ) { request in
                SecureField(SubtreeProtection.passwordPlaceholder, text: $password)
                Button(SubtreeProtection.cancelTitle, role: .cancel) { password = "" }
                Button(ProtectedDeleteGuard.unlockButtonTitle) { unlock(request) }
            } message: { request in
                Text(Self.message(for: request))
            }
            .alert(
                ProtectedDeleteGuard.unlockFailedTitle,
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { failed in
                Button(SubtreeProtection.cancelTitle, role: .cancel) {}
                Button(String(localized: "Try Again", comment: "Alert button: retry")) {
                    appState.shortcutUnlockRequest = ShortcutUnlockRequest(entryId: failed.retry.entryId, targetTitle: failed.retry.targetTitle)
                }
            } message: { failed in
                Text(failed.message)
            }
            .alert(
                String(localized: "Saved on This Device", comment: "Alert title: Shortcuts text is kept on the device for now"),
                isPresented: Binding(
                    get: { appState.shortcutUnlockNotice != nil },
                    set: { if !$0 { appState.shortcutUnlockNotice = nil } }
                )
            ) {
                Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
            } message: {
                Text(appState.shortcutUnlockNotice ?? "")
            }
    }

    private func unlock(_ request: ShortcutUnlockRequest) {
        let entered = password
        password = ""
        Task { @MainActor in
            do {
                try await appState.unlockProtectedNotes(password: entered)
                await appState.finishShortcutUnlock(entryId: request.entryId)
            } catch {
                failure = (ProtectedDeleteGuard.unlockFailureMessage(error), request)
            }
        }
    }

    static func message(for request: ShortcutUnlockRequest) -> String {
        guard let title = request.targetTitle else {
            return String(
                localized: "Enter the document password to add your Shortcuts text to today's journal note.",
                comment: "Alert message: unlock to add Shortcuts text to the protected journal note"
            )
        }
        return String(
            format: String(
                localized: "Enter the document password to add your Shortcuts text to “%@”.",
                comment: "Alert message: unlock to add Shortcuts text to a protected note; %@ is its title"
            ),
            locale: .current,
            title
        )
    }
}
