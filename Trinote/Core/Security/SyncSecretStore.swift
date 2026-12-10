import Foundation
import Security

/// A Trilium document's sync credentials, as `GET /api/setup/sync-seed` gives them out: `documentSecret` signs the sync
/// login (`POST /api/login/sync`), which Trilium sync 42+ needs before its sync routes answer.
struct SyncDocumentSecret: Codable, Equatable, Sendable {
    var documentId: String?
    var documentSecret: String
}

/// Keeps each server's `SyncDocumentSecret` in the Keychain, for this device only (never in backups or iCloud).
/// The secret opens the server's sync routes to anyone who has it, so it goes with the profile: sign-out, profile
/// delete and Clear Cache remove it.
enum SyncSecretStore {
    private static let service = "com.trinote.syncDocumentSecret"

    static func load(profileId: String) -> SyncDocumentSecret? {
        var query = baseQuery(profileId: profileId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        guard let secret = try? JSONDecoder().decode(SyncDocumentSecret.self, from: data),
              !secret.documentSecret.isEmpty
        else { return nil }
        return secret
    }

    static func save(_ secret: SyncDocumentSecret, profileId: String) {
        guard let data = try? JSONEncoder().encode(secret) else { return }
        let query = baseQuery(profileId: profileId)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func remove(profileId: String) {
        SecItemDelete(baseQuery(profileId: profileId) as CFDictionary)
    }

    private static func baseQuery(profileId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileId,
        ]
    }
}
