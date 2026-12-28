import Foundation

/// A note on a calendar collection (`#viewType=calendar`), as Trilium's `buildEvent()` reads it. All times are local
/// minutes since 1970 on the wall clock (`ReminderIdentity.localMinutes`), so nothing here depends on a time zone.
struct CalendarEvent: Identifiable, Hashable, Sendable {
    struct Attribute: Hashable, Sendable {
        let name: String
        let value: String
    }

    enum Series: Hashable, Sendable {
        case single
        /// A rule the recurrence editor can show.
        case simple(ReminderRepeat, exceptions: Set<Int>)
        /// Any other rule, as the text rrule.js reads.
        case complex(String)
    }

    /// The note's id; with a number behind it where one note makes several events (`#calendar:title` naming a relation).
    let id: String
    let noteId: String
    let title: String
    let iconClass: String?
    let colorLabel: String?
    let isArchived: Bool
    let start: Int
    /// Exclusive. A whole day ends at the midnight after its last day.
    let end: Int?
    let isAllDay: Bool
    let series: Series
    /// A timed event on four or more days a week, which `#calendar:hideRoutineEvents` hides from the wide views.
    let isRoutine: Bool
    let titleTemplate: String?
    let attributes: [Attribute]

    var isRecurring: Bool { series != .single }

    /// Without an end, a whole day lasts the day and a timed event is drawn an hour long.
    var duration: Int {
        if let end { return end - start }
        return isAllDay ? ReminderIdentity.minutesPerDay : 60
    }

    /// The occurrences that touch `range`, in order.
    func occurrences(in range: Range<Int>, engine: RecurrenceRuleEngine) -> [CalendarOccurrence] {
        let from = range.lowerBound - duration + 1
        let starts: [Int] = switch series {
        case .single: start < range.upperBound && start >= from ? [start] : []
        case .simple(let rule, let exceptions):
            RecurrenceSeries(rule: rule, start: start, exceptions: exceptions).occurrences(from: from, to: range.upperBound)
        case .complex(let rule): engine.occurrences(of: rule, from: from, to: range.upperBound)
        }
        return starts.map { CalendarOccurrence(event: self, start: $0) }
    }
}

/// One drawing of an event: the event itself, or one date of a repeating one.
struct CalendarOccurrence: Identifiable, Hashable, Sendable {
    let event: CalendarEvent
    let start: Int

    var id: String { "\(event.id)@\(start)" }
    /// Exclusive.
    var end: Int { start + event.duration }
    var firstDay: Int { ReminderIdentity.floorDiv(start, ReminderIdentity.minutesPerDay) }
    var lastDay: Int { max(firstDay, ReminderIdentity.floorDiv(end - 1, ReminderIdentity.minutesPerDay)) }

    /// The day that `#recurrenceException` names it by; nil for an event that doesn't repeat.
    var occurrenceDate: String? { event.isRecurring ? ReminderIdentity.formatLocalDate(firstDay) : nil }

    /// Trilium's order: by start, the longer first, whole days first, then by title.
    static func areInOrder(_ a: CalendarOccurrence, _ b: CalendarOccurrence) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.event.duration != b.event.duration { return a.event.duration > b.event.duration }
        if a.event.isAllDay != b.event.isAllDay { return a.event.isAllDay }
        let order = a.event.title.localizedStandardCompare(b.event.title)
        return order == .orderedSame ? a.event.id < b.event.id : order == .orderedAscending
    }
}

/// A note with every attribute that reaches it, in Trilium's order.
struct CalendarSourceNote: Sendable {
    let noteId: String
    let title: String
    let attributes: [AttributeItem]

    func label(_ name: String) -> String? { attributes.first { $0.type == .label && $0.name == name }?.value }
    func has(_ name: String) -> Bool { label(name) != nil }
    func relations(_ name: String) -> [String] { attributes.filter { $0.type == .relation && $0.name == name }.map(\.value) }

    /// A date label of an event, under the name `#calendar:<name>` gives it, else its own.
    func eventLabel(_ part: ReminderClass.DatePart) -> String? {
        let custom = label("calendar:\(part.rawValue)")?.nilIfEmpty
        return custom.flatMap(label)?.nilIfEmpty ?? label(part.rawValue)?.nilIfEmpty
    }
}

struct CalendarEventBuilder {
    /// The attributes the calendar shows on its events, unless an event names its own.
    var displayedAttributes: [String] = []
    /// The notes that relations point at: for titles and shown attributes.
    var targets: [String: CalendarSourceNote] = [:]

    static let customTitleLabel = "calendar:title"
    static let displayedAttributesLabel = "calendar:displayedAttributes"
    /// On this many days a week a timed event is a routine.
    static let routineDaysPerWeek = 4.0

    enum Failure: Error, Equatable {
        /// `#recurrence` holds no rule that can be read.
        case unreadableRule
    }

    /// What `calendar.json` lists as shown, as far as the calendar hands it down or a note in it defines it. The dates
    /// are shown by where the event stands.
    static func displayedAttributes(config: Data?, calendar: CalendarSourceNote, notes: [CalendarSourceNote]) -> [String] {
        guard let config, let object = (try? JSONSerialization.jsonObject(with: config)) as? [String: Any],
              let listed = object["promotedAttributes"] as? [[String: Any]]
        else { return [] }
        let dates = Set(ReminderClass.DatePart.allCases.flatMap { [$0.rawValue, calendar.label("calendar:\($0.rawValue)") ?? $0.rawValue] })
        let names = listed.filter { $0["hidden"] as? Bool != true }.compactMap { $0["name"] as? String }
            .filter { !dates.contains($0) }
        guard !names.isEmpty else { return [] }
        var defined = Set<String>()
        func collect(_ attributes: [AttributeItem]) {
            for attribute in attributes where attribute.type == .label {
                for prefix in ["label:", "relation:"] where attribute.name.hasPrefix(prefix) { defined.insert(String(attribute.name.dropFirst(prefix.count))) }
            }
        }
        collect(calendar.attributes.filter(\.isInheritable))
        for note in notes { collect(note.attributes) }
        return names.filter(defined.contains)
    }

    /// The names of the attributes shown on `note`, in order.
    func shownAttributeNames(on note: CalendarSourceNote) -> [String] {
        guard let own = note.label(Self.displayedAttributesLabel) else { return displayedAttributes }
        return own.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The notes `note` needs in `targets`.
    func targetIds(of note: CalendarSourceNote) -> [String] {
        var names = shownAttributeNames(on: note)
        if let title = note.label(Self.customTitleLabel)?.nilIfEmpty { names.append(title) }
        return names.flatMap(note.relations)
    }

    /// Nothing for a note that is no event: a template, or one without a start date that reads.
    func events(for note: CalendarSourceNote, engine: RecurrenceRuleEngine) throws -> [CalendarEvent] {
        guard !note.has("template"), let startDate = note.eventLabel(.startDate),
              let times = Self.times(
                  startDate: startDate, startTime: note.eventLabel(.startTime),
                  endDate: note.eventLabel(.endDate), endTime: note.eventLabel(.endTime)
              )
        else { return [] }

        let rule = note.eventLabel(.recurrence)
        let series = try rule.map { try Self.series($0, note: note, times: times, engine: engine) } ?? .single
        let isRoutine = !times.isAllDay && Self.occurrencesPerWeek(rule) >= Self.routineDaysPerWeek
        let attributes = shownAttributes(on: note)
        let titles = customTitles(of: note, followsRelations: true)
        return titles.enumerated().map { index, title in
            CalendarEvent(
                id: index == 0 ? note.noteId : "\(note.noteId)#\(index)", noteId: note.noteId, title: title,
                iconClass: note.label("iconClass")?.nilIfEmpty, colorLabel: note.label("color")?.nilIfEmpty,
                isArchived: note.has("archived"), start: times.start, end: times.end, isAllDay: times.isAllDay,
                series: series, isRoutine: isRoutine, titleTemplate: note.label("calendar:titleTemplate")?.nilIfEmpty, attributes: attributes
            )
        }
    }

    // MARK: - Dates

    /// Trilium's `normalizeEventDates`, and what the calendar makes of an end that isn't after the start: none. An end
    /// with a part that doesn't read counts as no end.
    static func times(startDate: String, startTime: String?, endDate: String?, endTime: String?) -> (start: Int, end: Int?, isAllDay: Bool)? {
        guard let startDay = day(startDate) else { return nil }
        let startMinutes = startTime.flatMap(ReminderIdentity.parseLocalTime)
        if startTime != nil, startMinutes == nil { return nil }
        var endDay = endDate.flatMap(day), endMinutes = endTime.flatMap(ReminderIdentity.parseLocalTime)
        if (endDate != nil && endDay == nil) || (endTime != nil && endMinutes == nil) {
            endDay = nil
            endMinutes = nil
        }

        let perDay = ReminderIdentity.minutesPerDay
        guard let startMinutes else {
            let end = max(endDay ?? startDay, startDay) + 1
            return (startDay * perDay, end * perDay, true)
        }
        let start = startDay * perDay + startMinutes
        guard let lastDay = endDay ?? (endMinutes == nil ? nil : startDay) else { return (start, nil, false) }
        var end = lastDay * perDay + (endMinutes ?? 0)
        // A timed end before the start counts for the next day.
        if endMinutes != nil, end < start { end += perDay }
        return (start, end > start ? end : nil, false)
    }

    /// The day of `YYYY-MM-DD`. A day past the end of its month runs into the next one, as in Trilium.
    private static func day(_ text: String) -> Int? {
        if let day = ReminderIdentity.parseExistingDate(text) { return day }
        guard let match = text.wholeMatch(of: #/(\d{4})-(\d{2})-(\d{2})/#), let year = Int(match.1), let month = Int(match.2),
              (1...12).contains(month), let first = ReminderIdentity.parseExistingDate("\(match.1)-\(match.2)-01"), let dayOfMonth = Int(match.3),
              year > 0, (1...31).contains(dayOfMonth)
        else { return nil }
        return first + dayOfMonth - 1
    }

    // MARK: - Repeating

    private static func series(
        _ rule: String, note: CalendarSourceNote, times: (start: Int, end: Int?, isAllDay: Bool), engine: RecurrenceRuleEngine
    ) throws -> CalendarEvent.Series {
        let exceptions = note.attributes.filter { $0.type == .label && $0.name == "recurrenceException" }.map(\.value)
        let days = RecurrenceSeries.exceptionDays(exceptions)
        if let simple = ReminderRepeat.parse(rule) { return .simple(simple, exceptions: days) }
        let text = ruleSetText(rule, start: times.start, isAllDay: times.isAllDay, exceptions: days)
        guard engine.canRead(text) else { throw Failure.unreadableRule }
        return .complex(text)
    }

    /// The rule with the start and the skipped dates, all in local time, as Trilium hands it to rrule.js.
    static func ruleSetText(_ rule: String, start: Int, isAllDay: Bool, exceptions: Set<Int>) -> String {
        let text = ReminderIdentity.formatLocalDateTime(start, hasTime: !isAllDay)
            .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "") + (isAllDay ? "" : "00")
        let time = text.dropFirst(8)
        let skipped = exceptions.sorted().map { "\nEXDATE:" + ReminderIdentity.formatLocalDate($0).replacingOccurrences(of: "-", with: "") + time }
        return "DTSTART:\(text)\n\(localDates(rule))\(skipped.joined())"
    }

    /// `UNTIL` and `EXDATE` in UTC (`…Z`) are read as local time, like the start.
    private static func localDates(_ rule: String) -> String {
        rule.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map { line in
            let text = String(line)
            let pattern = text.uppercased().hasPrefix("EXDATE:") ? #"(\d{8}T\d{6})Z\b"# : #"(?i)\b(UNTIL=\d{8}T\d{6})Z\b"#
            return text.replacingOccurrences(of: pattern, with: "$1", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// How many days a week a rule falls on, on average, over all its lines (Trilium's `occurrencesPerWeek`).
    static func occurrencesPerWeek(_ recurrence: String?) -> Double {
        var total = 0.0
        for line in (recurrence ?? "").split(whereSeparator: \.isNewline) {
            var rule = line.trimmingCharacters(in: .whitespaces)
            if rule.uppercased().hasPrefix("RRULE:") { rule.removeFirst(6) }
            guard !rule.isEmpty, !rule.contains(":") else { continue }
            var parameters: [String: String] = [:]
            for part in rule.split(separator: ";") {
                guard let separator = part.firstIndex(of: "="), separator != part.startIndex else { continue }
                parameters[part[..<separator].uppercased()] = String(part[part.index(after: separator)...])
            }
            let interval = Double(max(1, parameters["INTERVAL"].flatMap { Int($0) } ?? 1))
            let days = parameters["BYDAY"]?.nilIfEmpty.map { Double($0.split(separator: ",").count) }
            switch parameters["FREQ"]?.uppercased() {
            case "SECONDLY", "MINUTELY", "HOURLY": return .infinity
            case "DAILY": total += (days ?? 7) / interval
            case "WEEKLY": total += (days ?? 1) / interval
            default: break
            }
        }
        return total
    }

    // MARK: - Titles and attributes

    /// `#calendar:title` names a label whose value is the title, or a relation whose notes give theirs.
    private func customTitles(of note: CalendarSourceNote, followsRelations: Bool) -> [String] {
        guard let name = note.label(Self.customTitleLabel)?.nilIfEmpty else { return [note.title] }
        if let value = note.label(name)?.nilIfEmpty { return [value] }
        if followsRelations {
            let titles = note.relations(name).compactMap { targets[$0] }.flatMap { customTitles(of: $0, followsRelations: false) }
            if !titles.isEmpty { return titles }
        }
        return [note.title]
    }

    private func shownAttributes(on note: CalendarSourceNote) -> [CalendarEvent.Attribute] {
        shownAttributeNames(on: note).flatMap { name in
            note.attributes.filter { $0.name == name }.map { attribute in
                let definition = note.label("\(attribute.type.rawValue):\(name)").map(PromotedAttributeDefinition.init(parsing:))
                return CalendarEvent.Attribute(
                    name: definition?.promotedAlias?.nilIfEmpty ?? name,
                    value: attribute.type == .label ? attribute.value : targets[attribute.value]?.title ?? ""
                )
            }
        }
    }
}
