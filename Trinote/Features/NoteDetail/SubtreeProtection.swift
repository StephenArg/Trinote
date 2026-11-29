import SwiftUI

/// Trilium's "Protect subtree" / "Unprotect subtree": the server (un)protects a note and every note under it in one
/// request, re-encrypting bodies, attachments and revisions. Shared by the note screen's ⋯ menu and the tree's
/// long-press menu.
@MainActor
enum SubtreeProtection {
    enum Failure: LocalizedError, Equatable {
        case offline
        case passwordMissing

        var errorDescription: String? {
            switch self {
            case .offline:
                String(
                    localized: "Connect to your server to protect or unprotect notes.",
                    comment: "Protect or unprotect subtree while offline"
                )
            case .passwordMissing:
                String(
                    localized: "Enter the document password used for protected notes in Trilium.",
                    comment: "Protect or unprotect subtree without the document password"
                )
            }
        }
    }

    /// Not for the root (it would protect the whole tree, Trilium's hidden system notes included), for those system
    /// notes themselves (ids starting with `_`), or for a note made on this device that the server doesn't have yet.
    static func canChange(noteId: String) -> Bool {
        noteId != TriliumTreeConstants.rootNoteId && !noteId.hasPrefix("_") && !noteId.isOfflineLocalNoteId
    }

    /// (Un)protects `noteId` and its subtree. That needs the protected session, so `documentPassword` opens it first
    /// while it's closed. Throws `Failure` or the server's error; nothing is sent without a connection or a password.
    static func apply(noteId: String, protect: Bool, documentPassword: String?, appState: AppState) async throws {
        guard let client = appState.client, appState.isOnline else { throw Failure.offline }
        if !appState.protectedSessionActive {
            let password = (documentPassword ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !password.isEmpty else { throw Failure.passwordMissing }
            try await appState.unlockProtectedNotes(password: password)
        } else {
            // Unlocked offline earlier: the server's session opens with the remembered password first.
            await appState.reopenServerProtectedSessionIfNeeded()
        }
        try await client.setNoteProtection(noteId: noteId, protect: protect, includingSubtree: true)
        appState.recordProtectedNoteActivity()
    }

    /// The rest of the subtree after a change: sync brings each note's new protected flag (keeping the readable titles
    /// the cache has), then titles still showing as protected are fetched while the session is open, and the tree
    /// reloads.
    static func refreshAfterChange(appState: AppState) async {
        await appState.runIncrementalSync(maxWaitSeconds: 30)
        await appState.refreshProtectedNoteTitles()
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
    }

    /// The text to show for a failed change.
    static func message(for error: Error) -> String {
        if let failure = error as? Failure { return failure.errorDescription ?? "" }
        return APIError.from(error).localizedDescription
    }

    // MARK: - Text shared by both menus

    static func menuTitle(protect: Bool) -> String {
        protect
            ? String(localized: "Protect Subtree…", comment: "Note overflow menu: protect this note and every note under it, as in Trilium's tree menu")
            : String(localized: "Unprotect Subtree…", comment: "Note overflow menu: remove protection from this note and every note under it, as in Trilium's tree menu")
    }

    static func menuSystemImage(protect: Bool) -> String {
        protect ? "lock.shield" : "lock.open"
    }

    static var needsConnectionTitle: String {
        String(localized: "Protecting needs a connection", comment: "Note overflow: Protect or Unprotect Subtree offline")
    }

    static func confirmationTitle(protect: Bool) -> String {
        protect
            ? String(localized: "Protect This Note and Its Subtree?", comment: "Protect Subtree confirmation title")
            : String(localized: "Unprotect This Note and Its Subtree?", comment: "Unprotect Subtree confirmation title")
    }

    static func confirmButtonTitle(protect: Bool) -> String {
        protect
            ? String(localized: "Protect", comment: "Confirm Protect Subtree")
            : String(localized: "Unprotect", comment: "Confirm Unprotect Subtree")
    }

    static var cancelTitle: String {
        String(localized: "Cancel", comment: "Dismiss Protect or Unprotect Subtree")
    }

    static var passwordPlaceholder: String {
        String(localized: "Document password", comment: "Protected note placeholder")
    }

    /// What the change will do, and that the password is needed while the protected session is closed.
    static func confirmationMessage(protect: Bool, protectedSessionActive: Bool) -> String {
        let effect = protect
            ? String(
                localized: "This note and every note under it will be encrypted on the server and need the document password to open, on every device.",
                comment: "Protect Subtree confirmation message"
            )
            : String(
                localized: "This note and every note under it will be decrypted on the server and open without the document password, on every device.",
                comment: "Unprotect Subtree confirmation message"
            )
        guard !protectedSessionActive else { return effect }
        return effect + "\n\n" + String(
            localized: "Enter the document password to continue.",
            comment: "Protect or Unprotect Subtree confirmation: the protected session is closed"
        )
    }

    static func progressTitle(protect: Bool) -> String {
        protect
            ? String(localized: "Protecting…", comment: "Progress while the server protects a note and its subtree")
            : String(localized: "Unprotecting…", comment: "Progress while the server unprotects a note and its subtree")
    }
}

/// Covers the screen while the server (un)protects a subtree, which can take a while for a large one.
struct SubtreeProtectionProgressView: View {
    let protect: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.2).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(SubtreeProtection.progressTitle(protect: protect))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}
