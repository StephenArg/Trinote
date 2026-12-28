import Foundation

/// The days of a calendar's views and where events go on them. Days are numbers since 1970, columns count from 0.
enum CalendarGrid {
    /// 0 for Monday.
    static func weekday(_ day: Int) -> Int { ((day + 3) % 7 + 7) % 7 }
    static func isWeekend(_ day: Int) -> Bool { weekday(day) >= 5 }

    /// The first day of the week of `day`. `firstWeekday` counts as `Calendar` does: 1 for Sunday.
    static func weekStart(_ day: Int, firstWeekday: Int) -> Int {
        let first = (firstWeekday + 5) % 7
        return day - (weekday(day) - first + 7) % 7
    }

    static func monthStart(_ day: Int) -> Int { day - ReminderIdentity.civilDate(day).2 + 1 }

    static func addMonths(_ day: Int, _ months: Int) -> Int {
        let (year, month, dayOfMonth) = ReminderIdentity.civilDate(day)
        let index = year * 12 + month - 1 + months
        let newYear = ReminderIdentity.floorDiv(index, 12), newMonth = index - newYear * 12 + 1
        return ReminderIdentity.dayNumber(
            year: newYear, month: newMonth, day: min(dayOfMonth, ReminderIdentity.daysInMonth(year: newYear, month: newMonth))
        )
    }

    /// The first days of the weeks that show the month of `day`.
    static func monthWeeks(_ day: Int, firstWeekday: Int) -> [Int] {
        let first = monthStart(day)
        let next = addMonths(first, 1)
        return Array(stride(from: weekStart(first, firstWeekday: firstWeekday), to: next, by: 7))
    }

    static func weekDays(_ weekStart: Int, hidesWeekends: Bool) -> [Int] {
        (weekStart..<weekStart + 7).filter { !hidesWeekends || !isWeekend($0) }
    }

    /// The number of the week that holds the Thursday of `day`'s week.
    static func isoWeek(_ day: Int) -> Int {
        let thursday = day - weekday(day) + 3
        let year = ReminderIdentity.civilDate(thursday).0
        return (thursday - ReminderIdentity.dayNumber(year: year, month: 1, day: 1)) / 7 + 1
    }

    /// The number of a week as the device's calendar settings count them.
    static func weekNumber(ofWeekStarting weekStart: Int, calendar: Calendar) -> Int {
        var calendar = calendar
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.component(.weekOfYear, from: Date(timeIntervalSince1970: TimeInterval(weekStart) * 86_400))
    }

    // MARK: - Bars

    /// A piece of an occurrence in one row of days.
    struct Bar: Identifiable, Equatable {
        let occurrence: CalendarOccurrence
        let columns: ClosedRange<Int>
        let lane: Int
        /// It goes on before or after the days of the row.
        let startsEarlier: Bool
        let endsLater: Bool
        var id: String { occurrence.id }
    }

    /// The occurrences over `days` (in order, perhaps without the weekend), each in the first lane that is free.
    static func bars(_ occurrences: [CalendarOccurrence], days: [Int]) -> [Bar] {
        var laneEnds: [Int] = []
        return occurrences.sorted(by: CalendarOccurrence.areInOrder).compactMap { occurrence in
            guard let first = days.firstIndex(where: { $0 >= occurrence.firstDay }), days[first] <= occurrence.lastDay,
                  let last = days.lastIndex(where: { $0 <= occurrence.lastDay })
            else { return nil }
            let lane = laneEnds.firstIndex { $0 < first } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(last) } else { laneEnds[lane] = last }
            return Bar(
                occurrence: occurrence, columns: first...last, lane: lane,
                startsEarlier: occurrence.firstDay < days[first], endsLater: occurrence.lastDay > days[last]
            )
        }
    }

    // MARK: - Hours

    /// A timed occurrence in one day's column, side by side with those it overlaps.
    struct Block: Identifiable, Equatable {
        let occurrence: CalendarOccurrence
        /// Minutes of the day.
        let start: Int
        let end: Int
        let column: Int
        let columnCount: Int
        var id: String { occurrence.id }
    }

    /// An event shorter than this is drawn this long, so that it can be read and tapped.
    static let shortestBlock = 20

    static func blocks(_ occurrences: [CalendarOccurrence], day: Int) -> [Block] {
        let midnight = day * ReminderIdentity.minutesPerDay
        let pieces = occurrences.sorted(by: CalendarOccurrence.areInOrder).compactMap { occurrence -> (CalendarOccurrence, Int, Int)? in
            guard !occurrence.event.isAllDay else { return nil }
            let start = max(0, occurrence.start - midnight), end = min(ReminderIdentity.minutesPerDay, occurrence.end - midnight)
            return end > start ? (occurrence, start, end) : nil
        }
        var blocks: [Block] = []
        var group: [(piece: (CalendarOccurrence, Int, Int), column: Int)] = [], columnEnds: [Int] = []
        func finishGroup() {
            blocks += group.map { Block(occurrence: $0.piece.0, start: $0.piece.1, end: $0.piece.2, column: $0.column, columnCount: columnEnds.count) }
            group = []
            columnEnds = []
        }
        for piece in pieces {
            if let last = columnEnds.max(), piece.1 >= last { finishGroup() }
            let shownEnd = max(piece.2, piece.1 + shortestBlock)
            let column = columnEnds.firstIndex { $0 <= piece.1 } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(shownEnd) } else { columnEnds[column] = shownEnd }
            group.append((piece, column))
        }
        finishGroup()
        return blocks
    }

    /// `HH:MM:SS` in minutes, from a minute to a day; nil for anything else.
    static func slotMinutes(_ text: String?) -> Int? {
        guard let match = (text ?? "").wholeMatch(of: #/(\d{2}):([0-5]\d):([0-5]\d)/#),
              let hours = Int(match.1), let minutes = Int(match.2), let seconds = Int(match.3)
        else { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        return (60...86_400).contains(total) ? max(1, total / 60) : nil
    }
}
