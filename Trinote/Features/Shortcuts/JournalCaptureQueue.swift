import Foundation

/// Shortcuts text waiting to be added (to a journal day, or to a note by Append to Note): saved while the server
/// couldn't be reached, the login had expired, or the note was protected and locked. Kept as one JSON file in Application Support, oldest first, and written to each
/// capture's own day once the app or the next Shortcut run can reach the server.
actor JournalCaptureQueue {
    static let shared = JournalCaptureQueue(fileURL: JournalCaptureQueue.defaultFileURL)

    /// What a flush did.
    struct FlushResult: Sendable, Equatable {
        /// Captures written, with the note each went into.
        var written: [UUID: NoteIdTitle] = [:]
        /// Captures that can't be written (kept in the queue with `lastError` for the user to see and remove).
        var failed: [UUID: ShortcutError] = [:]
        /// Captures waiting for protected notes to be unlocked, each with the reason (its note, or one before it for
        /// the same note or journal, is protected). The flush went on with other destinations.
        var waiting: [UUID: ShortcutError] = [:]
        /// Why the flush stopped early, leaving the rest for later, or the first capture that waits for an unlock;
        /// nil when it got through the queue.
        var stoppedBy: ShortcutError?

        var writtenNoteIds: Set<String> { Set(written.values.map(\.noteId)) }
    }

    private let fileURL: URL
    private let sealStore: CaptureSeal.Store
    /// Trilium's data key while protected notes are unlocked on this device, to open sealed text.
    private let dataKey: @Sendable () -> Data?
    private var entries: [JournalCapture.Entry]?
    /// Captures written in this process and the note each went into, for the unlock hand-over to open it.
    private var writtenNotes: [UUID: NoteIdTitle] = [:]
    private var flushTask: Task<FlushResult, Never>?

    init(
        fileURL: URL,
        sealStore: CaptureSeal.Store = .keychain,
        dataKey: @escaping @Sendable () -> Data? = { ProtectedNotesKey.shared.currentKey }
    ) {
        self.fileURL = fileURL
        self.sealStore = sealStore
        self.dataKey = dataKey
    }

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ShortcutCaptures", isDirectory: true)
            .appendingPathComponent("journal-captures.json")
    }

    // MARK: - Reading

    func pending(profileId: String) -> [JournalCapture.Entry] {
        loaded().filter { $0.profileId == profileId }
    }

    func count(profileId: String) -> Int {
        pending(profileId: profileId).count
    }

    func hasPending(profileId: String) -> Bool {
        loaded().contains { $0.profileId == profileId }
    }

    func entry(id: UUID) -> JournalCapture.Entry? {
        loaded().first { $0.id == id }
    }

    /// The note capture `id` was written to, once a flush in this process wrote it.
    func writtenNote(for id: UUID) -> NoteIdTitle? {
        writtenNotes[id]
    }

    /// `entry`'s text, readable: sealed text is opened while protected notes are unlocked here; nil while it can't be.
    func readableText(of entry: JournalCapture.Entry) -> String? {
        guard let sealed = entry.sealedText else { return entry.text }
        return CaptureSeal.open(sealed, dataKey: dataKey())
    }

    // MARK: - Changing

    func enqueue(_ entry: JournalCapture.Entry) throws {
        var all = loaded()
        all.append(entry)
        try save(all)
    }

    func remove(id: UUID) throws {
        var all = loaded()
        all.removeAll { $0.id == id }
        try save(all)
    }

    func removeAll(profileId: String) throws {
        var all = loaded()
        all.removeAll { $0.profileId == profileId }
        try save(all)
    }

    private func setLastError(_ message: String, id: UUID) {
        var all = loaded()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].lastError = message
        try? save(all)
    }

    // MARK: - Flushing

    /// Writes the profile's captures oldest first, each to its own day's note. A capture leaves the queue only once
    /// written. The flush stops at the first failure that may pass (offline, signed out); a capture whose note is
    /// protected while protected notes are locked waits, with the later ones for the same note or journal, and its
    /// text is sealed (`CaptureSeal`), while the others go on. A capture that can't be written at all is marked and
    /// skipped. A flush already running is waited for first, so two flushes never write the same capture.
    @discardableResult
    func flush(
        client: any TriliumClientProtocol,
        profileId: String,
        protectedSessionActive: Bool
    ) async -> FlushResult {
        while let running = flushTask {
            _ = await running.value
            if flushTask == running { flushTask = nil }
        }
        let task = Task {
            await self.runFlush(client: client, profileId: profileId, protectedSessionActive: protectedSessionActive)
        }
        flushTask = task
        let result = await task.value
        if flushTask == task { flushTask = nil }
        return result
    }

    private func runFlush(
        client: any TriliumClientProtocol,
        profileId: String,
        protectedSessionActive: Bool
    ) async -> FlushResult {
        var result = FlushResult()
        /// Destinations waiting for an unlock, so their later captures keep their order behind them.
        var waitingDestinations: [String: ShortcutError] = [:]
        for entry in pending(profileId: profileId) {
            if let reason = waitingDestinations[entry.destinationKey] {
                result.waiting[entry.id] = reason
                sealIfPossible(id: entry.id)
                continue
            }
            do {
                let readable = try opened(entry)
                let note = readable.targetNoteId != nil
                    ? try await NoteAppend.append(readable, client: client, protectedSessionActive: protectedSessionActive)
                    : try await JournalCapture.append(readable, client: client, protectedSessionActive: protectedSessionActive)
                result.written[entry.id] = note
                writtenNotes[entry.id] = note
                do {
                    try remove(id: entry.id)
                } catch {
                    Log.sync.error("Couldn't remove an added journal capture from the queue: \(error)")
                }
            } catch {
                let reason = ShortcutError.from(error)
                if reason.waitsForUnlock {
                    waitingDestinations[entry.destinationKey] = reason
                    result.waiting[entry.id] = reason
                    if result.stoppedBy == nil { result.stoppedBy = reason }
                    sealIfPossible(id: entry.id)
                    continue
                }
                if reason.keepsJournalCapture {
                    result.stoppedBy = reason
                    break
                }
                result.failed[entry.id] = reason
                setLastError(reason.localizedDescription, id: entry.id)
            }
        }
        if !result.written.isEmpty {
            Log.sync.info("Added \(result.written.count) saved journal capture(s)")
        }
        return result
    }

    /// `entry` with its sealed text opened, ready to write. Throws the protected-note reason while protected notes are
    /// locked here (it waits), and `sealedTextUnreadable` when they're unlocked but with another document's key.
    private func opened(_ entry: JournalCapture.Entry) throws -> JournalCapture.Entry {
        guard let sealed = entry.sealedText else { return entry }
        let key = dataKey()
        guard let text = CaptureSeal.open(sealed, dataKey: key) else {
            if key == nil {
                throw entry.targetNoteId != nil ? ShortcutError.noteProtected : ShortcutError.journalNoteProtected
            }
            throw ShortcutError.sealedTextUnreadable
        }
        var readable = entry
        readable.text = text
        readable.sealedText = nil
        return readable
    }

    /// Seals capture `id`'s text when it's still stored as typed and this server's public key is known (`CaptureSeal`).
    private func sealIfPossible(id: UUID) {
        var all = loaded()
        guard let index = all.firstIndex(where: { $0.id == id }), !all[index].isSealed,
              let sealed = CaptureSeal.seal(all[index].text, profileId: all[index].profileId, store: sealStore)
        else { return }
        all[index].sealedText = sealed
        all[index].text = ""
        do {
            try save(all)
        } catch {
            Log.sync.error("Couldn't seal a Shortcuts capture waiting for protected notes: \(error)")
        }
    }

    // MARK: - File

    private func loaded() -> [JournalCapture.Entry] {
        if let entries { return entries }
        let read: [JournalCapture.Entry]
        if let data = try? Data(contentsOf: fileURL) {
            do {
                read = try JSONDecoder().decode([JournalCapture.Entry].self, from: data)
            } catch {
                // Set the file aside rather than overwrite it with the next capture.
                Log.sync.error("Couldn't read the saved journal captures: \(error)")
                try? FileManager.default.moveItem(at: fileURL, to: fileURL.appendingPathExtension("unreadable"))
                read = []
            }
        } else {
            read = []
        }
        entries = read
        return read
    }

    private func save(_ all: [JournalCapture.Entry]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(all)
        // Readable after the first unlock, so a Shortcut run from the lock screen can add to and flush the queue.
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        entries = all
        NotificationCenter.default.post(name: .trinoteJournalCapturesChanged, object: nil)
    }
}
