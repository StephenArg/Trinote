import Foundation
import Security

/// What this device keeps: the keys to its chats, and which App Attest key it uses.
public struct MaintainerChatContents: Codable, Equatable, Sendable {
    public struct Chat: Codable, Equatable, Sendable {
        public var key: String
        /// How many replies the person has seen.
        public var seen: Int
    }

    public struct AttestKey: Codable, Equatable, Sendable {
        public var id: String
        public var isAttested: Bool
    }

    /// The oldest first.
    public var chats: [Chat] = []
    public var attestKey: AttestKey?

    public init() {}
}

public protocol MaintainerChatStorage: Sendable {
    /// Empty contents when nothing is saved yet. Throws when it can't tell, so that saved
    /// keys are never written over.
    func load() throws -> MaintainerChatContents
    func save(_ contents: MaintainerChatContents) throws
}

/// One Keychain item that stays on this device: not in iCloud, nor in a backup restored
/// onto another device.
public struct MaintainerChatKeychain: MaintainerChatStorage {
    public struct Failure: Error {
        public let status: OSStatus
    }

    private let service: String

    public init(service: String = "maintainer-chat") { self.service = service }

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "chats",
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func load() throws -> MaintainerChatContents {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return MaintainerChatContents() }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(MaintainerChatContents.self, from: data)
    }

    public func save(_ contents: MaintainerChatContents) throws {
        let data = try JSONEncoder().encode(contents)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging([
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
