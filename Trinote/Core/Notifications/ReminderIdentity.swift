import Foundation

/// Which card of the server a reminder that rang on this device is, as Trilium's guide describes it ("Finding the card
/// of a search result", `docs/Developer Guide/…/Interacting with reminders.md`): the card's `id` is computed from the
/// reminder's key and two synced options, and the key from what the reminder's labels write. A port of
/// `apps/server/src/services/reminders/identity.ts`, of the end anchor of `definitions.ts` and `event_dates.ts`, and
/// of the items of the shorthand (`packages/commons/src/lib/reminders/shorthand.ts`).
enum ReminderIdentity {
    static let keyLength = 12
    static let idPrefix = "trilium:reminders:"

    // MARK: - The hash

    /// Trilium's `hashedBlobId(JSON.stringify(values))`: 20 letters and digits.
    static func hash(_ values: [String]) -> String {
        TriliumBlobId.of(Data(jsonText(values).utf8))
    }

    /// An array of strings as `JSON.stringify` writes it: no spaces, `/` and non-ASCII as they are, control
    /// characters as their short escapes or lowercase `\u00xx`. (JSONSerialization writes `\/`.)
    static func jsonText(_ values: [String]) -> String {
        "[" + values.map(jsonString).joined(separator: ",") + "]"
    }

    private static func jsonString(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\u{08}": result += "\\b"
            case "\u{0C}": result += "\\f"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    // MARK: - Keys and ids

    /// The key of a reminder in its note: what decides when it notifies. A notification about the end also hashes
    /// the anchor of the end, and one of the due date of a task its class.
    static func key(
        anchorId: String?, start: String, recurrence: String?, leadTime: ReminderDuration, endAnchor: String?,
        reminderClass: String? = nil
    ) -> String {
        let rule = recurrence?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        var values = ["v1", anchorId ?? "", start, rule, leadTime.serverText]
        if let endAnchor {
            values.append(contentsOf: ["end", endAnchor])
        }
        if let reminderClass {
            values.append(contentsOf: ["class", reminderClass])
        }
        return String(hash(values).prefix(keyLength))
    }

    /// The `id` of a reminder's card: `zone` is `reminderTimeZone` as stored, `allDayTime` `reminderAllDayTime` as
    /// stored for a reminder without a time, nil for one with a time.
    static func notificationId(noteId: String, key: String, zone: String, allDayTime: String?) -> String {
        idPrefix + hash(["v1", noteId, key, zone, allDayTime ?? ""])
    }

    // MARK: - Local dates and times (minutes since 1970-01-01 00:00 on the wall clock)

    static let minutesPerDay = ReminderDuration.minutesPerDay

    /// The day of a `YYYY-MM-DD` that exists, as Trilium's `parseExistingDate`.
    static func parseExistingDate(_ text: String) -> Int? {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count == 10, scalars[4] == "-", scalars[7] == "-",
              let year = digits(scalars[0..<4]), let month = digits(scalars[5..<7]), let day = digits(scalars[8..<10]),
              (1...12).contains(month), day >= 1, day <= daysInMonth(year: year, month: month)
        else { return nil }
        return dayNumber(year: year, month: month, day: day)
    }

    /// The minutes after midnight of `H:mm` or `HH:mm`, as Trilium's `parseLocalTime`.
    static func parseLocalTime(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let hours = digits(parts[0].unicodeScalars), let minutes = digits(parts[1].unicodeScalars),
              hours <= 23, minutes <= 59
        else { return nil }
        return hours * 60 + minutes
    }

    static func formatLocalDate(_ day: Int) -> String {
        let (year, month, dayOfMonth) = civilDate(day)
        return String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
    }

    /// `YYYY-MM-DDTHH:mm`, or `YYYY-MM-DD` without the time.
    static func formatLocalDateTime(_ minutes: Int, hasTime: Bool) -> String {
        let day = floorDiv(minutes, minutesPerDay)
        guard hasTime else { return formatLocalDate(day) }
        let time = minutes - day * minutesPerDay
        return formatLocalDate(day) + String(format: "T%02d:%02d", time / 60, time % 60)
    }

    /// An occurrence of a search result (`date`, `time`) as local minutes; midnight for a whole day.
    static func localMinutes(date: String, time: String?) -> Int? {
        guard let day = parseExistingDate(date) else { return nil }
        guard let time else { return day * minutesPerDay }
        guard let minutes = parseLocalTime(time) else { return nil }
        return day * minutesPerDay + minutes
    }

    /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`, as the server writes an occurrence.
    static func localMinutes(_ text: String) -> Int? {
        let parts = text.split(separator: "T", maxSplits: 1).map(String.init)
        return parts.first.flatMap { localMinutes(date: $0, time: parts.count > 1 ? parts[1] : nil) }
    }

    /// Days since 1970-01-01 in the proleptic Gregorian calendar.
    static func dayNumber(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = floorDiv(shiftedYear, 400)
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    static func civilDate(_ dayNumber: Int) -> (Int, Int, Int) {
        let shifted = dayNumber + 719_468
        let era = floorDiv(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        if month == 2 {
            return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        }
        return [4, 6, 9, 11].contains(month) ? 30 : 31
    }

    private static func digits<Scalars: Collection>(_ scalars: Scalars) -> Int? where Scalars.Element == Unicode.Scalar {
        var value = 0
        for scalar in scalars {
            guard isDigit(scalar) else { return nil }
            value = value * 10 + Int(scalar.value - 48)
        }
        return scalars.isEmpty ? nil : value
    }

    static func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }

    // MARK: - The dates of an event

    /// The start and the end of an event as a reminder reads them, in local minutes (Trilium's `checkEventDates`): a
    /// timed event whose end has no time ends at the end of its end date; a whole day ends at the next midnight.
    struct EventTimes: Equatable {
        let start: Int
        let end: Int?
        let isAllDay: Bool

        /// `YYYY-MM-DD` for a whole day, else `YYYY-MM-DDTHH:mm`: the start that keys hash.
        var startText: String { ReminderIdentity.formatLocalDateTime(start, hasTime: !isAllDay) }

        /// How long the event lasts, in minutes, as the text of a card reads it: a whole day until the midnight after
        /// its last day. Nil without an end.
        var durationMinutes: Int? {
            guard let end else { return nil }
            let scheduleEnd = isAllDay ? (ReminderIdentity.floorDiv(end, minutesPerDay)) * minutesPerDay : end
            return scheduleEnd - start
        }
    }

    /// Nil for dates that don't read, or an end before the start.
    static func eventTimes(startDate: String, startTime: String?, endDate: String?, endTime: String?) -> EventTimes? {
        guard let startDay = parseExistingDate(startDate) else { return nil }
        var endDay: Int?
        if let endDate = endDate?.nilIfEmpty {
            guard let day = parseExistingDate(endDate) else { return nil }
            endDay = day
        }
        var startMinutes: Int?
        if let startTime = startTime?.nilIfEmpty {
            guard let minutes = parseLocalTime(startTime) else { return nil }
            startMinutes = minutes
        }
        var endMinutes: Int?
        if let endTime = endTime?.nilIfEmpty {
            guard let minutes = parseLocalTime(endTime) else { return nil }
            endMinutes = minutes
        }

        // Trilium's `applyEndRules`.
        let isAllDay = startMinutes == nil
        let start = startDay * minutesPerDay + (startMinutes ?? 0)
        var lastDay = endDay ?? (endMinutes != nil ? startDay : nil)
        if isAllDay { lastDay = (lastDay ?? startDay) + 1 }
        var end: Int?
        if let lastDay {
            var value = lastDay * minutesPerDay + (endMinutes ?? 0)
            if endMinutes != nil, value < start { value += minutesPerDay }
            end = value
        }
        let readEnd = end.map { !isAllDay && endMinutes == nil ? $0 + minutesPerDay : $0 }
        if let readEnd, isAllDay ? readEnd <= start : readEnd < start { return nil }
        return EventTimes(start: start, end: readEnd, isAllDay: isAllDay)
    }

    /// Trilium's `getEndAnchor`: the end, or the last day for a start without a time. Nil for an event without an end:
    /// its end doesn't come after its start, or its start has no time and it lasts one day.
    static func endAnchor(_ times: EventTimes) -> String? {
        guard let end = times.end, end > times.start else { return nil }
        if !times.isAllDay { return formatLocalDateTime(end, hasTime: true) }
        let lastDay = floorDiv(end, minutesPerDay) - 1
        return lastDay > floorDiv(times.start, minutesPerDay) ? formatLocalDate(lastDay) : nil
    }

    // MARK: - The items of a shorthand

    /// What the items of a `#reminder` value give a key: its anchor and its two notices (nil = `off`).
    struct ShorthandItems: Equatable {
        var anchorId: String?
        var notifyBeforeStart: ReminderDuration? = ReminderDuration(days: 0, minutes: 0)
        var notifyBeforeEnd: ReminderDuration?
    }

    static let arrows: Set<String> = ["->", "→"]
    static let ruleNames: Set<String> = ["RRULE", "EXDATE", "RDATE", "EXRULE"]
    private static let properties: Set<String> = ["notifybeforestart", "notifyinadvance", "notifybeforeend", "priority", "snooze", "anchorid"]
    private static let flags: Set<String> = ["notifybeforestart", "notifybeforeend", "askforreschedule", "trackongoingprogress"]

    /// Reads the items of a shorthand value as Trilium's `parseReminderShorthand` does; nil for a value it refuses.
    static func shorthandItems(_ value: String) -> ShorthandItems? {
        let schedule = value.firstIndex(of: "|").map { String(value[..<$0]) } ?? value
        let tokens = schedule.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
            .map(String.init)
        guard let first = tokens.first, isDate(first) || isJoined(first) else { return nil }
        var index = 1
        if isDate(first), index < tokens.count, isTime(tokens[index]) { index += 1 }
        if index < tokens.count, arrows.contains(tokens[index]) {
            index += 1
            guard index < tokens.count, isDate(tokens[index]) || isTime(tokens[index]) else { return nil }
            if isDate(tokens[index]) { index += 1 }
            if index < tokens.count, isTime(tokens[index]) { index += 1 }
        }

        var items = ShorthandItems()
        var names = Set<String>()
        for text in tokens.dropFirst(index) {
            if isDate(text) || isTime(text) || isJoined(text) || arrows.contains(text) { return nil }
            if let colon = text.firstIndex(of: ":"), ruleNames.contains(text[..<colon].uppercased()) { continue }
            let equals = text.firstIndex(of: "=")
            let written = (equals.map { String(text[..<$0]) } ?? text).lowercased()
            guard (equals == nil ? flags : properties).contains(written) else { continue }
            let name = written == "notifyinadvance" ? "notifybeforestart" : written
            guard !names.contains(name) else { return nil }
            names.insert(name)
            let itemValue = equals.map { String(text[text.index(after: $0)...]) } ?? "on"
            switch name {
            case "notifybeforestart", "notifybeforeend":
                guard let notice = Notice(itemValue) else { return nil }
                if name == "notifybeforestart" { items.notifyBeforeStart = notice.lead } else { items.notifyBeforeEnd = notice.lead }
            case "anchorid":
                guard isAnchorId(itemValue) else { return nil }
                items.anchorId = itemValue
            default:
                break
            }
        }
        return items
    }

    /// Trilium's `parseReminderNotice`: `on` (a lead time of zero), `off`, or a lead time.
    private enum Notice {
        case off
        case lead(ReminderDuration)

        init?(_ text: String) {
            let value = text.trimmingCharacters(in: .whitespaces).lowercased()
            if value == "on" {
                self = .lead(ReminderDuration(days: 0, minutes: 0))
            } else if value == "off" {
                self = .off
            } else if let duration = ReminderDuration.parse(value, kind: .lead) {
                self = .lead(duration)
            } else {
                return nil
            }
        }

        var lead: ReminderDuration? {
            if case .lead(let duration) = self { return duration }
            return nil
        }
    }

    static func isDate(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        return scalars.count == 10 && scalars[4] == "-" && scalars[7] == "-"
            && [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { isDigit(scalars[$0]) }
    }

    static func isTime(_ text: String) -> Bool {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 2 && (1...2).contains(parts[0].count) && parts[1].count == 2
            && (parts[0] + parts[1]).unicodeScalars.allSatisfy(isDigit)
    }

    static func isJoined(_ text: String) -> Bool {
        guard text.count > 11 else { return false }
        let date = String(text.prefix(10))
        let rest = text.dropFirst(10)
        return isDate(date) && rest.first == "T" && isTime(String(rest.dropFirst()))
    }

    static func isAnchorId(_ text: String) -> Bool {
        (1...32).contains(text.unicodeScalars.count) && text.unicodeScalars.allSatisfy {
            isDigit($0) || ("A"..."Z").contains($0) || ("a"..."z").contains($0) || $0 == "_" || $0 == "-"
        }
    }

    static func isDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 48 && scalar.value <= 57 }

    // MARK: - The keys of a search result

    /// The keys the result's notification can have. One for a shorthand, read from the value of its label. The
    /// longhand gives only minutes, so a lead time of a day or more has a key for each way to write it (`1d`, `24h`
    /// → `1440m`, …). Empty when the result doesn't read. A repeating task whose due date moved keeps the key of its
    /// first date (`#taskSeries`), which a result doesn't tell: the server's list of reminders names that card.
    static func candidateKeys(for reminder: ReminderInfo) -> [String] {
        guard let times = eventTimes(startDate: reminder.startDate, startTime: reminder.startTime, endDate: reminder.endDate, endTime: reminder.endTime)
        else { return [] }
        let anchor = reminder.isAboutEnd ? endAnchor(times) : nil
        if reminder.isAboutEnd, anchor == nil { return [] }

        var anchorId: String?
        let leads: [ReminderDuration]
        if let value = reminder.shorthandValue {
            guard let items = shorthandItems(value),
                  let lead = reminder.isAboutEnd ? items.notifyBeforeEnd : items.notifyBeforeStart
            else { return [] }
            anchorId = items.anchorId
            leads = [lead]
        } else {
            leads = leadCandidates(minutes: reminder.leadMinutes)
        }
        return leads.map {
            key(
                anchorId: anchorId, start: times.startText, recurrence: reminder.recurrence, leadTime: $0, endAnchor: anchor,
                reminderClass: reminder.isDueDate ? reminder.reminderClass : nil
            )
        }
    }

    /// Every way to write `minutes` as days and minutes, the minutes alone first.
    static func leadCandidates(minutes: Int) -> [ReminderDuration] {
        guard minutes >= minutesPerDay else { return [ReminderDuration(days: 0, minutes: max(minutes, 0))] }
        return (0...(minutes / minutesPerDay)).map { ReminderDuration(days: $0, minutes: minutes - $0 * minutesPerDay) }
    }

    /// Whether the reminder of a result also notifies about the end. A shorthand result says so with its end's lead
    /// time; a longhand one about the start doesn't, so a result about the end of the same reminder in the same search
    /// tells.
    static func hasEndNotification(_ reminder: ReminderInfo, among results: [ReminderInfo]) -> Bool {
        if reminder.isAboutEnd { return true }
        if reminder.shorthandValue != nil { return reminder.notifyBeforeEndMinutes?.minutes != nil }
        return results.contains { $0.definition == reminder.definition && $0.noteId == reminder.noteId && $0.isAboutEnd }
    }

    // MARK: - Ids from the server

    /// The ids of the cards of each reminder in the server's list (`POST /api/reminders/list`), by `listKey`. More
    /// than one where two notifications differ only in how their lead time is written (`1d` and `24h`).
    static func cardIds(in entries: [ReminderListEntry]) -> [String: Set<String>] {
        entries.reduce(into: [:]) { ids, entry in
            guard entry.id.hasPrefix(idPrefix) else { return }
            ids[listKey(entry.reminder), default: []].insert(entry.id)
        }
    }

    /// What tells one notification of a reminder from another, in a search result and in the list alike.
    static func listKey(_ reminder: ReminderInfo) -> String {
        "\(reminder.isAboutEnd ? "end" : "start").\(reminder.leadMinutes)m.\(reminder.definition)"
    }

    // MARK: - Tags

    /// `trilium:reminders:<key>:<occurrence>`, and what follows: a card (`due`, `return`, `back`) or an entry
    /// (`snoozed`, `dismissed`, `withdrawn`).
    struct Tag: Equatable {
        let key: String
        /// `YYYYMMDD` or `YYYYMMDDTHHmm`.
        let occurrence: String
        let isCard: Bool
    }

    static func parseTag(_ tag: String?) -> Tag? {
        guard let tag, tag.hasPrefix(idPrefix) else { return nil }
        let parts = tag.dropFirst(idPrefix.count).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0].count == keyLength, [8, 13].contains(parts[1].count) else { return nil }
        let rest = parts.dropFirst(2)
        let isEntry = rest.contains { ["snoozed", "dismissed", "withdrawn"].contains($0) }
        return Tag(key: parts[0], occurrence: parts[1], isCard: !isEntry)
    }

    /// The occurrence of a search result as tags write it: `2026-12-09` and `21:38` give `20261209T2138`.
    static func occurrenceTag(date: String, time: String?) -> String {
        let day = date.replacingOccurrences(of: "-", with: "")
        guard let time else { return day }
        return day + "T" + time.replacingOccurrences(of: ":", with: "")
    }

    // MARK: - Finding the card

    enum CardMatch: Equatable {
        /// One card that waits: answer it with this generation.
        case card(TriliumNotificationRef)
        /// The occurrence was answered (or the reminder changed): drop the answer.
        case answered
        /// Several notifications fit: the user chooses.
        case ambiguous
        /// Nothing in the list yet: maybe after a later read.
        case none
    }

    /// The guide's steps: the generations of the note's reminders whose tag has the occurrence and whose `id` is one
    /// of `ids`.
    static func match(noteId: String, occurrenceTag: String, ids: Set<String>, in items: [TriliumNotificationItem]) -> CardMatch {
        let found = items.filter {
            $0.producer == TriliumNotificationConstants.reminderProducer && $0.noteId == noteId && ids.contains($0.id)
                && parseTag($0.tag)?.occurrence == occurrenceTag
        }
        guard let first = found.first else { return .none }
        guard found.count == 1 else { return .ambiguous }
        return parseTag(first.tag)?.isCard == true ? .card(first.ref) : .answered
    }

    /// The ids of `keys` with the server's current options.
    static func notificationIds(noteId: String, keys: [String], occurrenceTag: String, options: NotificationOptions) -> Set<String> {
        let isAllDay = !occurrenceTag.contains("T")
        return Set(keys.map {
            notificationId(noteId: noteId, key: $0, zone: options.storedTimeZone, allDayTime: isAllDay ? options.storedAllDayTime : nil)
        })
    }
}
