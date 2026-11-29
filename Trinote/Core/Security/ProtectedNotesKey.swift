import Foundation

/// Trilium's data key while protected notes are unlocked, held in memory only. Protected notes' titles, bodies and
/// queued edits are stored on the phone encrypted with it, as Trilium stores them; locking forgets it (and the
/// document password, kept only to unlock the server again after an offline unlock), so nothing on the phone reads.
///
/// Thread-safe: SwiftData contexts off the main actor (sync) read and write protected notes too.
final class ProtectedNotesKey: @unchecked Sendable {
    static let shared = ProtectedNotesKey()

    private let lock = NSLock()
    private var dataKey: Data?
    private var password: String?
    private var profileId: String?
    /// Readable titles the server sent while unlocked when there was no key to encrypt them with (the synced password
    /// options hadn't arrived yet): shown this run, never stored.
    private var titlesWithoutKey: [String: String] = [:]
    /// Unlocked because the server's session was already open (no password typed here, so no key).
    private var unlockedThroughServer = false

    init() {}

    /// Holds the data key opened with `password` for `profileId` (no password when the key came from the Keychain
    /// after a relaunch, `ProtectedNotesSessionKey`).
    func unlock(dataKey: Data, password: String?, profileId: String) {
        lock.withLock {
            self.dataKey = dataKey
            self.password = password
            self.profileId = profileId
        }
    }

    /// Unlocked through the server without a key on the phone yet: remembers the password for the server only.
    func rememberPassword(_ password: String, profileId: String) {
        lock.withLock {
            self.password = password
            self.profileId = profileId
        }
    }

    /// The server's protected session was open already: notes read through it, with no key on the phone.
    func markUnlockedThroughServer(profileId: String) {
        lock.withLock {
            unlockedThroughServer = true
            self.profileId = profileId
        }
    }

    /// Forgets the key, the password and any readable titles.
    func forget() {
        lock.withLock {
            dataKey = nil
            password = nil
            profileId = nil
            unlockedThroughServer = false
            titlesWithoutKey.removeAll()
        }
    }

    var hasKey: Bool { lock.withLock { dataKey != nil } }

    /// The document password while unlocked, for unlocking the server again (an offline unlock, a server that ended its
    /// session). Nil once locked.
    func rememberedPassword(profileId: String) -> String? {
        lock.withLock { self.profileId == profileId ? password : nil }
    }

    /// The data key, for code that opens many items at once (the key never leaves memory).
    var currentKey: Data? { lock.withLock { dataKey } }

    // MARK: - Titles (Trilium's base64 text form)

    /// A protected note's stored title, readable; nil while locked or when it can't be opened.
    func readableTitle(stored: String, noteId: String) -> String? {
        let (key, fallback) = lock.withLock { (dataKey, titlesWithoutKey[noteId]) }
        if let key, !stored.isEmpty, let title = TriliumCrypto.decryptString(key: key, base64: stored) {
            return title
        }
        return fallback
    }

    /// A readable protected title in its stored (encrypted) form; nil without a key, when it's kept in memory instead.
    func storedTitle(readable title: String, noteId: String) -> String? {
        guard let key = currentKey else {
            lock.withLock {
                if dataKeyIsNilButUnlockedThroughServer { titlesWithoutKey[noteId] = title }
            }
            return nil
        }
        return TriliumCrypto.encryptToBase64(key: key, string: title)
    }

    /// The server unlocked protected notes but the phone has no key yet.
    private var dataKeyIsNilButUnlockedThroughServer: Bool { dataKey == nil && (password != nil || unlockedThroughServer) }

    // MARK: - Queued edits and drafts (no in-memory fallback: without a key they aren't encrypted)

    /// `text` encrypted (Trilium's base64 form); nil without a key.
    func encryptString(_ text: String) -> String? {
        guard let key = currentKey else { return nil }
        return TriliumCrypto.encryptToBase64(key: key, string: text)
    }

    /// Text `encryptString` made, readable; nil while locked or when it can't be opened.
    func decryptString(_ stored: String) -> String? {
        guard let key = currentKey else { return nil }
        return TriliumCrypto.decryptString(key: key, base64: stored)
    }

    // MARK: - Bodies (UTF-8 bytes of Trilium's base64 form, as a synced blob row carries them)

    /// A protected note's stored body, readable; nil while locked or when it can't be opened.
    func readableBody(stored: Data) -> Data? {
        guard let key = currentKey, let text = String(data: stored, encoding: .utf8) else { return nil }
        return TriliumCrypto.decrypt(key: key, base64: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A readable protected body in its stored (encrypted) form; nil without a key (then it isn't stored at all).
    func storedBody(readable body: Data) -> Data? {
        guard let key = currentKey else { return nil }
        return Data(TriliumCrypto.encrypt(key: key, plain: body).base64EncodedString().utf8)
    }
}
