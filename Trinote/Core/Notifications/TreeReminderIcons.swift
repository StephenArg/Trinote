import Foundation
import Observation

/// The reminder icon of each note in the tree (`POST /api/reminders/status`, Trilium v0.109+): the rows that come on
/// screen ask for theirs together, and all of them are asked for again when a reminder changes. Kept in memory only.
@Observable
@MainActor
final class TreeReminderIcons {
    private(set) var statuses: [String: ReminderNoteStatus] = [:]

    @ObservationIgnored private var clientProvider: @MainActor () -> (any TriliumClientProtocol)? = { nil }
    /// Notes whose rows were on screen, latest last.
    @ObservationIgnored private var shown: [String] = []
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var request: Task<Void, Never>?
    /// The last request got no answer.
    @ObservationIgnored private var needsRetry = false
    @ObservationIgnored private let delay: Duration

    /// The most notes one request asks for, and that are kept up to date.
    private static let requestLimit = 300
    private static let shownLimit = 1500

    init(delay: Duration = .milliseconds(150)) { self.delay = delay }

    /// For another server, or none.
    func reset(clientProvider: @escaping @MainActor () -> (any TriliumClientProtocol)?) {
        request?.cancel()
        request = nil
        asked = []
        shown = []
        if !statuses.isEmpty { statuses = [:] }
        self.clientProvider = clientProvider
    }

    /// A row of `noteId` came on screen.
    func show(_ noteId: String) {
        guard !shown.contains(noteId) else { return }
        shown.append(noteId)
        if shown.count > Self.shownLimit { shown.removeFirst(shown.count - Self.shownLimit) }
        ask([noteId], after: delay)
    }

    /// Reminders changed on the server; its messages come in bursts.
    func refresh() {
        guard !shown.isEmpty else { return }
        ask(shown, after: max(delay, .milliseconds(400)))
    }

    /// The server answers again.
    func retryIfNeeded() {
        if needsRetry { refresh() }
    }

    private func ask(_ noteIds: [String], after delay: Duration) {
        asked.formUnion(noteIds)
        guard request == nil else { return }
        request = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.send()
        }
    }

    private func send() async {
        let noteIds = Array(asked.prefix(Self.requestLimit))
        asked.subtract(noteIds)
        let answer = try? await clientProvider()?.reminderStatuses(noteIds: noteIds)
        guard !Task.isCancelled else { return }
        needsRetry = answer == nil
        if let answer {
            var changed = statuses
            for noteId in noteIds { changed[noteId] = answer[noteId] }
            if changed != statuses { statuses = changed }
        }
        request = nil
        if !asked.isEmpty, !needsRetry { ask([], after: .zero) }
    }
}

extension ReminderNoteStatus {
    /// "Reminder set to Dec 26, 2026 at 9:00 AM. Dismissed.", as the icon's tooltip in Trilium.
    var text: String {
        func moment(_ text: String) -> String {
            TriliumNotificationConstants.parseDate(text)?.formatted(date: .abbreviated, time: .shortened) ?? text
        }
        let set = reminderClass == ReminderClass.due.rawValue
            ? String(localized: "Due date reminder set for \(moment(time)).", comment: "Tree: accessibility of the reminder icon of a task (Trilium's wording)")
            : String(localized: "Reminder set to \(moment(time)).", comment: "Tree: accessibility of a note's reminder icon (Trilium's wording)")
        switch status {
        case "snoozed":
            guard let until else { return set }
            return set + " " + String(localized: "Snoozed until \(moment(until))", comment: "Reminders list: when a snooze ends (Trilium's wording)")
        case "dismissed":
            return set + " " + String(localized: "Dismissed", comment: "Reminders list: answered, with nothing to come")
        default:
            return set
        }
    }
}
