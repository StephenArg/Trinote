import Foundation
import Observation

/// Every reminder of the server, by whether it is still to come (`POST /api/reminders/list`, Trilium v0.109+). The last
/// answer is kept on the device, so the screen shows it offline.
@Observable
@MainActor
final class RemindersListModel {
    enum Status: String, CaseIterable, Codable, Identifiable {
        case overdue, upcoming, dismissed, off

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overdue: String(localized: "Overdue", comment: "Reminders and tasks whose time has passed")
            case .upcoming: String(localized: "Upcoming", comment: "Reminders and tasks still to come")
            case .dismissed: String(localized: "Dismissed", comment: "Reminders list: answered, with nothing to come")
            case .off: String(localized: "Off", comment: "Generic off value")
            }
        }

        /// Upcoming reminders from the next one on, the others from the latest one back.
        fileprivate var isForward: Bool { self == .upcoming }
        fileprivate var pageSize: Int { self == .upcoming || self == .overdue ? 50 : 20 }
        /// Dismissed and switched-off reminders can have a time still to come; nil begins at the server's clock.
        fileprivate var anchor: String? { self == .dismissed || self == .off ? "9000-01-01 00:00:00.000Z" : nil }
    }

    struct Page: Codable, Equatable {
        var entries: [ReminderListEntry]
        var hasMore: Bool
    }

    private struct Saved: Codable {
        let pages: [Status: Page]
        let counts: [String: Int]
        let zone: String?
        let isCategoryOff: Bool
    }

    private(set) var pages: [Status: Page] = [:]
    private(set) var counts: [String: Int] = [:]
    private(set) var isCategoryOff = false
    /// The reminder time zone; nil while none is set, and then the server lists nothing.
    private(set) var zone: TimeZone?
    private(set) var hasLoaded = false
    private(set) var isShowingSavedList = false
    private(set) var loadingMore: Set<Status> = []
    private(set) var titles: [String: NotificationNoteInfo] = [:]
    /// Nil shows every status.
    var filter: Status?
    var search = ""
    var errorMessage: String?
    /// The list couldn't be read.
    private(set) var loadError: String?

    private let appState: AppState
    /// The hoisted note, whose subtree the list then keeps to.
    private var subtree: String?

    init(appState: AppState) { self.appState = appState }

    /// The sections on screen.
    var sections: [(status: Status, page: Page)] {
        (filter.map { [$0] } ?? Status.allCases).compactMap { status in
            pages[status].flatMap { $0.entries.isEmpty ? nil : (status, $0) }
        }
    }

    // MARK: - Reading

    func load() async {
        guard appState.isOnline, let client = appState.client, let profileId = appState.activeProfile?.id else {
            showSaved()
            return
        }
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        subtree = appState.hoistedNoteId
        do {
            var answers: [Status: ReminderListPage] = [:]
            try await withThrowingTaskGroup(of: (Status, ReminderListPage).self) { group in
                for status in Status.allCases {
                    let request = request(status, search: search)
                    group.addTask { (status, try await client.listReminders(request)) }
                }
                for try await (status, page) in group { answers[status] = page }
            }
            guard !Task.isCancelled, let any = answers.values.first else { return }
            pages = answers.mapValues { Page(entries: $0.entries, hasMore: $0.hasMore) }
            for status in Status.allCases where !status.isForward { pages[status]?.entries.reverse() }
            counts = any.counts
            isCategoryOff = any.isCategoryOff ?? false
            zone = any.zone.flatMap(TimeZone.init(identifier:))
            loadError = nil
            isShowingSavedList = false
            hasLoaded = true
            if search.isEmpty, subtree == nil { save(profileId: profileId) }
            await loadTitles()
        } catch is CancellationError {
        } catch {
            if case .cancelled = APIError.from(error) { return }
            loadError = String(localized: "The reminders could not be read.", comment: "Reminders list: reading failed (Trilium's wording)")
            showSaved()
        }
    }

    private func request(_ status: Status, search: String, after last: ReminderListEntry? = nil) -> ReminderListRequest {
        ReminderListRequest(
            statuses: [status.rawValue], search: search.nilIfEmpty, ancestorNoteId: subtree, ignoreHoistedNote: subtree == nil ? true : nil,
            direction: status.isForward ? "forward" : "backward",
            cursor: last.map { .init(time: $0.time, id: $0.id) }, anchor: last == nil ? status.anchor : nil, limit: status.pageSize
        )
    }

    func loadMore(_ status: Status) async {
        guard let page = pages[status], page.hasMore, let last = page.entries.last, let client = appState.client,
              appState.isOnline, loadingMore.insert(status).inserted
        else { return }
        defer { loadingMore.remove(status) }
        do {
            let next = try await client.listReminders(request(status, search: search.trimmingCharacters(in: .whitespacesAndNewlines), after: last))
            // Read again meanwhile: the page belongs to the old list.
            guard pages[status]?.entries.last == last else { return }
            pages[status]?.entries += status.isForward ? next.entries : next.entries.reversed()
            pages[status]?.hasMore = next.hasMore
            await loadTitles()
        } catch {
            errorMessage = APIError.from(error).localizedDescription
        }
    }

    // MARK: - Titles

    /// From the cache, and from the server for notes this device doesn't have.
    private func loadTitles() async {
        guard let profileId = appState.activeProfile?.id else { return }
        let ids = Set(pages.values.flatMap { $0.entries.map(\.noteId) })
        titles.merge(NotificationNoteInfo.cached(ids: Array(ids), profileId: profileId)) { _, new in new }
        let missing = ids.filter { titles[$0] == nil && TriliumEntityId.isValid($0) }
        guard !missing.isEmpty, appState.isOnline, let client = appState.client,
              let tree = try? await client.batchTreeLoad(noteIds: Array(missing))
        else { return }
        for note in tree.notes where missing.contains(note.noteId) {
            titles[note.noteId] = NotificationNoteInfo(
                title: note.title, isProtected: note.isProtected, iconClass: nil, noteType: NoteType(rawValue: note.type)
            )
        }
    }

    func title(of entry: ReminderListEntry) -> String {
        guard let info = titles[entry.noteId] else { return entry.noteId }
        return info.isProtected && !appState.protectedSessionActive ? NoteItem.protectedTitlePlaceholder : info.title
    }

    // MARK: - Answers

    /// Deletes one reminder. The due date or calendar date of a note goes only while its reminder labels are still the
    /// ones read here just before.
    func remove(_ entry: ReminderListEntry) async {
        guard appState.isOnline, let client = appState.client, let profileId = appState.activeProfile?.id else {
            errorMessage = ReminderAnswerText.needsServer
            return
        }
        do {
            var labels: [ReminderSeenLabel]?
            if entry.attributeId == nil {
                let note = try await client.getNote(entry.noteId)
                let names = (entry.reminder.isDueDate ? ReminderClass.due : .reminder).grantLabels.union([ReminderShorthand.groupLabelName])
                let own = note.attributes.sorted { ($0.position, $0.attributeId) < ($1.position, $1.attributeId) }
                labels = (own + note.inheritedAttributes).filter { $0.type == "label" && names.contains($0.name) }.map {
                    ReminderSeenLabel(attributeId: $0.attributeId, name: $0.name, value: $0.value, isInheritable: $0.isInheritable)
                }
            }
            let isRemoved = try await client.removeReminder(
                definition: entry.reminder.definition, isUnscheduledIncluded: entry.attributeId == nil ? true : nil, expectedLabels: labels
            )
            if isRemoved {
                NotificationCenter.default.post(name: .trinoteRemindersChanged, object: nil, userInfo: ["profileId": profileId])
            } else {
                errorMessage = String(localized: "The reminder changed, so it was not deleted.", comment: "Reminders list: deleting refused (Trilium's wording)")
            }
        } catch {
            errorMessage = String(localized: "The reminder could not be deleted.", comment: "Reminders list: deleting failed (Trilium's wording)")
        }
        await load()
    }

    // MARK: - The last list

    private func showSaved() {
        guard !hasLoaded, search.isEmpty, let profileId = appState.activeProfile?.id,
              let data = try? Data(contentsOf: Self.fileURL(profileId: profileId)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data)
        else {
            isShowingSavedList = !pages.isEmpty
            hasLoaded = hasLoaded || !appState.isOnline
            return
        }
        pages = saved.pages
        counts = saved.counts
        isCategoryOff = saved.isCategoryOff
        zone = saved.zone.flatMap(TimeZone.init(identifier:))
        titles = NotificationNoteInfo.cached(ids: saved.pages.values.flatMap { $0.entries.map(\.noteId) }, profileId: profileId)
        isShowingSavedList = true
        hasLoaded = true
    }

    private func save(profileId: String) {
        let saved = Saved(pages: pages, counts: counts, zone: zone?.identifier, isCategoryOff: isCategoryOff)
        do {
            try FileManager.default.createDirectory(at: NotificationCenterStore.defaultDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(
                to: Self.fileURL(profileId: profileId), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            Log.sync.error("Couldn't save the list of reminders: \(error)")
        }
    }

    static func fileURL(profileId: String, directory: URL = NotificationCenterStore.defaultDirectory) -> URL {
        let safe = profileId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? profileId
        return directory.appendingPathComponent("reminders-\(safe).json")
    }
}

extension ReminderListEntry {
    /// "Dec 26, 2026, 9:00 AM", with the end where the reminder has one: the dates of this occurrence.
    var datesText: String {
        guard let start = ReminderIdentity.localMinutes(occurrence) else { return occurrence }
        let hasTime = occurrence.contains("T")
        let startText = ReminderScheduler.localText(start, hasTime: hasTime)
        guard let times = ReminderIdentity.eventTimes(
            startDate: reminder.startDate, startTime: reminder.startTime, endDate: reminder.endDate, endTime: reminder.endTime
        ), let end = times.end else { return startText }
        // A whole day's end is the midnight after its last day.
        let length = end - times.start - (times.isAllDay ? ReminderIdentity.minutesPerDay : 0)
        guard length > 0 else { return startText }
        let isSameDay = ReminderWallClock.day(start) == ReminderWallClock.day(start + length)
        return startText + " – " + (isSameDay ? TaskDateText.format(start + length, "jjmm") : ReminderScheduler.localText(start + length, hasTime: hasTime))
    }

    /// The card that takes a new state of the task: the one of its own due date, not of a date in a label.
    var markCard: ReminderMarkOffer.Card? {
        guard let card, reminder.isDueDate, attributeId == nil else { return nil }
        return ReminderMarkOffer.Card(ref: card, noteId: noteId, occurrence: occurrence)
    }
}
