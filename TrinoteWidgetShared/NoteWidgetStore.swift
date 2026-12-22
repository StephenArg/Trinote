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

    /// Writes `snapshot`, with the ticks still waiting to be written into the note shown, unless the stored one
    /// already says the same; returns whether it wrote.
    @discardableResult
    func writeSnapshot(_ snapshot: NoteWidgetSnapshot) throws -> Bool {
        let snapshot = readPendingToggles()
            .filter { $0.profileId == snapshot.profileId && $0.noteId == snapshot.noteId }
            .reduce(snapshot) { $0.applying($1) }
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

    // MARK: Scrolling

    private var scrollURL: URL? { root?.appendingPathComponent("scroll.json") }

    /// Where a widget's note is scrolled to, by widget size: one note scrolls alike in the widgets of one size.
    static func scrollKey(profileId: String, noteId: String, family: String) -> String {
        "\(snapshotFileName(profileId: profileId, noteId: noteId))#\(family)"
    }

    private func readScrollOffsets() -> [String: Int] {
        guard let url = scrollURL, let data = try? Data(contentsOf: url),
              let offsets = try? Self.decoder.decode([String: Int].self, from: data) else { return [:] }
        return offsets
    }

    /// The first line shown, 0 at the top.
    func scrollOffset(key: String) -> Int {
        readScrollOffsets()[key] ?? 0
    }

    /// Moves the first line shown by `delta` lines, from the top to `limit` (where the last page starts).
    func scroll(key: String, by delta: Int, limit: Int) {
        guard let url = scrollURL else { return }
        var offsets = readScrollOffsets()
        let offset = min(max(0, (offsets[key] ?? 0) + delta), max(0, limit))
        offsets[key] = offset == 0 ? nil : offset
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encoder.encode(offsets).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Ticks waiting for the app

    private var pendingTogglesURL: URL? { root?.appendingPathComponent("pending-toggles.json") }

    /// Ticks the widget took but the app hasn't written into their notes yet, oldest first.
    func readPendingToggles() -> [NoteWidgetTodoToggle] {
        guard let url = pendingTogglesURL, let data = try? Data(contentsOf: url),
              let toggles = try? Self.decoder.decode([NoteWidgetTodoToggle].self, from: data) else { return [] }
        return toggles
    }

    private func writePendingToggles(_ toggles: [NoteWidgetTodoToggle]) {
        guard let url = pendingTogglesURL else { return }
        if toggles.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encoder.encode(toggles).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Keeps a tick for the app and shows it in the note's copy at once. A later tick of the same item replaces it.
    func addPendingToggle(_ toggle: NoteWidgetTodoToggle) {
        var toggles = readPendingToggles().filter {
            !($0.profileId == toggle.profileId && $0.noteId == toggle.noteId && $0.todoIndex == toggle.todoIndex)
        }
        toggles.append(toggle)
        writePendingToggles(toggles)
        if let snapshot = readSnapshot(profileId: toggle.profileId, noteId: toggle.noteId) {
            _ = try? writeSnapshot(snapshot)
        }
    }

    /// A tick written into its note. One that a newer tick of the item replaced meanwhile isn't there any more.
    func removePendingToggle(_ toggle: NoteWidgetTodoToggle) {
        let toggles = readPendingToggles()
        let kept = toggles.filter { $0 != toggle }
        if kept.count != toggles.count { writePendingToggles(kept) }
    }

    /// Everything of a server: when it is signed out or removed, nothing of its notes stays outside the app.
    func removeAll(profileId: String) {
        for key in snapshotKeys() where key.profileId == profileId {
            removeSnapshot(profileId: key.profileId, noteId: key.noteId)
        }
        let toggles = readPendingToggles()
        let keptToggles = toggles.filter { $0.profileId != profileId }
        if keptToggles.count != toggles.count { writePendingToggles(keptToggles) }
        var directory = readDirectory()
        let kept = directory.entries.filter { $0.profileId != profileId }
        if kept.count != directory.entries.count {
            directory.entries = kept
            try? writeDirectory(directory)
        }
    }
}
