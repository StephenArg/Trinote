import CryptoKit
import Foundation
import Security

/// Shortcuts text kept on the device for a protected note while protected notes are locked, sealed so that only the
/// document password reads it again.
///
/// The private key is derived from Trilium's data key, which only an unlock with the document password brings into
/// memory (`ProtectedNotesKey`), so it is never stored: any device that unlocks the same Trilium document makes the
/// same key, and text sealed on an old iPhone still opens on a new one. Only the public half is kept, readable once the
/// device has been unlocked after starting, so a Shortcut run from the lock screen can seal with it. So a Shortcut can
/// write while locked, nobody reads it back without the password, and nothing extra is typed or sent to the server.
/// The public key is noted at an unlock; before the first unlock with this version, text is stored as typed, as before.
enum CaptureSeal {
    /// Where the public key is kept: the Keychain, or memory in tests.
    struct Store: Sendable {
        let load: @Sendable (_ profileId: String) -> Data?
        let save: @Sendable (_ publicKey: Data, _ profileId: String) -> Void

        static let keychain = Store(
            load: { CaptureSealKeychain.load(profileId: $0) },
            save: { CaptureSealKeychain.save($0, profileId: $1) }
        )

        /// For tests: one dictionary shared by the copies of this store, as one device's Keychain.
        static func inMemory() -> Store {
            let box = InMemoryPublicKeys()
            return Store(load: { box.get($0) }, save: { publicKey, profileId in box.set(publicKey, profileId) })
        }
    }

    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let info = Data("Trinote Shortcuts capture v1".utf8)
    private static let derivationInfo = Data("Trinote Shortcuts capture seal key v1".utf8)
    /// X25519's encapsulated key, ahead of the ciphertext in a sealed text.
    private static let encapsulatedKeyLength = 32

    /// The private key for the data key: the same on every device that unlocks the same Trilium document.
    private static func privateKey(dataKey: Data) -> Curve25519.KeyAgreement.PrivateKey? {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: dataKey),
            info: derivationInfo,
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data($0)) }
    }

    /// Notes `profileId`'s public key while the data key is in memory, for Shortcuts to seal with while locked.
    static func rememberPublicKey(profileId: String, dataKey: Data?, store: Store = .keychain) {
        guard let dataKey, let publicKey = privateKey(dataKey: dataKey)?.publicKey.rawRepresentation,
              store.load(profileId) != publicKey
        else { return }
        store.save(publicKey, profileId)
    }

    /// `text` sealed for `profileId`; nil when no public key has been noted yet (the text is then stored as typed).
    static func seal(_ text: String, profileId: String, store: Store = .keychain) -> String? {
        guard let publicKey = store.load(profileId),
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey),
              var sender = try? HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info),
              let ciphertext = try? sender.seal(Data(text.utf8))
        else { return nil }
        return (sender.encapsulatedKey + ciphertext).base64EncodedString()
    }

    /// Text `seal` made, readable; nil without the data key (protected notes locked), or with another document's.
    static func open(_ sealed: String, dataKey: Data?) -> String? {
        guard let dataKey,
              let privateKey = privateKey(dataKey: dataKey),
              let data = Data(base64Encoded: sealed), data.count > encapsulatedKeyLength,
              var recipient = try? HPKE.Recipient(
                  privateKey: privateKey,
                  ciphersuite: suite,
                  info: info,
                  encapsulatedKey: data.prefix(encapsulatedKeyLength)
              ),
              let plain = try? recipient.open(data.dropFirst(encapsulatedKeyLength))
        else { return nil }
        return String(data: plain, encoding: .utf8)
    }
}

/// The public key in the Keychain, one item per server. Readable after the first unlock since the device started, so
/// Shortcuts run from the lock screen can seal. It is public, so it may move to a new device with a backup.
private enum CaptureSealKeychain {
    private static let service = "com.trinote.captureSealPublicKey"

    static func load(profileId: String) -> Data? {
        var query = baseQuery(profileId: profileId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func save(_ publicKey: Data, profileId: String) {
        let query = baseQuery(profileId: profileId)
        let update: [String: Any] = [kSecValueData as String: publicKey]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = publicKey
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func baseQuery(profileId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileId,
        ]
    }
}

/// `CaptureSeal.Store.inMemory()`'s dictionary.
private final class InMemoryPublicKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: Data] = [:]

    func get(_ profileId: String) -> Data? {
        lock.withLock { keys[profileId] }
    }

    func set(_ value: Data, _ profileId: String) {
        lock.withLock { keys[profileId] = value }
    }
}
