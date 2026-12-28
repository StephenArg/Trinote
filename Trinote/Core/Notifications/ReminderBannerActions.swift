import Foundation

/// Snooze and Dismiss pressed on a reminder banner. A banner of a server card answers that card. A reminder the
/// device rang by itself finds its card in the server's list as Trilium's guide says: the card of the note whose tag
/// has the occurrence and whose id is one computed from the alarm's keys with the server's current options. With no
/// card in the list yet, the answer waits in `ReminderAnswerQueue` and is tried again after each later read of the
/// list; a snooze still rings again on the device when it ends. When more than one card fits, nothing is answered and
/// a notice asks the user to answer in Trinote.
@MainActor
enum ReminderBannerActions {
    typealias Key = NotificationAlertCenter.InfoKey

    static func perform(actionId: String, info: [String: String]) async {
        guard let profileId = info[Key.profileId] else { return }
        var options = NotificationOptions.cached(profileId: profileId)
        let isSnooze = actionId == NotificationAlertCenter.snoozeActionId
        let duration = ReminderDuration.parse(info[Key.snooze] ?? "", kind: .snooze)
            ?? ReminderDuration.parse(options.reminderDefaultSnooze, kind: .snooze)
            ?? ReminderDuration(days: 0, minutes: 10)

        if isSnooze {
            await ReminderScheduler.shared.scheduleSnoozeRing(
                title: info[Key.title] ?? NotificationText.categoryTitle("reminder"),
                body: info[Key.body] ?? "",
                info: info,
                after: duration,
                soundEnabled: options.soundEnabled
            )
        }

        let entry = ReminderAnswerQueue.Entry(
            profileId: profileId,
            noteId: info[Key.noteId],
            ref: NotificationAlertCenter.ref(from: info),
            cardIds: info[Key.boundCardId].map { [$0] } ?? info[Key.cardIds]?.split(separator: ",").map(String.init),
            keys: info[Key.keys]?.split(separator: ",").map(String.init),
            occurrenceTag: info[Key.occurrenceTag],
            title: info[Key.title],
            action: isSnooze ? .snooze : .dismiss,
            duration: isSnooze ? duration.serverText : nil,
            asksForDate: info[Key.asksForReschedule] == "true"
        )
        guard let client = await client(profileId: profileId) else {
            ReminderAnswerQueue.enqueue(entry)
            return
        }
        if let ref = entry.ref {
            await send(entry, ref: ref, client: client)
            return
        }
        // The ids hash the server's current options: read them again (a change elsewhere changes every id).
        if let values = try? await client.getOptions().values {
            options = NotificationOptions(values: values)
            options.save(profileId: profileId)
        }
        guard let page = try? await client.getNotifications(after: nil) else {
            ReminderAnswerQueue.enqueue(entry)
            return
        }
        await resolve(entry, items: page.notifications, options: options, client: client)
    }

    /// Tries the answers that waited, after a later read of the list.
    static func flushQueued(profileId: String, items: [TriliumNotificationItem], client: any TriliumClientProtocol) async {
        let waiting = ReminderAnswerQueue.entries(profileId: profileId)
        guard !waiting.isEmpty else { return }
        let options = NotificationOptions.cached(profileId: profileId)
        for entry in waiting {
            ReminderAnswerQueue.remove(entry.id)
            guard entry.createdAt.timeIntervalSinceNow >= -ReminderAnswerQueue.maxAge else { continue }
            if let ref = entry.ref {
                await send(entry, ref: ref, client: client)
            } else {
                await resolve(entry, items: items, options: options, client: client)
            }
        }
    }

    /// Answers the entry's card if the list has exactly one; keeps the entry for a later read if it has none.
    private static func resolve(
        _ entry: ReminderAnswerQueue.Entry,
        items: [TriliumNotificationItem],
        options: NotificationOptions,
        client: any TriliumClientProtocol
    ) async {
        switch match(for: entry, in: items, options: options) {
        case .card(let ref):
            await send(entry, ref: ref, client: client)
        case .answered:
            // Answered elsewhere, or the reminder changed: the other answer counts.
            break
        case .ambiguous:
            await NotificationAlertCenter.shared.postAnswerInApp(profileId: entry.profileId, reminderTitle: entry.title)
        case .none:
            // An entry that can't be matched (made before the ids were known) is dropped.
            if entry.canMatch { ReminderAnswerQueue.enqueue(entry) }
        }
    }

    /// The card of the entry's reminder in `items`.
    static func match(for entry: ReminderAnswerQueue.Entry, in items: [TriliumNotificationItem], options: NotificationOptions) -> ReminderIdentity.CardMatch {
        guard let noteId = entry.noteId, let occurrenceTag = entry.occurrenceTag else { return .none }
        if let known = entry.cardIds, !known.isEmpty {
            let match = ReminderIdentity.match(noteId: noteId, occurrenceTag: occurrenceTag, ids: Set(known), in: items)
            if match != .none { return match }
        }
        // No card with an id the server gave: a change of the reminder zone or the all-day time changes every id.
        let ids = ReminderIdentity.notificationIds(noteId: noteId, keys: entry.keys ?? [], occurrenceTag: occurrenceTag, options: options)
        guard !ids.isEmpty else { return .none }
        return ReminderIdentity.match(noteId: noteId, occurrenceTag: occurrenceTag, ids: ids, in: items)
    }

    private static func send(
        _ entry: ReminderAnswerQueue.Entry,
        ref: TriliumNotificationRef,
        client: any TriliumClientProtocol
    ) async {
        do {
            switch entry.action {
            case .snooze:
                try await client.snoozeReminder(ref, duration: entry.duration ?? NotificationOptions.defaultSnooze)
            case .dismiss:
                // A reminder that asks for a new date: Dismiss opened Trinote, which asks now, and the answer goes out
                // with the date.
                if entry.asksForDate, let appState = AppState.current, appState.activeProfile?.id == entry.profileId,
                   let request = ReminderRescheduleRequest(ref: ref, prompt: try await client.getReminderPrompt(cardId: ref.id)) {
                    appState.pendingReminderReschedule = request
                    return
                }
                try await client.dismissReminder(ref, start: nil)
            }
            if let appState = AppState.current, appState.activeProfile?.id == entry.profileId {
                appState.notificationCenter.scheduleRefresh(after: 0)
            }
        } catch is TriliumNotificationAPIError {
            // Answered elsewhere, or no longer waiting: the other answer counts.
        } catch {
            // Not sent: tried again, with the same generation, after the next read of the list.
            var kept = entry
            kept.ref = ref
            ReminderAnswerQueue.enqueue(kept)
        }
    }

    /// The running app's client, or one restored from the stored login when iOS started Trinote only for this.
    ///
    /// A button pressed while Trinote was closed starts it, often with its window: the answer waits for that window to
    /// restore the session (at most `appStartWait`) and goes out at once, instead of waiting in the queue until the
    /// launch reads the list. A second client meanwhile would reset the cookie jar the window's client uses.
    private static func client(profileId: String) async -> (any TriliumClientProtocol)? {
        let started = Date()
        while true {
            let waited = Date().timeIntervalSince(started)
            if let appState = AppState.current {
                if !appState.isLoading {
                    guard appState.isAuthenticated, appState.activeProfile?.id == profileId else { return nil }
                    await appState.waitForSessionRestore()
                    guard appState.isOnline else { return nil }
                    return appState.client
                }
                if waited > appStartWait { return nil }
            } else if waited > windowStartWait {
                // No window: iOS started Trinote in the background only.
                return try? await ShortcutSession.acquire(profileId: profileId).client
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static let appStartWait: TimeInterval = 10
    private static let windowStartWait: TimeInterval = 2
}

/// Reminder answers made on a banner while the server couldn't be reached (a JSON file, like the other queues).
@MainActor
enum ReminderAnswerQueue {
    struct Entry: Codable, Equatable, Sendable {
        enum Action: String, Codable, Sendable { case snooze, dismiss }

        var id = UUID()
        let profileId: String
        let noteId: String?
        /// The generation to answer, once known.
        var ref: TriliumNotificationRef?
        /// The ids of the card where the server told them, or of the snoozed card that rings again. With none in the
        /// list, the ids computed from `keys` are looked for.
        var cardIds: [String]?
        var keys: [String]?
        /// `YYYYMMDD` or `YYYYMMDDTHHmm`.
        var occurrenceTag: String?
        /// The banner's title, for the notice when the card can't be told.
        var title: String?
        let action: Action
        let duration: String?
        var asksForDate = false
        var createdAt = Date()

        var canMatch: Bool {
            ref != nil || (noteId != nil && occurrenceTag != nil && !((cardIds ?? []) + (keys ?? [])).isEmpty)
        }
    }

    /// An answer whose card never turns up is dropped after this.
    static let maxAge: TimeInterval = 2 * 24 * 60 * 60

    static var fileURL: URL {
        NotificationCenterStore.defaultDirectory.appendingPathComponent("reminder-answers.json")
    }

    static func entries(profileId: String) -> [Entry] {
        load().filter { $0.profileId == profileId }
    }

    static func enqueue(_ entry: Entry) {
        var all = load()
        all.append(entry)
        save(all)
    }

    static func remove(_ id: UUID) {
        save(load().filter { $0.id != id })
    }

    static func removeAll(profileId: String) {
        save(load().filter { $0.profileId != profileId })
    }

    private static func load() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func save(_ entries: [Entry]) {
        do {
            if entries.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
                return
            }
            try FileManager.default.createDirectory(at: NotificationCenterStore.defaultDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.sync.error("Couldn't save the reminder answers: \(error)")
        }
    }
}
