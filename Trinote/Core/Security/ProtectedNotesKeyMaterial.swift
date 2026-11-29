import Foundation
import Security

/// Trilium's synced password options for one server, which let Trinote open the data key with the document password
/// on the phone (`TriliumCrypto.dataKey`). None of them opens anything without the password: `encryptedDataKey` is the
/// data key encrypted with the password key. Kept in the Keychain for this device only (never in backups or iCloud).
struct ProtectedNotesKeyMaterial: Codable, Equatable, Sendable {
    var encryptedDataKey: String?
    var passwordDerivedKeySalt: String?
    var passwordVerificationHash: String?
    var passwordVerificationSalt: String?

    /// The option names Trilium syncs for protected notes.
    static let optionNames: Set<String> = [
        "encryptedDataKey", "passwordDerivedKeySalt", "passwordVerificationHash", "passwordVerificationSalt",
    ]

    /// Enough to open the data key.
    var canOpenDataKey: Bool {
        !(encryptedDataKey ?? "").isEmpty && !(passwordDerivedKeySalt ?? "").isEmpty
    }

    mutating func set(option name: String, value: String?) {
        switch name {
        case "encryptedDataKey": encryptedDataKey = value
        case "passwordDerivedKeySalt": passwordDerivedKeySalt = value
        case "passwordVerificationHash": passwordVerificationHash = value
        case "passwordVerificationSalt": passwordVerificationSalt = value
        default: break
        }
    }

    // MARK: - Keychain

    private static let service = "com.trinote.protectedNotesKeyMaterial"

    static func load(profileId: String) -> ProtectedNotesKeyMaterial? {
        var query = baseQuery(profileId: profileId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(ProtectedNotesKeyMaterial.self, from: data)
    }

    static func save(_ material: ProtectedNotesKeyMaterial, profileId: String) {
        guard let data = try? JSONEncoder().encode(material) else { return }
        let query = baseQuery(profileId: profileId)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// One synced option changed (a pull row, or the password changed in Trilium).
    static func update(option name: String, value: String?, profileId: String) {
        guard optionNames.contains(name) else { return }
        var material = load(profileId: profileId) ?? ProtectedNotesKeyMaterial()
        material.set(option: name, value: value)
        save(material, profileId: profileId)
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

/// With Lock Protected Notes set to After Server Timeout, protected notes stay unlocked across a relaunch while the
/// server's session lasts. The data key is kept in the Keychain (this device only) for that window, and removed the
/// moment protected notes lock.
enum ProtectedNotesSessionKey {
    private static let service = "com.trinote.protectedNotesSessionKey"

    static func save(_ key: Data, profileId: String) {
        let query = baseQuery(profileId: profileId)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: key] as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = key
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func load(profileId: String) -> Data? {
        var query = baseQuery(profileId: profileId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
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
