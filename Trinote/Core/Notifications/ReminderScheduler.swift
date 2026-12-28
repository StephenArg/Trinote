import Foundation
import UserNotifications

/// Reminders that ring while Trinote is closed: the next two weeks of the server's reminders (`#reminder` labels),
/// set up as iOS notifications at the times the server will raise their cards, in Trilium's reminder time zone.
/// The 50 soonest, since iOS keeps 64 waiting per app.
@MainActor
final class ReminderScheduler {
    static let shared = ReminderScheduler()

    nonisolated static let horizonDays = 14
    nonisolated static let limit = 50

    private let center = UNUserNotificationCenter.current()
    private var lastRun: [String: Date] = [:]
    /// The search costs the server a read of every reminder: not more often than this unless asked.
    private static let minimumInterval: TimeInterval = 5 * 60

    // MARK: - The switch (Settings → Notifications → Reminders on This iPhone)

    private static func enabledKey(profileId: String) -> String { "reminders.onDevice.\(profileId)" }

    static func isEnabled(profileId: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey(profileId: profileId)) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, profileId: String, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey(profileId: profileId))
    }

    static func forget(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: enabledKey(profileId: profileId))
    }

    // MARK: - Identifiers

    nonisolated static func identifierPrefix(profileId: String) -> String { "reminder.\(profileId)." }

    /// One per notification: a reminder that notifies about the start and the end of an event, or the longhand with
    /// several lead times, gives one result for each, with the same definition and occurrence.
    nonisolated static func identifier(profileId: String, reminder: ReminderInfo, occurrence: ReminderOccurrenceInfo) -> String {
        "\(identifierPrefix(profileId: profileId))\(reminder.definition).\(occurrence.date)T\(occurrence.time ?? "allday")"
            + ".\(reminder.isAboutEnd ? "end" : "start").\(reminder.leadMinutes)m"
    }

    /// A snooze set up on the device; the schedule leaves these alone.
    nonisolated static func snoozeIdentifier(profileId: String) -> String {
        "\(identifierPrefix(profileId: profileId))snoozed.\(UUID().uuidString)"
    }

    // MARK: - Scheduling

    /// Reads the coming reminders and sets them up, replacing the last set. Nothing while the switch is off, banners
    /// aren't allowed, the Reminders category is off, or the server has no reminder time zone (Trilium raises nothing
    /// then either).
    func reschedule(
        client: any TriliumClientProtocol,
        profileId: String,
        options: NotificationOptions,
        noteInfo: (String) -> NotificationNoteInfo?,
        force: Bool = false,
        now: Date = .now
    ) async {
        if !force, let last = lastRun[profileId], now.timeIntervalSince(last) < Self.minimumInterval { return }
        // The Reminders category turned off in Trilium: the server raises no reminder cards, so nothing rings here.
        guard Self.isEnabled(profileId: profileId), !options.disabledCategories.contains("reminder"),
              let timeZone = options.timeZone else {
            await removeScheduled(profileId: profileId, keeping: [])
            return
        }
        let alerts = NotificationAlertCenter.shared
        await alerts.refreshAuthorizationStatus()
        guard alerts.authorizationStatus != .denied else { return }
        lastRun[profileId] = now
        let reminders: [ReminderInfo]
        let cardIds: [String: Set<String>]
        do {
            reminders = try await client.searchReminders(
                range: Self.searchRange(from: now, timeZone: timeZone),
                includeAdvanceNotification: true,
                limit: Self.limit
            )
            cardIds = reminders.isEmpty ? [:] : try await Self.cardIds(client: client)
        } catch {
            lastRun[profileId] = nil
            Log.sync.warning("Reminders: couldn't read the coming reminders: \(error)")
            return
        }
        // Asked the first time there is a reminder to set up (only while the app is in front).
        if reminders.contains(where: { $0.occurrence?.isDismissed == false && $0.isSuppressed != true }), !(await alerts.requestAuthorizationIfNeeded()) {
            lastRun[profileId] = nil
            return
        }
        var kept: Set<String> = []
        for reminder in reminders {
            // A task that is done or cancelled doesn't ring (the server raises no card either).
            guard reminder.isSuppressed != true, let occurrence = reminder.occurrence, !occurrence.isDismissed,
                  let components = Self.triggerComponents(for: occurrence, timeZone: timeZone),
                  let fireDate = Calendar(identifier: .gregorian).date(from: components), fireDate > now
            else { continue }
            let identifier = Self.identifier(profileId: profileId, reminder: reminder, occurrence: occurrence)
            guard kept.insert(identifier).inserted else { continue }
            let content = Self.content(
                for: reminder,
                occurrence: occurrence,
                hasEndNotification: ReminderIdentity.hasEndNotification(reminder, among: reminders),
                cardIds: cardIds[ReminderIdentity.listKey(reminder)] ?? [],
                profileId: profileId,
                options: options,
                note: noteInfo(reminder.noteId)
            )
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            )
            do {
                try await center.add(request)
                if let local = NotificationAlertCenter.LocalReminder(info: content.userInfo, date: fireDate) {
                    alerts.recordAlarm(identifier: identifier, reminder: local, profileId: profileId, now: now)
                }
            } catch {
                Log.sync.warning("Reminders: couldn't set up a reminder: \(error)")
            }
        }
        await removeScheduled(profileId: profileId, keeping: kept)
    }

    /// The ids of the cards the coming reminders will have, from Trilium's list of reminders. Empty from a server
    /// without that route: the ids are then computed (`ReminderIdentity`).
    private static func cardIds(client: any TriliumClientProtocol) async throws -> [String: Set<String>] {
        do {
            let page = try await client.listReminders(ReminderListRequest(statuses: ["upcoming"], ignoreHoistedNote: true, limit: 4 * limit))
            return ReminderIdentity.cardIds(in: page.entries)
        } catch {
            if case .notFound = APIError.from(error) { return [:] }
            throw error
        }
    }

    /// Takes away this server's reminders on the device, except `keeping` and snoozes.
    func removeScheduled(profileId: String, keeping: Set<String>) async {
        let prefix = Self.identifierPrefix(profileId: profileId)
        let snoozePrefix = prefix + "snoozed."
        let gone = await center.pendingNotificationRequests().map(\.identifier).filter {
            $0.hasPrefix(prefix) && !$0.hasPrefix(snoozePrefix) && !keeping.contains($0)
        }
        if !gone.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: gone)
            NotificationAlertCenter.shared.forgetAlarms(identifiers: Set(gone), profileId: profileId)
        }
    }

    /// Rings a snoozed reminder again on the device when the snooze ends (the server raises its card then too).
    func scheduleSnoozeRing(title: String, body: String, info: [String: String], after duration: ReminderDuration, soundEnabled: Bool, now: Date = .now) async {
        guard let profileId = info[NotificationAlertCenter.InfoKey.profileId] else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        Self.applyPriority(info[NotificationAlertCenter.InfoKey.priority], soundEnabled: soundEnabled, to: content)
        content.threadIdentifier = "trinote.\(profileId)"
        content.categoryIdentifier = info[NotificationAlertCenter.InfoKey.asksForReschedule] == "true"
            ? NotificationAlertCenter.reminderRescheduleCategoryId
            : NotificationAlertCenter.reminderCategoryId
        typealias Key = NotificationAlertCenter.InfoKey
        var snoozedInfo = info
        // The server raises a new generation of the same card when the snooze ends, with another `raisedAt`: the
        // answer to this ring looks the card up again by its id.
        snoozedInfo[Key.kind] = NotificationAlertCenter.Kind.reminder
        if let cardId = info[Key.cardId] { snoozedInfo[Key.boundCardId] = cardId }
        snoozedInfo[Key.cardId] = nil
        snoozedInfo[Key.raisedAt] = nil
        snoozedInfo[Key.notificationId] = nil
        if info[Key.cardId] != nil { snoozedInfo[Key.cardIds] = nil }
        for key in [Key.title, Key.body, Key.deliveredAt] { snoozedInfo[key] = nil }
        content.userInfo = snoozedInfo
        let interval = max(60, duration.end(from: now).timeIntervalSince(now))
        let identifier = Self.snoozeIdentifier(profileId: profileId)
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        )
        do {
            try await center.add(request)
            if let local = NotificationAlertCenter.LocalReminder(info: snoozedInfo, date: now.addingTimeInterval(interval)) {
                NotificationAlertCenter.shared.recordAlarm(identifier: identifier, reminder: local, profileId: profileId, now: now)
            }
        } catch {
            Log.sync.warning("Reminders: couldn't set up a snooze ring: \(error)")
        }
    }

    // MARK: - Pieces (tested)

    /// `YYYY-MM-DD -> YYYY-MM-DD`, today through `horizonDays` ahead in the reminder zone. Explicit dates, since
    /// `TODAY` would be the server's day.
    nonisolated static func searchRange(from now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let end = calendar.date(byAdding: .day, value: horizonDays, to: now) ?? now
        return "\(dayText(now, calendar: calendar)) -> \(dayText(end, calendar: calendar))"
    }

    private nonisolated static func dayText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The wall clock the occurrence notifies at, in the reminder zone (so iOS rings at the right moment across a
    /// daylight-saving change and when the device is in another zone).
    nonisolated static func triggerComponents(for occurrence: ReminderOccurrenceInfo, timeZone: TimeZone) -> DateComponents? {
        let day = occurrence.notifyDate.split(separator: "-").compactMap { Int($0) }
        let time = occurrence.notifyTime.split(separator: ":").compactMap { Int($0) }
        guard day.count == 3, time.count >= 2 else { return nil }
        var components = DateComponents()
        components.calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar
        }()
        components.timeZone = timeZone
        components.year = day[0]
        components.month = day[1]
        components.day = day[2]
        components.hour = time[0]
        components.minute = time[1]
        return components
    }

    nonisolated static func content(
        for reminder: ReminderInfo,
        occurrence: ReminderOccurrenceInfo,
        hasEndNotification: Bool,
        cardIds: Set<String> = [],
        profileId: String,
        options: NotificationOptions,
        note: NotificationNoteInfo?
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        // A banner can show on the lock screen: a protected note's title stays hidden.
        if let note, !note.isProtected, !note.title.isEmpty {
            content.title = note.title
        } else {
            content.title = NotificationText.categoryTitle("reminder")
        }
        content.body = body(for: reminder, occurrence: occurrence, hasEndNotification: hasEndNotification)
        applyPriority(reminder.priority, soundEnabled: options.soundEnabled, to: content)
        content.threadIdentifier = "trinote.\(profileId)"
        let asksForReschedule = reminder.askForReschedule == true
        content.categoryIdentifier = asksForReschedule
            ? NotificationAlertCenter.reminderRescheduleCategoryId
            : NotificationAlertCenter.reminderCategoryId
        typealias Key = NotificationAlertCenter.InfoKey
        var info: [String: String] = [
            Key.kind: NotificationAlertCenter.Kind.reminder,
            Key.profileId: profileId,
            Key.noteId: reminder.noteId,
            Key.definition: reminder.definition,
            Key.occurrence: "\(occurrence.notifyDate) \(occurrence.notifyTime)",
            Key.occurrenceTag: ReminderIdentity.occurrenceTag(date: occurrence.date, time: occurrence.time),
        ]
        // What finds the server's card when the alarm is answered.
        let keys = ReminderIdentity.candidateKeys(for: reminder)
        if !keys.isEmpty { info[Key.keys] = keys.joined(separator: ",") }
        if !cardIds.isEmpty { info[Key.cardIds] = cardIds.sorted().joined(separator: ",") }
        if let priority = reminder.priority { info[Key.priority] = priority }
        if let minutes = reminder.snoozeMinutes, minutes > 0 {
            info[Key.snooze] = ReminderDuration(days: minutes / ReminderDuration.minutesPerDay, minutes: minutes % ReminderDuration.minutesPerDay).serverText
        }
        if asksForReschedule { info[Key.asksForReschedule] = "true" }
        content.userInfo = info
        return content
    }

    /// A `low` reminder arrives quietly, in Notification Center without a banner or sound, as Trilium raises its card
    /// without a toast; `medium` and `high` ones ring.
    nonisolated static func applyPriority(_ priority: String?, soundEnabled: Bool, to content: UNMutableNotificationContent) {
        if priority == "low" {
            content.interruptionLevel = .passive
            content.sound = nil
        } else {
            content.interruptionLevel = .active
            content.sound = soundEnabled ? .default : nil
        }
    }

    /// Trilium's text of a reminder card (`buildLiveCard`): the description, or the default text without one. A
    /// reminder that also notifies about the end, and a due date, have the default text first and the description on
    /// the next line.
    nonisolated static func body(for reminder: ReminderInfo, occurrence: ReminderOccurrenceInfo, hasEndNotification: Bool) -> String {
        let text = defaultText(for: reminder, occurrence: occurrence, hasEndNotification: hasEndNotification)
        guard let description = reminder.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return text }
        return hasEndNotification || reminder.isDueDate ? "\(text)\n\(description)" : description
    }

    /// Trilium's `getDefaultText`: "Scheduled for" the start; for a reminder that also notifies about the end,
    /// "Starts at" the start or "Ends at" the end, "on" for a whole day. A whole day ends on its last day.
    nonisolated static func defaultText(for reminder: ReminderInfo, occurrence: ReminderOccurrenceInfo, hasEndNotification: Bool) -> String {
        let hasTime = occurrence.time != nil
        guard let start = ReminderIdentity.localMinutes(date: occurrence.date, time: occurrence.time) else {
            return String(localized: "Scheduled for \([occurrence.date, occurrence.time].compactMap { $0 }.joined(separator: " ")).", comment: "Reminder banner text without a description: its start (Trilium's wording)")
        }
        if reminder.isAboutEnd {
            let duration = ReminderIdentity.eventTimes(
                startDate: reminder.startDate, startTime: reminder.startTime, endDate: reminder.endDate, endTime: reminder.endTime
            )?.durationMinutes
            let endMinutes = duration.map { start + $0 - (hasTime ? 0 : ReminderIdentity.minutesPerDay) } ?? start
            let end = localText(endMinutes, hasTime: hasTime)
            return hasTime
                ? String(localized: "Ends at \(end).", comment: "Reminder banner text about the end of an event with a time (Trilium's wording)")
                : String(localized: "Ends on \(end).", comment: "Reminder banner text about the last day of a whole-day event (Trilium's wording)")
        }
        let startText = localText(start, hasTime: hasTime)
        if reminder.isDueDate {
            return String(localized: "Due on \(startText).", comment: "Reminder banner text about the due date of a task (Trilium's wording)")
        }
        guard hasEndNotification else {
            return String(localized: "Scheduled for \(startText).", comment: "Reminder banner text without a description: its start (Trilium's wording)")
        }
        return hasTime
            ? String(localized: "Starts at \(startText).", comment: "Reminder banner text about the start of an event with a time that also notifies about its end (Trilium's wording)")
            : String(localized: "Starts on \(startText).", comment: "Reminder banner text about the first day of a whole-day event that also notifies about its end (Trilium's wording)")
    }

    /// A wall-clock time in the reminder zone (local minutes) as this device writes dates: day, short month, year,
    /// and the time, as Trilium's formatter.
    nonisolated static func localText(_ minutes: Int, hasTime: Bool, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(hasTime ? "yMMMdjjmm" : "yMMMd")
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(minutes) * 60))
    }
}

/// A pulled change the reminders on this device depend on: a reminder label added, changed or removed, or a note
/// deleted. The server reads `#reminder`, its `reminder:…` options, the longhand `startDate` / `startTime` / `endDate` /
/// `endTime` with their `recurrence`, its `recurrenceException` dates and the `calendar:…` labels that rename them, and
/// `notificationGroup` for the title. For the due date of a task: `#due`, its `due:…` options, `dueDate`, `dueTime`,
/// `taskRecurrence`, `taskSeries`, and `taskState`, since a closed task doesn't ring. Without this the alarms changed
/// only at the next read of the list, so a reminder added while Trinote was open, then closed, never rang on the phone.
enum ReminderSyncSignal {
    private static let labels: Set<String> = [
        "reminder", "due",
        "startdate", "starttime", "enddate", "endtime", "recurrence", "recurrenceexception",
        "duedate", "duetime", "taskrecurrence", "taskseries", "taskstate",
        "notificationgroup",
    ]
    private static let prefixes = ["reminder:", "due:"]
    /// Of the `calendar:` labels only these name the labels of an event's dates; the others style the calendar.
    private static let calendarNames: Set<String> = [
        "calendar:startdate", "calendar:starttime", "calendar:enddate", "calendar:endtime", "calendar:recurrence",
    ]

    static func isReminderLabel(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return labels.contains(lowered) || calendarNames.contains(lowered) || prefixes.contains(where: lowered.hasPrefix)
    }

    static func touches(entityName: String, row: [String: Any]?) -> Bool {
        switch entityName {
        case "attributes":
            return (row?["name"] as? String).map(isReminderLabel) ?? false
        case "notes":
            return FlexJSON.bool(row?["isDeleted"])
        default:
            return false
        }
    }
}
