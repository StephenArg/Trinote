import Foundation

/// The occurrences of a repeating date: a `ReminderRepeat` rule from a start, as Trilium counts them
/// (`recurrence_rules.ts`, v0.109). All times are local minutes (`ReminderIdentity.localMinutes`), every occurrence at
/// the start's time of day. A date that doesn't exist (31 April, 29 February) is skipped, and a start the rule doesn't
/// match isn't an occurrence unless `countsStart` makes it one.
struct RecurrenceSeries: Sendable {
    let rule: ReminderRepeat
    let start: Int
    /// Days (since 1970) whose occurrence is skipped: a calendar event's `#recurrenceException`. They still count
    /// towards `COUNT`.
    var exceptions: Set<Int> = []
    /// Whether the start is the first occurrence also where the rule doesn't match it: a task's due date.
    var countsStart = false

    private let startDay: Int
    private let timeOfDay: Int

    /// The last occurrence of a series.
    enum End: Equatable, Sendable {
        case at(Int)
        /// It has no end, or one after the year 9999.
        case endless
        /// It ends before its first occurrence, or skips them all.
        case empty

        /// Whether an occurrence is still part of the series.
        func includes(_ time: Int) -> Bool {
            switch self {
            case .at(let last): time <= last
            case .endless: true
            case .empty: false
            }
        }
    }

    private static let minutesPerDay = ReminderIdentity.minutesPerDay
    /// The first minute after the year 9999.
    private static let endBound = ReminderIdentity.dayNumber(year: 10_000, month: 1, day: 1) * minutesPerDay

    init(rule: ReminderRepeat, start: Int, exceptions: Set<Int> = [], countsStart: Bool = false) {
        self.rule = rule
        self.start = start
        self.exceptions = exceptions
        self.countsStart = countsStart
        startDay = ReminderIdentity.floorDiv(start, Self.minutesPerDay)
        timeOfDay = start - startDay * Self.minutesPerDay
    }

    /// The days named by `#recurrenceException` values; what isn't a date is left out.
    static func exceptionDays(_ values: [String]) -> Set<Int> {
        Set(values.compactMap { ReminderIdentity.parseExistingDate($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
    }

    /// The latest occurrence at or before `time`, whatever the end of the rule.
    func occurrence(atOrBefore time: Int) -> Int? {
        let lastDay = ReminderIdentity.floorDiv(time - timeOfDay, Self.minutesPerDay)
        var day = lastDay < startDay ? nil : latestDay(lastDay)
        while let found = day, exceptions.contains(found) {
            day = found - 1 < startDay ? nil : latestDay(found - 1)
        }
        guard let day else { return time >= start && isStartCounted ? start : nil }
        return day * Self.minutesPerDay + timeOfDay
    }

    /// The earliest occurrence after `time`, whatever the end of the rule.
    func occurrence(after time: Int) -> Int {
        if time < start, isStartCounted { return start }
        var day = unskippedDay(after: time)
        while exceptions.contains(day) { day = earliestDay(day + 1) }
        return day * Self.minutesPerDay + timeOfDay
    }

    /// The last occurrence. A rule with `COUNT` is stepped through: keep the answer while the series stays the same.
    var end: End {
        switch rule.end {
        case .never:
            return .endless
        case .until:
            guard let until = rule.untilMinutes, let last = occurrence(atOrBefore: until) else { return isStartCounted ? .at(start) : .empty }
            return .at(last)
        case .count(let count):
            // Skipped occurrences count, so the steps don't skip any.
            var last = countsStart ? start : unskippedDay(after: start - 1) * Self.minutesPerDay + timeOfDay
            var index = 1
            while index < count, last < Self.endBound {
                last = unskippedDay(after: last) * Self.minutesPerDay + timeOfDay
                index += 1
            }
            if last >= Self.endBound { return .endless }
            return occurrence(atOrBefore: last).map(End.at) ?? .empty
        }
    }

    /// The occurrences from `lower` up to but not including `upper`, at most `limit`.
    func occurrences(from lower: Int, to upper: Int, limit: Int = 1000) -> [Int] {
        let end = self.end
        var result: [Int] = []
        var next = occurrence(after: lower - 1)
        while next < upper, end.includes(next), result.count < limit {
            result.append(next)
            next = occurrence(after: next)
        }
        return result
    }

    // MARK: - Days

    /// An exception on the start's day wins.
    private var isStartCounted: Bool { countsStart && !exceptions.contains(startDay) }

    private func unskippedDay(after time: Int) -> Int {
        earliestDay(max(ReminderIdentity.floorDiv(time - timeOfDay, Self.minutesPerDay) + 1, startDay))
    }

    /// The latest day of the series at or before `day`, which isn't before the start.
    private func latestDay(_ day: Int) -> Int? {
        switch rule.frequency {
        case .daily:
            return day - (day - startDay) % rule.interval
        case .weekly:
            let weekdays = self.weekdays, firstMonday = self.firstMonday
            let week = (day - firstMonday) / 7
            let activeWeek = week - week % rule.interval
            var candidate = firstMonday + activeWeek * 7 + weekdays[weekdays.count - 1]
            if activeWeek == week {
                let weekday = day - firstMonday - week * 7
                candidate = weekdays.last { $0 <= weekday }.map { firstMonday + week * 7 + $0 } ?? candidate - rule.interval * 7
            }
            // Days of the first week before the start aren't occurrences.
            return candidate >= startDay ? candidate : nil
        case .monthly, .yearly:
            var index = ReminderIdentity.floorDiv(Self.monthIndex(day) - firstMonth, monthStep)
            // The start is on its own day of the month, so the search stops there at the latest.
            while true {
                if let candidate = self.day(inMonth: firstMonth + index * monthStep), candidate <= day { return candidate }
                index -= 1
            }
        }
    }

    /// The earliest day of the series at or after `day`, which isn't before the start.
    private func earliestDay(_ day: Int) -> Int {
        switch rule.frequency {
        case .daily:
            return day + (rule.interval - (day - startDay) % rule.interval) % rule.interval
        case .weekly:
            let weekdays = self.weekdays, firstMonday = self.firstMonday
            let week = (day - firstMonday) / 7
            if week % rule.interval == 0 {
                let weekday = day - firstMonday - week * 7
                if let later = weekdays.first(where: { $0 >= weekday }) { return firstMonday + week * 7 + later }
            }
            return firstMonday + (week + rule.interval - week % rule.interval) * 7 + weekdays[0]
        case .monthly, .yearly:
            var index = -ReminderIdentity.floorDiv(firstMonth - Self.monthIndex(day), monthStep)
            // The months come back to the month of the start, so the search ends.
            while true {
                if let candidate = self.day(inMonth: firstMonth + index * monthStep), candidate >= day { return candidate }
                index += 1
            }
        }
    }

    /// 0 for Monday.
    private static func weekday(_ day: Int) -> Int { ((day + 3) % 7 + 7) % 7 }
    private var firstMonday: Int { startDay - Self.weekday(startDay) }

    /// The days of a weekly rule from 0 for Monday, sorted; the start's weekday without any.
    private var weekdays: [Int] {
        guard !rule.weekdays.isEmpty else { return [Self.weekday(startDay)] }
        return ReminderRepeat.Weekday.allCases.indices.filter { rule.weekdays.contains(ReminderRepeat.Weekday.allCases[$0]) }
    }

    /// Months since January of the year 0.
    private static func monthIndex(_ day: Int) -> Int {
        let date = ReminderIdentity.civilDate(day)
        return date.0 * 12 + date.1 - 1
    }

    private var firstMonth: Int { Self.monthIndex(startDay) }
    private var monthStep: Int { rule.frequency == .yearly ? rule.interval * 12 : rule.interval }

    /// The start's day of the month in another month, or `nil` in one too short for it.
    private func day(inMonth monthIndex: Int) -> Int? {
        let year = ReminderIdentity.floorDiv(monthIndex, 12), month = monthIndex - year * 12 + 1
        let dayOfMonth = ReminderIdentity.civilDate(startDay).2
        guard dayOfMonth <= ReminderIdentity.daysInMonth(year: year, month: month) else { return nil }
        return ReminderIdentity.dayNumber(year: year, month: month, day: dayOfMonth)
    }
}

extension ReminderRepeat {
    /// `UNTIL` in local minutes: a date alone is its midnight, and a `Z` is read as local time.
    var untilMinutes: Int? {
        guard case .until(let text) = end, let day = Self.untilDay(text) else { return nil }
        let digits = Array(text.dropFirst(9).prefix(4))
        guard digits.count == 4, let hours = Int(String(digits[0..<2])), let minutes = Int(String(digits[2..<4])) else {
            return day * ReminderIdentity.minutesPerDay
        }
        return day * ReminderIdentity.minutesPerDay + hours * 60 + minutes
    }
}
