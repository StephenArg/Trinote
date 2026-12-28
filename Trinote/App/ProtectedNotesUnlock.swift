import Foundation

/// Unlocking protected notes with the document password: the server's protected session when the server can be
/// reached, and Trilium's data key on the phone (from the synced password options), so protected notes stored on the
/// phone open offline too.
extension AppState {
    enum ProtectedUnlockFailure: LocalizedError, Equatable {
        case passwordMissing
        case wrongPassword
        /// Offline, and the phone doesn't have Trilium's password options yet (they come with a sync).
        case needsConnectionFirst

        var errorDescription: String? {
            switch self {
            case .passwordMissing:
                String(localized: "Enter the document password used for protected notes in Trilium.", comment: "Protect or unprotect subtree without the document password")
            case .wrongPassword:
                String(localized: "That isn't the document password.", comment: "Offline unlock of protected notes: wrong password")
            case .needsConnectionFirst:
                String(localized: "Connect to your server once to unlock protected notes on this device.", comment: "Offline unlock of protected notes before the phone has Trilium's password options")
            }
        }
    }

    /// Opens protected notes with `password`. Online, the server checks it and opens its session; on the phone the
    /// same password opens Trilium's data key, which reads the protected notes stored here (offline that's the only
    /// check). Throws `ProtectedUnlockFailure` or the server's error.
    func unlockProtectedNotes(password: String) async throws {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProtectedUnlockFailure.passwordMissing }
        guard let profileId = activeProfile?.id else { throw ProtectedUnlockFailure.needsConnectionFirst }

        var serverOpened = false
        if let client, isOnline {
            try await client.enterProtectedSession(password: trimmed)
            serverOpened = true
        }
        var key = await Self.openDataKey(password: trimmed, profileId: profileId)
        if key == nil, serverOpened, let client {
            // The options haven't arrived yet, or the password changed in Trilium and the new ones haven't synced.
            await syncManager.requestProtectedNotesKeyMaterial(client: client, profileId: profileId, force: true)
            await runIncrementalSync(maxWaitSeconds: 20, downloadChangedBodies: false)
            key = await Self.openDataKey(password: trimmed, profileId: profileId)
        }

        if let key {
            ProtectedNotesKey.shared.unlock(dataKey: key, password: trimmed, profileId: profileId)
            if ProtectedSessionLockPolicy.current == .serverTimeout {
                // Stays unlocked across a relaunch while the server's session lasts; removed when they lock.
                ProtectedNotesSessionKey.save(key, profileId: profileId)
            }
            // Edits queued before the phone encrypted protected notes are encrypted now.
            PersistenceManager.shared.encryptQueuedProtectedEdits(serverProfileId: profileId)
        } else if serverOpened {
            // Readable through the server; nothing protected is stored until the phone can encrypt it.
            ProtectedNotesKey.shared.rememberPassword(trimmed, profileId: profileId)
        } else if ProtectedNotesKeyMaterial.load(profileId: profileId)?.canOpenDataKey == true {
            throw ProtectedUnlockFailure.wrongPassword
        } else {
            throw ProtectedUnlockFailure.needsConnectionFirst
        }
        serverProtectedSessionOpen = serverOpened
        protectedSessionActive = true
        // Edits made offline to protected notes waited, encrypted, for this unlock: send them now rather than at the
        // next reconnect, return to the app or save.
        if serverOpened, hasPendingLocalChanges(serverProfileId: profileId) {
            backgroundSyncPendingChanges()
        }
    }

    /// Trilium's data key from the synced options and `password` (scrypt takes a moment, so off the main actor).
    nonisolated static func openDataKey(password: String, profileId: String) async -> Data? {
        guard let material = ProtectedNotesKeyMaterial.load(profileId: profileId),
              let encryptedDataKey = material.encryptedDataKey,
              let salt = material.passwordDerivedKeySalt,
              material.canOpenDataKey
        else { return nil }
        return await Task.detached(priority: .userInitiated) {
            TriliumCrypto.dataKey(password: password, passwordDerivedKeySalt: salt, encryptedDataKey: encryptedDataKey)
        }.value
    }

    /// The server said its protected session ended (its timeout, or another device logged it out) while protected
    /// notes are unlocked here: opens it again with the password from this unlock. False when there's none, or the
    /// server refuses it; the caller then locks as before.
    func reopenServerProtectedSessionAfterItEnded() async -> Bool {
        guard protectedSessionActive, let profileId = activeProfile?.id,
              ProtectedNotesKey.shared.rememberedPassword(profileId: profileId) != nil
        else { return false }
        serverProtectedSessionOpen = false
        await reopenServerProtectedSessionIfNeeded()
        return protectedSessionActive && serverProtectedSessionOpen
    }

    /// Unlocked offline (or the server ended its session) and the server answers now: opens its session with the
    /// password kept in memory, so queued protected changes can go up. A password the server refuses (changed in
    /// Trilium) locks protected notes, so the user is asked again.
    func reopenServerProtectedSessionIfNeeded() async {
        guard protectedSessionActive, !serverProtectedSessionOpen, isOnline, let client,
              let profileId = activeProfile?.id,
              let password = ProtectedNotesKey.shared.rememberedPassword(profileId: profileId)
        else { return }
        do {
            try await client.enterProtectedSession(password: password)
            serverProtectedSessionOpen = true
            Log.auth.info("Protected notes: unlocked the server again with the password from this unlock")
        } catch ProtectedSessionRefusal.tooManyTries {
            // Wrong passwords typed somewhere else, not this one: tried again at the next chance.
            return
        } catch {
            let apiError = APIError.from(error)
            if apiError.isNetworkError { return }
            Log.auth.warning("Protected notes: the server refused the password, locking: \(error)")
            protectedSessionActive = false
        }
    }
}
