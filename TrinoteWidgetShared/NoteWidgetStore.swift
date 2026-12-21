import Foundation

/// The widgets' files in the App Group container (`group.com.trinote`, which the share extension uses too):
/// `Widgets/directory.json` for the pickers and `Widgets/snapshots/<server>_<note>.json` for each note a widget can
/// show. Written atomically by the app, read by the widget extension.
struct NoteWidgetStore: Sendable {
    static let appGroupIdentifier = "group.com.trinote"

    /// The folder holding the files; `nil` when the App Group isn't available (a misconfigured build).
    let root: URL?

    init(root: URL? = NoteWidgetStore.defaultRoot) {
        self.root = root
    }

    static var defaultRoot: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("Widgets", isDirectory: true)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    private var directoryURL: URL? { root?.appendingPathComponent("directory.json") }
    private var snapshotsFolder: URL? { root?.appendingPathComponent("snapshots", isDirectory: true) }

    /// A file name for a note of a server: both ids, with anything outside letters, digits, `-` and `_` left out.
    static func snapshotFileName(profileId: String, noteId: String) -> String {
        func safe(_ text: String) -> String {
            String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" })
        }
        return "\(safe(profileId))_\(safe(noteId)).json"
    }

    private func snapshotURL(profileId: String, noteId: String) -> URL? {
        snapshotsFolder?.appendingPathComponent(Self.snapshotFileName(profileId: profileId, noteId: noteId))
    }

    // MARK: Directory

    func readDirectory() -> NoteWidgetDirectory {
        guard let url = directoryURL, let data = try? Data(contentsOf: url),
              let directory = try? Self.decoder.decode(NoteWidgetDirectory.self, from: data)
        else { return .empty }
        return directory
    }

    func writeDirectory(_ directory: NoteWidgetDirectory) throws {
        guard let url = directoryURL else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(directory).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Snapshots

    func readSnapshot(profileId: String, noteId: String) -> NoteWidgetSnapshot? {
        guard let url = snapshotURL(profileId: profileId, noteId: noteId), let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(NoteWidgetSnapshot.self, from: data)
    }

    /// Writes `snapshot` unless the stored one already says the same; returns whether it wrote.
    @discardableResult
    func writeSnapshot(_ snapshot: NoteWidgetSnapshot) throws -> Bool {
        if let stored = readSnapshot(profileId: snapshot.profileId, noteId: snapshot.noteId), stored.hasSameContent(as: snapshot) {
            return false
        }
        guard let url = snapshotURL(profileId: snapshot.profileId, noteId: snapshot.noteId) else { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }

    /// Notes with a snapshot, by server.
    func snapshotKeys() -> [(profileId: String, noteId: String)] {
        guard let folder = snapshotsFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.compactMap { name in
            guard name.hasSuffix(".json"), let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let snapshot = try? Self.decoder.decode(NoteWidgetSnapshot.self, from: data) else { return nil }
            return (snapshot.profileId, snapshot.noteId)
        }
    }

    func removeSnapshot(profileId: String, noteId: String) {
        guard let url = snapshotURL(profileId: profileId, noteId: noteId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Everything of a server: when it is signed out or removed, nothing of its notes stays outside the app.
    func removeAll(profileId: String) {
        for key in snapshotKeys() where key.profileId == profileId {
            removeSnapshot(profileId: key.profileId, noteId: key.noteId)
        }
        var directory = readDirectory()
        let kept = directory.entries.filter { $0.profileId != profileId }
        if kept.count != directory.entries.count {
            directory.entries = kept
            try? writeDirectory(directory)
        }
    }
}
