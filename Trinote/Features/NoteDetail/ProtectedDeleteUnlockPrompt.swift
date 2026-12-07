import SwiftUI

/// A delete waiting for protected notes to be unlocked (issue #44): `proceed` shows that path's usual confirmation.
struct ProtectedDeleteUnlockRequest: Identifiable {
    let id = UUID()
    let proceed: @MainActor () -> Void
}

extension ProtectedDeleteGuard {
    /// Runs `proceed` (the path's usual delete confirmation) at once, unless deleting `noteIds` needs protected notes
    /// unlocked first: then `request` asks for the document password (`protectedDeleteUnlockPrompt`), and `proceed`
    /// runs once they are unlocked.
    @MainActor
    static func requestDelete(
        noteIds: some Collection<String>,
        appState: AppState,
        request: Binding<ProtectedDeleteUnlockRequest?>,
        proceed: @escaping @MainActor () -> Void
    ) {
        if needsUnlock(noteIds: noteIds, appState: appState) {
            request.wrappedValue = ProtectedDeleteUnlockRequest(proceed: proceed)
        } else {
            proceed()
        }
    }

    static var unlockToDeleteTitle: String {
        String(localized: "Unlock to Delete", comment: "Alert title: protected notes must be unlocked before deleting")
    }

    static var unlockToDeleteMessage: String {
        String(
            localized: "This note or one of its sub-notes is protected. Enter the document password to delete it.",
            comment: "Alert message: protected notes must be unlocked before deleting"
        )
    }

    static var unlockButtonTitle: String {
        String(localized: "Unlock", comment: "Unlock protected notes button")
    }

    /// The text for a failed unlock: the unlock's own reason (wrong password, needs a connection) or the server's.
    @MainActor
    static func unlockFailureMessage(_ error: Error) -> String {
        if let failure = error as? AppState.ProtectedUnlockFailure, let text = failure.errorDescription { return text }
        return SubtreeProtection.message(for: error)
    }

    static var unlockFailedTitle: String {
        String(localized: "Couldn't Unlock", comment: "Alert title: unlocking protected notes failed")
    }
}

extension View {
    /// Asks for the document password for a `ProtectedDeleteUnlockRequest`, unlocks protected notes, then carries on
    /// with the delete. A wrong password deletes nothing and says why.
    func protectedDeleteUnlockPrompt(_ request: Binding<ProtectedDeleteUnlockRequest?>) -> some View {
        modifier(ProtectedDeleteUnlockPromptModifier(request: request))
    }
}

private struct ProtectedDeleteUnlockPromptModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var request: ProtectedDeleteUnlockRequest?
    @State private var password = ""
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .alert(
                ProtectedDeleteGuard.unlockToDeleteTitle,
                isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                presenting: request
            ) { pending in
                SecureField(SubtreeProtection.passwordPlaceholder, text: $password)
                Button(SubtreeProtection.cancelTitle, role: .cancel) { password = "" }
                Button(ProtectedDeleteGuard.unlockButtonTitle) {
                    let entered = password
                    password = ""
                    Task { @MainActor in
                        do {
                            try await appState.unlockProtectedNotes(password: entered)
                            pending.proceed()
                        } catch {
                            errorMessage = ProtectedDeleteGuard.unlockFailureMessage(error)
                        }
                    }
                }
            } message: { _ in
                Text(ProtectedDeleteGuard.unlockToDeleteMessage)
            }
            .alert(
                ProtectedDeleteGuard.unlockFailedTitle,
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}
