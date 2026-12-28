import Foundation

// Trilium sync 42+ notifications (`packages/commons/src/lib/notifications.ts`) and reminder cards
// (`packages/commons/src/lib/reminders/api.ts`), as `GET /api/notifications` and the reminder routes answer.
// Enumerated fields stay strings, so a value a later Trilium adds doesn't make a whole page unreadable.

/// One generation of a stored notification, newest first in a page.
struct TriliumNotificationItem: Codable, Identifiable, Equatable, Sendable {
    /// The generation's own id; a new raise of the same `id` is a new generation.
    let notificationId: String
    /// The notification's id, the same across its generations.
    let id: String
    /// When the generation was raised, UTC `YYYY-MM-DD HH:mm:ss.SSSZ`.
    let raisedAt: String
    var updatedAt: String?
    var revision: String?
    /// `general`, `reminder`, `security`, `softwareUpdate`.
    var category: String
    /// `standard` or `persistent`; a persistent one is dismissed only by its handler or by Dismiss Anyway.
    var type: String
    /// `low`, `medium` or `high`.
    var attentionLevel: String
    /// `pending`, `seen` or `read`.
    var state: String
    /// A built-in producer (`trilium:reminders`), `script:<noteId>`, `etapi:<tokenId>`, `etapi` or `client`.
    var producer: String?
    var tag: String?
    var noteId: String?
    var etapiTokenName: String?
    var title: String?
    var description: String?
    var icon: String?
    var link: String?
    var progress: Double?
    var progressLabel: String?
    var actions: [TriliumNotificationAction]?
    var handler: String?
    var sensitive: Bool?
    /// Readable only inside a protected session (the server decrypts it then).
    var protectedTitle: String?
    var protectedDescription: String?

    /// Identifies the generation, which is what the panel lists.
    var listId: String { notificationId }

    var ref: TriliumNotificationRef { TriliumNotificationRef(id: id, raisedAt: raisedAt) }
    var isPending: Bool { state == "pending" }
    var isUnread: Bool { state != "read" }
    var isPersistent: Bool { type == "persistent" }
    var isStandard: Bool { !isPersistent }
    /// A card with Snooze and Dismiss: of a reminder, or of the due date of a task (`trilium:reminders:due`).
    var isReminderCard: Bool { TriliumNotificationConstants.isReminderHandler(handler) }
    var raisedDate: Date? { TriliumNotificationConstants.parseDate(raisedAt) }
}

struct TriliumNotificationAction: Codable, Equatable, Sendable {
    let id: String
    let caption: String?
    let icon: String?
}

/// Names a generation in the state and dismiss routes.
struct TriliumNotificationRef: Codable, Hashable, Sendable {
    let id: String
    let raisedAt: String
}

/// The counts of the whole list, on the first page only.
struct TriliumNotificationCounts: Codable, Equatable, Sendable {
    var total: Int
    var pending: Int
    /// Pending and seen.
    var unread: Int
    var live: Int?
    var dailyBudgetReached: [String]?
}

/// A transient notification (progress of a server task, for example), kept only while its producer refreshes it.
struct TriliumTransientNotification: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var producer: String?
    var etapiTokenName: String?
    var createdAt: String?
    var title: String?
    var description: String?
    var protectedTitle: String?
    var protectedDescription: String?
    var icon: String?
    var noteId: String?
    var link: String?
    /// 0–1, or negative while how far it has got isn't known.
    var progress: Double?
    var progressLabel: String?
    var actions: [TriliumNotificationAction]?
    var handler: String?

    /// The notice of a new Trilium release, with the version its Skip action names.
    var isSoftwareUpdate: Bool { handler == TriliumNotificationConstants.softwareUpdateHandler }
    var skippableVersion: String? {
        guard isSoftwareUpdate else { return nil }
        let prefix = TriliumNotificationConstants.skipUpdateActionPrefix
        return actions?.first { $0.id.hasPrefix(prefix) }.map { String($0.id.dropFirst(prefix.count)) }?.nilIfEmpty
    }
}

/// `GET /api/notifications[?after=]`: one page of the list, newest first.
struct TriliumNotificationPage: Codable, Equatable, Sendable {
    var notifications: [TriliumNotificationItem]
    /// The cursor of the next page (`?after=`); absent on the last page.
    var next: String?
    var changeId: Int64?
    var counts: TriliumNotificationCounts?
    var transients: [TriliumTransientNotification]?
    var transientSeq: Int?
}

/// `POST /api/notifications/dismiss`: `{ refused }`, how many of the named generations the server kept (persistent
/// ones asked with `user`).
struct TriliumNotificationDismissResult: Decodable, Sendable {
    var refused: Int

    private enum CodingKeys: String, CodingKey { case refused }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let count = try? container.decode(Int.self, forKey: .refused) {
            refused = count
        } else {
            // Read as a count should a later Trilium list the refs instead.
            refused = (try? container.decode([TriliumNotificationRef].self, forKey: .refused))?.count ?? 0
        }
    }
}

// MARK: - Reminder cards

/// `GET /api/reminders/notification/:id`: what Snooze offers first and whether Dismiss asks for a new date.
struct ReminderPromptInfo: Codable, Equatable, Sendable {
    let snooze: String
    /// The reminder wants a new date with its Dismiss, and doesn't repeat.
    let asksForReschedule: Bool
    let isEntryDate: Bool
    /// `reminder`, or `due` for the due date of a task (Trilium v0.109+).
    var reminderClass: String?
    /// The start of the reminder, `YYYY-MM-DD` or `YYYY-MM-DD HH:mm`, wall clock in the reminder time zone. Absent
    /// while the server lacks the reminder.
    var start: String?
    /// Its end as a shorthand writes it: `YYYY-MM-DD`, `HH:mm` or both.
    var end: String?
    /// Only in the prompt of one generation of the card, and only while that card takes a state of its task.
    var mark: ReminderMarkInfo?

    private enum CodingKeys: String, CodingKey {
        case snooze, asksForReschedule, isEntryDate, start, end, mark
        case reminderClass = "class"
    }
}

/// Names the reminder that a dismissal moved on, for `POST /api/reminders/reschedule` (Trilium's main branch before
/// the release of v0.109, which takes the new date in the Dismiss itself).
struct ReminderReference: Codable, Equatable, Sendable {
    let id: String
    let raisedAt: String
    let noteId: String
    let revision: String
}

/// `POST /api/reminders/dismiss` before the release of v0.109: `{}`, or the reminder to move.
struct ReminderDismissResponse: Codable, Equatable, Sendable {
    struct Reschedule: Codable, Equatable, Sendable {
        let reference: ReminderReference
    }

    let reschedule: Reschedule?
}

/// An occurrence of a reminder found by `POST /api/reminders/search`, wall clock in `reminderTimeZone`.
struct ReminderOccurrenceInfo: Codable, Equatable, Sendable {
    /// `YYYY-MM-DD`.
    let date: String
    /// `HH:mm`; absent for an all-day reminder.
    let time: String?
    /// When it notifies (the advance notice applied).
    let notifyDate: String
    let notifyTime: String
    let isDismissed: Bool
}

/// One notification of a reminder, as `POST /api/reminders/search` returns it. A reminder that notifies about the
/// start and the end of an event gives two results, one for each (`notifyBefore`).
struct ReminderInfo: Codable, Equatable, Sendable {
    let noteId: String
    /// `reminder:<noteId>` for the longhand, `reminder:<noteId>@<value>` for a shorthand label with that value. Both
    /// notifications of a reminder have the same one. A due date's starts with `due:` instead.
    let definition: String
    /// `due` for the due date of a task (Trilium v0.109+); absent for every other reminder.
    var reminderClass: String?
    /// `start` or `end`: the notification this result is about. Absent from servers before Trilium PR #13101, whose
    /// reminders notify about the start only.
    var notifyBefore: String?
    /// The dates as the labels write them; for a repeating reminder, the first of the series.
    let startDate: String
    var startTime: String?
    var endDate: String?
    var endTime: String?
    /// The rule line with its `RRULE:` prefix, as written.
    var recurrence: String?
    var description: String?
    /// The lead times in minutes, 1,440 for each day. Without the start's, it notifies at the start; without the
    /// end's, there is no notification about the end. A longhand result has only its own notification's.
    var notifyBeforeStartMinutes: ReminderLeadMinutes?
    var notifyBeforeEndMinutes: ReminderLeadMinutes?
    /// `low` or `high`; `medium` without it.
    var priority: String?
    var snoozeMinutes: Int?
    var askForReschedule: Bool?
    /// The note is a task that is done or cancelled, so nothing rings until it is reopened.
    var isSuppressed: Bool?
    var occurrence: ReminderOccurrenceInfo?

    private enum CodingKeys: String, CodingKey {
        case noteId, definition, notifyBefore, startDate, startTime, endDate, endTime, recurrence, description
        case notifyBeforeStartMinutes, notifyBeforeEndMinutes, priority, snoozeMinutes, askForReschedule
        case isSuppressed, occurrence
        case reminderClass = "class"
    }

    init(noteId: String, definition: String, notifyBefore: String? = nil, startDate: String) {
        self.noteId = noteId
        self.definition = definition
        self.notifyBefore = notifyBefore
        self.startDate = startDate
    }

    var isAboutEnd: Bool { notifyBefore == "end" }
    var isDueDate: Bool { reminderClass == TriliumNotificationConstants.dueReminderClass }

    /// The lead time of this result's own notification, in minutes.
    var leadMinutes: Int {
        (isAboutEnd ? notifyBeforeEndMinutes : notifyBeforeStartMinutes)?.minutes ?? 0
    }

    var priorityLevel: String { priority ?? "medium" }

    /// The value of the `#reminder` label of a shorthand; nil for the longhand.
    var shorthandValue: String? {
        guard let at = definition.firstIndex(of: "@") else { return nil }
        return String(definition[definition.index(after: at)...])
    }
}

/// A lead time of a search result: minutes, or `false` for a notification that is off.
enum ReminderLeadMinutes: Codable, Equatable, Sendable {
    case minutes(Int)
    case off

    var minutes: Int? {
        if case .minutes(let value) = self { return value }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .minutes(value)
        } else if (try? container.decode(Bool.self)) == false {
            self = .off
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "A lead time is minutes or false")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .minutes(let value): try container.encode(value)
        case .off: try container.encode(false)
        }
    }
}

// MARK: - The list of reminders (Trilium v0.109+)

/// `POST /api/reminders/list`. Every field is optional.
struct ReminderListRequest: Encodable, Equatable, Sendable {
    var statuses: [String]?
    var search: String?
    var ancestorNoteId: String?
    var ignoreHoistedNote: Bool?
    var direction: String?
    var cursor: Cursor?
    var anchor: String?
    var limit: Int?

    struct Cursor: Codable, Equatable, Sendable {
        let time: String
        let id: String
    }
}

/// One notification of a reminder in the list, about the start or the end of its event.
struct ReminderListEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// The id of its cards (`trilium:reminders:…`), or `off:` and its definition.
    let id: String
    let noteId: String
    /// `upcoming`, `overdue`, `dismissed` or `off`.
    let status: String
    /// When the notification comes or came, UTC.
    let time: String
    /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`, wall clock in the reminder time zone.
    let occurrence: String
    var snoozedUntil: String?
    /// The card that waits (`overdue` only), for the answer routes.
    var card: TriliumNotificationRef?
    var attributeId: String?
    var group: String?
    /// Whether the reminder notifies about both the start and the end, each with an entry of its own.
    var hasBothNotifications: Bool?
    let reminder: ReminderInfo

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(time)
    }
}

/// `POST /api/reminders/status`: what the reminder icon of a note in the tree shows.
struct ReminderNoteStatus: Codable, Equatable, Sendable {
    /// `due` for the due date of a task; absent for every other reminder.
    var reminderClass: String?
    /// `scheduled`, `due`, `snoozed` or `dismissed`.
    let status: String
    /// When the notification is due, UTC.
    let time: String
    /// When its snooze ends, UTC.
    var until: String?

    private enum CodingKeys: String, CodingKey {
        case status, time, until
        case reminderClass = "class"
    }
}

/// A reminder label that reaches a note, as this device saw it just before it asked the server to delete the reminder.
struct ReminderSeenLabel: Encodable, Equatable, Sendable {
    let attributeId: String
    let name: String
    let value: String
    let isInheritable: Bool
}

struct ReminderListPage: Decodable, Equatable, Sendable {
    let entries: [ReminderListEntry]
    let hasMore: Bool
    let anchor: String
    /// Entries in each status, whatever `statuses` asked for.
    let counts: [String: Int]
    let revision: String
    var zone: String?
    var isCategoryOff: Bool?
}

// MARK: - Errors

/// A notification or reminder route refused, with Trilium's `{ "code": … }`.
struct TriliumNotificationAPIError: LocalizedError, Equatable, Sendable {
    let code: String
    let statusCode: Int

    /// The card changed since it was read: the list is out of date.
    var isStale: Bool { code == "stale" || code == "stale-revision" }
    /// Another date may be accepted.
    var isAboutDate: Bool { code == "date-passed" || code == "date-unwritable" }

    var errorDescription: String? {
        switch code {
        case "stale", "stale-revision":
            return String(localized: "This reminder was changed on another device, so its date was not changed.", comment: "Reminder answer refused: changed elsewhere (Trilium's wording)")
        case "date-passed":
            return String(localized: "This date has passed. Enter a later one.", comment: "Reminder reschedule refused: date passed (Trilium's wording)")
        case "date-unwritable":
            return String(localized: "This reminder can’t be moved to this date. Enter another one.", comment: "Reminder reschedule refused (Trilium's wording)")
        case "read-only":
            return String(localized: "The database is read-only, so the reminder cannot be answered.", comment: "Reminder answer refused: read-only database (Trilium's wording)")
        case "not-initialized":
            return String(localized: "Trilium is not ready yet. Try again in a moment.", comment: "Notification route refused: database not open yet (Trilium's wording)")
        case "invalid-duration":
            return String(localized: "Enter a delay such as 10m, 1h 30m or 1d.", comment: "Snooze refused: unreadable delay (Trilium's wording)")
        case "budget", "rate-limit":
            return String(localized: "Too many requests at once. Try again in a moment.", comment: "Notification route refused: rate limited")
        case "not-found":
            return String(localized: "This notification is gone.", comment: "Notification route refused: the notification no longer exists")
        default:
            return String(localized: "The reminder could not be answered.", comment: "Reminder answer failed (Trilium's wording)")
        }
    }

    /// Reads `{ "code": … }` from a refused notification or reminder route.
    static func from(statusCode: Int, body: Data) -> TriliumNotificationAPIError? {
        struct Body: Decodable { let code: String? }
        guard let code = (try? JSONDecoder().decode(Body.self, from: body))?.code, !code.isEmpty else { return nil }
        return TriliumNotificationAPIError(code: code, statusCode: statusCode)
    }
}

enum TriliumNotificationConstants {
    /// The handler (and producer) of reminder cards, whose actions are Snooze and Dismiss. Another class of
    /// reminders adds its name: `trilium:reminders:due` for the due dates of tasks.
    static let reminderHandler = "trilium:reminders"
    static let dueReminderClass = "due"

    static func isReminderHandler(_ handler: String?) -> Bool {
        handler == reminderHandler || handler?.hasPrefix(reminderHandler + ":") == true
    }

    static let reminderProducer = "trilium:reminders"
    /// A page of `GET /api/notifications`.
    static let pageSize = 200
    /// The most refs one state or dismiss request takes; the web client sends at most 200 at a time.
    static let refsPerRequest = 200
    /// The categories, in Trilium's order. v0.109 has no category for software updates: its notice of a new release
    /// is a transient notification instead.
    static func categories(isV0109: Bool) -> [String] {
        ["general", "reminder", "security"] + (isV0109 ? [] : ["softwareUpdate"])
    }

    /// The handler of the notice of a new Trilium release, its action to skip the release (followed by the version),
    /// and the page its other action opens (Trilium's `app_startup.ts`).
    static let softwareUpdateHandler = "trilium:software-update"
    static let skipUpdateActionPrefix = "skip:"
    static let releasesPage = URL(string: "https://github.com/TriliumNext/Trilium/releases/latest")!

    /// Trilium's UTC date-times: `2026-12-09 12:00:00.000Z` (space or `T`, with or without milliseconds).
    static func parseDate(_ text: String) -> Date? {
        let normalized = text.replacingOccurrences(of: " ", with: "T")
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: normalized) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: normalized)
    }
}
