import Foundation

/// Answers to notifications made while the server couldn't be reached (Mark as Read, Remove, Clear All, Dismiss
/// Anyway), kept as one JSON file in Application Support, oldest first, and sent once the server answers again
/// (the last step of `AppState.flushPendingLocalChangesIfPossible`). The panel shows them as done meanwhile.
actor NotificationActionQueue {
    static let shared = NotificationActionQueue(fileURL: NotificationActionQueue.defaultFileURL)

    struct Entry: Codable, Equatable, Sendable, Identifiable {
        enum Kind: String, Codable, Sendable {
            /// `POST /api/notifications/state`.
            case state
            /// `POST /api/notifications/dismiss`.
            case dismiss
        }

        var id = UUID()
        let profileId: String
        let kind: Kind
        /// `seen` / `read` for `state`; `user` / `force` for `dismiss`.
        let value: String
        let refs: [TriliumNotificationRef]
    }

    private let fileURL: URL
    private var entries: [Entry]?
    private var isFlushing = false

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Notifications", isDirectory: true)
            .appendingPathComponent("pending-actions.json")
    }

    func pending(profileId: String) -> [Entry] {
        loaded().filter { $0.profileId == profileId }
    }

    func hasPending(profileId: String) -> Bool {
        loaded().contains { $0.profileId == profileId }
    }

    func enqueue(_ entry: Entry) {
        guard !entry.refs.isEmpty else { return }
        var all = loaded()
        all.append(entry)
        save(all)
    }

    func removeAll(profileId: String) {
        save(loaded().filter { $0.profileId != profileId })
    }

    /// Sends `profileId`'s answers in order, at most `refsPerRequest` refs a request. Stops at the first failure that
    /// isn't the server's refusal (the rest wait for the next time); a refused answer (the notification is gone) is
    /// dropped. Returns how many entries went.
    @discardableResult
    func flush(profileId: String, client: any TriliumClientProtocol) async -> Int {
        guard !isFlushing else { return 0 }
        isFlushing = true
        defer { isFlushing = false }
        var sent = 0
        for entry in pending(profileId: profileId) {
            do {
                for chunk in Self.chunks(entry.refs, size: TriliumNotificationConstants.refsPerRequest) {
                    switch entry.kind {
                    case .state:
                        try await client.setNotificationState(chunk, state: entry.value)
                    case .dismiss:
                        _ = try await client.dismissNotifications(chunk, reason: entry.value)
                    }
                }
            } catch is TriliumNotificationAPIError {
                // Refused for good (the generation is gone or changed): nothing to retry.
            } catch {
                Log.sync.warning("Notification answers: kept for later: \(error)")
                break
            }
            remove(id: entry.id)
            sent += 1
        }
        return sent
    }

    static func chunks<T>(_ items: [T], size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return items.isEmpty ? [] : [items] }
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    private func remove(id: UUID) {
        save(loaded().filter { $0.id != id })
    }

    // MARK: - File

    private func loaded() -> [Entry] {
        if let entries { return entries }
        var read: [Entry] = []
        if let data = try? Data(contentsOf: fileURL) {
            read = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        entries = read
        return read
    }

    private func save(_ all: [Entry]) {
        entries = all
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(all).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.sync.error("Couldn't save the notification answers: \(error)")
        }
    }
}
