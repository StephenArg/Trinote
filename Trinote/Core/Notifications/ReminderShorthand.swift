import Foundation

/// The value of a `#reminder` label written as a shorthand (Trilium sync 42+): `<start> [-> <end>] [<item> ...]
/// [| <description>]`. A port of `parseReminderShorthand` and `formatReminderShorthand`
/// (`packages/commons/src/lib/reminders/shorthand.ts`), for the Attributes sheet's reminder form.
///
/// Reading keeps what the form doesn't offer as written (`anchorId=`, `trackOngoingProgress`, names Trilium doesn't know
/// yet), so saving a reminder changes only what was changed. Writing follows Trilium's order: the start, the end after
/// an arrow, the rule, `notifyBeforeStart=`, `notifyBeforeEnd=`, `priority=`, `snooze=`, the flags, then the description
/// after a bar; a default writes no item.
struct ReminderShorthand: Equatable, Sendable {
    /// When the notification about one edge of the event comes: never, or a lead time before it (zero: at it).
    enum Notice: Hashable, Sendable {
        case off
        case lead(ReminderDuration)

        static let atEdge = Notice.lead(.zero)

        /// Trilium's `parseReminderNotice`: `on`, `off` or a lead time.
        init?(_ text: String) {
            let value = text.trimmingCharacters(in: .whitespaces).lowercased()
            if value == "on" {
                self = .atEdge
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

        /// `off`, `on` for a lead time of zero, or the lead time.
        var itemText: String {
            guard let lead else { return "off" }
            return lead.isZero ? "on" : lead.serverText
        }
    }

    /// The attention level of the reminder's notifications.
    enum Priority: String, CaseIterable, Hashable, Sendable {
        case low, medium, high
    }

    /// Why a value is no reminder, as Trilium's faults.
    enum Fault: Error, Equatable, Sendable {
        case tooLong, noStart, invalidDates, invalidEnd, misplaced, duplicate, invalidDuration, invalidAnchor
        case invalidPriority, unsupportedRule
    }

    /// The longest value Trilium reads, in UTF-16 code units.
    static let maxLength = 1000
    static let labelName = "reminder"
    static let groupLabelName = "notificationGroup"

    /// `YYYY-MM-DD`.
    var startDate: String
    /// `H:mm` or `HH:mm`, as written; nil for a whole day.
    var startTime: String?
    var endDate: String?
    var endTime: String?
    /// The `RRULE:` line as written.
    var recurrence: String?
    var notifyBeforeStart: Notice = .atEdge
    var notifyBeforeEnd: Notice = .off
    var priority: Priority = .medium
    /// Nil: the server's default snooze.
    var snooze: ReminderDuration?
    var asksForReschedule = false
    var tracksOngoingProgress = false
    var anchorId: String?
    /// Items Trilium doesn't know (yet), kept as written.
    var otherItems: [String] = []
    var description: String?

    init(startDate: String, startTime: String? = nil) {
        self.startDate = startDate
        self.startTime = startTime
    }

    /// Whether a `#reminder` value is a shorthand: Trilium's `getReminderMode` reads an empty value as the longhand
    /// (`#startDate`, …) and `off` as its opt-out.
    static func isShorthand(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.lowercased() != "off"
    }

    static func read(_ value: String) -> ReminderShorthand? {
        try? parse(value).get()
    }

    static func parse(_ value: String) -> Result<ReminderShorthand, Fault> {
        guard value.utf16.count <= maxLength else { return .failure(.tooLong) }
        let bar = value.firstIndex(of: "|")
        let schedule = bar.map { String(value[..<$0]) } ?? value
        let tokens = schedule
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
            .map(String.init)

        // The start: a date and a time, apart or joined by a `T`.
        guard let first = tokens.first, ReminderIdentity.isDate(first) || ReminderIdentity.isJoined(first) else {
            return .failure(.noStart)
        }
        var reminder = ReminderShorthand(startDate: String(first.prefix(10)))
        reminder.startTime = first.count > 10 ? String(first.dropFirst(11)) : nil
        reminder.description = bar.map {
            String(value[value.index(after: $0)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }?.nilIfEmpty
        var index = 1
        if reminder.startTime == nil, index < tokens.count, ReminderIdentity.isTime(tokens[index]) {
            reminder.startTime = tokens[index]
            index += 1
        }

        // The end: a date, a time, or both, after an arrow.
        if index < tokens.count, ReminderIdentity.arrows.contains(tokens[index]) {
            index += 1
            guard index < tokens.count, ReminderIdentity.isDate(tokens[index]) || ReminderIdentity.isTime(tokens[index]) else {
                return .failure(.invalidEnd)
            }
            if ReminderIdentity.isDate(tokens[index]) {
                reminder.endDate = tokens[index]
                index += 1
            }
            if index < tokens.count, ReminderIdentity.isTime(tokens[index]) {
                reminder.endTime = tokens[index]
                index += 1
            }
        }
        guard reminder.eventTimes != nil else { return .failure(.invalidDates) }

        // The items, in any order.
        var names = Set<String>()
        for text in tokens.dropFirst(index) {
            if let fault = reminder.readItem(text, names: &names) {
                return .failure(fault)
            }
        }
        return .success(reminder)
    }

    private static let properties: Set<String> = ["notifybeforestart", "notifyinadvance", "notifybeforeend", "priority", "snooze", "anchorid"]
    private static let flags: Set<String> = ["notifybeforestart", "notifybeforeend", "askforreschedule", "trackongoingprogress"]

    private mutating func readItem(_ text: String, names: inout Set<String>) -> Fault? {
        if ReminderIdentity.isDate(text) || ReminderIdentity.isTime(text) || ReminderIdentity.isJoined(text)
            || ReminderIdentity.arrows.contains(text) {
            return .misplaced
        }
        // A rule line is known by its name, since `RRULE:` holds `=` too. Only one simple `RRULE:` reminds.
        if let colon = text.firstIndex(of: ":"), ReminderIdentity.ruleNames.contains(text[..<colon].uppercased()) {
            guard text[..<colon].uppercased() == "RRULE", recurrence == nil, ReminderRepeat.parse(text) != nil else {
                return .unsupportedRule
            }
            recurrence = text
            return nil
        }

        let equals = text.firstIndex(of: "=")
        let written = (equals.map { String(text[..<$0]) } ?? text).lowercased()
        guard (equals == nil ? Self.flags : Self.properties).contains(written) else {
            otherItems.append(text)
            return nil
        }
        let name = written == "notifyinadvance" ? "notifybeforestart" : written
        guard names.insert(name).inserted else { return .duplicate }
        // A bare notice reads as `on`.
        let itemValue = equals.map { String(text[text.index(after: $0)...]) } ?? "on"
        switch name {
        case "notifybeforestart", "notifybeforeend":
            guard let notice = Notice(itemValue) else { return .invalidDuration }
            if name == "notifybeforestart" { notifyBeforeStart = notice } else { notifyBeforeEnd = notice }
        case "priority":
            guard let level = Priority(rawValue: itemValue.trimmingCharacters(in: .whitespaces).lowercased()) else {
                return .invalidPriority
            }
            priority = level
        case "snooze":
            guard let duration = ReminderDuration.parse(itemValue, kind: .snooze) else { return .invalidDuration }
            snooze = duration
        case "anchorid":
            guard ReminderIdentity.isAnchorId(itemValue) else { return .invalidAnchor }
            anchorId = itemValue
        case "askforreschedule":
            asksForReschedule = true
        default:
            tracksOngoingProgress = true
        }
        return nil
    }

    /// The label's value.
    var value: String {
        var parts = [startDate]
        if let startTime = startTime?.nilIfEmpty { parts.append(startTime) }
        let end = [endDate, endTime].compactMap { $0?.nilIfEmpty }.joined(separator: " ")
        if !end.isEmpty { parts += ["->", end] }
        if let recurrence = recurrence?.nilIfEmpty { parts.append(recurrence) }
        if notifyBeforeStart != .atEdge { parts.append("notifyBeforeStart=" + notifyBeforeStart.itemText) }
        if notifyBeforeEnd != .off { parts.append("notifyBeforeEnd=" + notifyBeforeEnd.itemText) }
        if priority != .medium { parts.append("priority=" + priority.rawValue) }
        if let snooze { parts.append("snooze=" + snooze.serverText) }
        if asksForReschedule { parts.append("askForReschedule") }
        if tracksOngoingProgress { parts.append("trackOngoingProgress") }
        if let anchorId { parts.append("anchorId=" + anchorId) }
        parts += otherItems
        if let description = description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            parts += ["|", description]
        }
        return parts.joined(separator: " ")
    }

    /// The start and the end in local minutes; nil when the dates don't read or the end comes before the start.
    var eventTimes: ReminderIdentity.EventTimes? {
        ReminderIdentity.eventTimes(startDate: startDate, startTime: startTime, endDate: endDate, endTime: endTime)
    }

    /// Whether the event has an end a notification can be about (Trilium's `getEndAnchor`).
    var hasEndAnchor: Bool {
        eventTimes.flatMap(ReminderIdentity.endAnchor) != nil
    }

    var hasEnd: Bool { endDate?.nilIfEmpty != nil || endTime?.nilIfEmpty != nil }

    // MARK: - Moving

    /// A shorthand with its start moved to another date and time, and its end by as much; every other character stays
    /// as it was written (Trilium's `moveEventDates` and `replaceShorthandDates`). Nil when it doesn't read.
    static func moving(_ value: String, toDate date: String, time: String?) -> String? {
        guard let reminder = read(value), let end = reminder.movedEnd(toDate: date, time: time) else { return nil }

        // The start and end tokens come first, in this order.
        let schedule = value.prefix { $0 != "|" }
        let tokens = schedule.split(whereSeparator: \.isWhitespace)
        guard let first = tokens.first else { return nil }
        let isJoined = first.count > 10
        let lastStart = !isJoined && reminder.startTime != nil && tokens.count > 1 ? tokens[1] : first
        let start = [date, time?.nilIfEmpty].compactMap { $0 }.joined(separator: isJoined ? "T" : " ")
        let endText = [end.date, end.time].compactMap { $0?.nilIfEmpty }.joined(separator: " ")

        var rest = String(value[lastStart.endIndex...])
        let arrow = tokens.firstIndex { ReminderIdentity.arrows.contains(String($0)) }
        if reminder.hasEnd, let arrow {
            let count = [reminder.endDate, reminder.endTime].compactMap { $0?.nilIfEmpty }.count
            let endTokens = tokens[(arrow + 1)...].prefix(count)
            guard let from = endTokens.first?.startIndex, let to = endTokens.last?.endIndex else { return nil }
            rest = endText.isEmpty
                ? String(value[to...])
                : String(value[lastStart.endIndex..<from]) + endText + String(value[to...])
        } else if !endText.isEmpty {
            rest = " -> " + endText + rest
        }
        return String(value[..<first.startIndex]) + start + rest
    }

    /// The end after a move of the start: a timed end of a timed event moves by the minutes between the two starts, any
    /// other end by the days between them. A start without a time takes no end time.
    private func movedEnd(toDate date: String, time: String?) -> (date: String?, time: String?)? {
        let time = time?.nilIfEmpty
        guard let fromDay = ReminderIdentity.parseExistingDate(startDate), let toDay = ReminderIdentity.parseExistingDate(date) else { return nil }
        let toTime = time.flatMap(ReminderIdentity.parseLocalTime)
        if time != nil, toTime == nil { return nil }
        let endDay = endDate?.nilIfEmpty.flatMap(ReminderIdentity.parseExistingDate)
        guard hasEnd else { return (nil, nil) }
        let perDay = ReminderIdentity.minutesPerDay
        if let fromTime = startTime?.nilIfEmpty.flatMap(ReminderIdentity.parseLocalTime), let toTime,
           let endMinutes = endTime?.nilIfEmpty.flatMap(ReminderIdentity.parseLocalTime) {
            let fromStart = fromDay * perDay + fromTime
            var end = (endDay ?? fromDay) * perDay + endMinutes
            if end < fromStart { end += perDay }
            let moved = end + toDay * perDay + toTime - fromStart
            let movedDay = ReminderIdentity.floorDiv(moved, perDay)
            let movedTime = String(ReminderIdentity.formatLocalDateTime(moved, hasTime: true).dropFirst(11))
            return (endDay != nil || movedDay != toDay ? ReminderIdentity.formatLocalDate(movedDay) : nil, movedTime)
        }
        return (endDay.map { ReminderIdentity.formatLocalDate($0 + toDay - fromDay) }, time == nil ? nil : endTime)
    }
}

/// A rule of recurrence a reminder supports (Trilium's `parseSimpleRule`, `recurrence_rules.ts`): one `RRULE:` line
/// with a frequency of a day, a week, a month or a year, an interval, the days of a weekly rule, and `COUNT` or
/// `UNTIL`. What the calendar's Repeats menu writes.
struct ReminderRepeat: Hashable, Sendable {
    enum Frequency: String, CaseIterable, Hashable, Sendable {
        case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY"
    }

    /// Weekday codes as a rule spells them, Monday first.
    enum Weekday: String, CaseIterable, Hashable, Sendable {
        case monday = "MO", tuesday = "TU", wednesday = "WE", thursday = "TH", friday = "FR", saturday = "SA", sunday = "SU"

        /// `Calendar.weekday` numbering: Sunday is 1.
        var calendarWeekday: Int {
            self == .sunday ? 1 : (Weekday.allCases.firstIndex(of: self) ?? 0) + 2
        }

        init?(calendarWeekday: Int) {
            guard (1...7).contains(calendarWeekday) else { return nil }
            self = calendarWeekday == 1 ? .sunday : Weekday.allCases[calendarWeekday - 2]
        }
    }

    enum End: Hashable, Sendable {
        case never
        /// `UNTIL` as written: `YYYYMMDD` (midnight) or `YYYYMMDDTHHMMSS[Z]`.
        case until(String)
        case count(Int)
    }

    static let maxInterval = 1000
    static let maxCount = 10_000

    var frequency: Frequency
    var interval = 1
    /// Weekly only; empty means the weekday of the start.
    var weekdays: [Weekday] = []
    var end: End = .never

    init(frequency: Frequency, interval: Int = 1, weekdays: [Weekday] = [], end: End = .never) {
        self.frequency = frequency
        self.interval = interval
        self.weekdays = weekdays
        self.end = end
    }

    static func parse(_ value: String) -> ReminderRepeat? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // More than one line is a rule set (EXDATE, RDATE, a second RRULE).
        guard !text.contains(where: { $0 == "\n" || $0 == "\r\n" }), text.uppercased().hasPrefix("RRULE:") else { return nil }

        var params: [String: String] = [:]
        for part in text.dropFirst("RRULE:".count).split(separator: ";", omittingEmptySubsequences: false) {
            guard let separator = part.firstIndex(of: "="), separator != part.startIndex else { return nil }
            let key = part[..<separator].uppercased()
            guard params[key] == nil else { return nil }
            params[key] = String(part[part.index(after: separator)...])
        }

        guard let frequency = params["FREQ"].flatMap({ Frequency(rawValue: $0.uppercased()) }) else { return nil }
        var rule = ReminderRepeat(frequency: frequency)
        if let interval = params["INTERVAL"] {
            guard let number = boundedInt(interval, max: maxInterval) else { return nil }
            rule.interval = number
        }
        if let byDay = params["BYDAY"] {
            // Only a weekly rule takes days, and only without a position.
            guard frequency == .weekly else { return nil }
            for code in byDay.uppercased().split(separator: ",", omittingEmptySubsequences: false) {
                guard let weekday = Weekday(rawValue: String(code)) else { return nil }
                rule.weekdays.append(weekday)
            }
        }
        if let until = params["UNTIL"] {
            guard params["COUNT"] == nil, untilDay(until) != nil else { return nil }
            rule.end = .until(until)
        }
        if let count = params["COUNT"] {
            guard let number = boundedInt(count, max: maxCount) else { return nil }
            rule.end = .count(number)
        }
        // Whatever remains (WKST, BYMONTHDAY, BYSETPOS, …) the reminder can't follow.
        let known: Set<String> = ["FREQ", "INTERVAL", "BYDAY", "UNTIL", "COUNT"]
        guard params.keys.allSatisfy(known.contains) else { return nil }
        return rule
    }

    /// The rule as the calendar writes it: `RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=10`.
    var ruleText: String {
        var parts = ["FREQ=" + frequency.rawValue]
        if interval != 1 { parts.append("INTERVAL=\(interval)") }
        if frequency == .weekly, !weekdays.isEmpty {
            let codes = Weekday.allCases.filter(weekdays.contains).map(\.rawValue)
            parts.append("BYDAY=" + codes.joined(separator: ","))
        }
        switch end {
        case .never: break
        case .until(let text): parts.append("UNTIL=" + text)
        case .count(let count): parts.append("COUNT=\(count)")
        }
        return "RRULE:" + parts.joined(separator: ";")
    }

    /// `UNTIL` for the end of a day (`YYYYMMDDT235959`), so the day's own occurrence still comes.
    static func untilText(endOfDay day: Int) -> String {
        ReminderIdentity.formatLocalDate(day).replacingOccurrences(of: "-", with: "") + "T235959"
    }

    /// The day of an `UNTIL` that exists, in days since 1970 (Trilium's `parseUntil`, years 1900–9999).
    static func untilDay(_ text: String) -> Int? {
        let scalars = Array(text.unicodeScalars)
        guard [8, 15, 16].contains(scalars.count),
              scalars.prefix(8).allSatisfy(ReminderIdentity.isDigit)
        else { return nil }
        if scalars.count > 8 {
            guard scalars[8] == "T", scalars[9..<15].allSatisfy(ReminderIdentity.isDigit),
                  scalars.count == 15 || scalars[15] == "Z"
            else { return nil }
            let number = { (range: Range<Int>) in Int(String(String.UnicodeScalarView(scalars[range]))) ?? 99 }
            guard number(9..<11) <= 23, number(11..<13) <= 59, number(13..<15) <= 59 else { return nil }
        }
        let digits = String(String.UnicodeScalarView(scalars.prefix(8)))
        let year = Int(digits.prefix(4)) ?? 0
        guard (1900...9999).contains(year) else { return nil }
        let date = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
        return ReminderIdentity.parseExistingDate(date)
    }

    private static func boundedInt(_ text: String, max: Int) -> Int? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy(ReminderIdentity.isDigit), text.count <= 6,
              let number = Int(text), (1...max).contains(number)
        else { return nil }
        return number
    }
}

/// Local minutes (a wall clock in the reminder time zone, as `ReminderIdentity` counts them) and the moments a date
/// picker shows in that zone.
enum ReminderWallClock {
    static func date(minutes: Int, in zone: TimeZone) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(minutes) * 60))
        return calendar(zone).date(from: parts) ?? Date(timeIntervalSince1970: TimeInterval(minutes) * 60)
    }

    static func minutes(of date: Date, in zone: TimeZone) -> Int {
        let parts = calendar(zone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = ReminderIdentity.dayNumber(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
        return day * ReminderIdentity.minutesPerDay + (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// `HH:mm` of a local time.
    static func timeText(_ minutes: Int) -> String {
        let time = minutes - ReminderIdentity.floorDiv(minutes, ReminderIdentity.minutesPerDay) * ReminderIdentity.minutesPerDay
        return String(format: "%02d:%02d", time / 60, time % 60)
    }

    static func day(_ minutes: Int) -> Int {
        ReminderIdentity.floorDiv(minutes, ReminderIdentity.minutesPerDay)
    }

    /// The weekday of a day since 1970 (a Thursday), `Calendar.weekday` numbering.
    static func calendarWeekday(day: Int) -> Int {
        ((day + 4) % 7 + 7) % 7 + 1
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
