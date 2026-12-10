import Foundation

/// A reminder delay or lead time, as Trilium reads one (`packages/commons/src/lib/reminders/durations.ts`): whole
/// numbers with `d`, `h` or `m`, each unit once, in any order, pairs apart by spaces or not (`1d`, `24h30m`,
/// `1h 30m`). A day is a calendar day, so days stay apart from minutes. At most 366 days; a snooze at least a minute.
struct ReminderDuration: Hashable, Sendable {
    var days: Int
    /// The hours and the minutes, in minutes.
    var minutes: Int

    enum Kind: Sendable { case lead, snooze }

    static let maxDays = 366
    static let minutesPerDay = 1440
    private static let maxMinutes = maxDays * minutesPerDay

    /// Trilium's `parseReminderDuration`; nil for a text that isn't a duration or is out of the kind's limits.
    static func parse(_ text: String, kind: Kind) -> ReminderDuration? {
        let value = Array(text.trimmingCharacters(in: .whitespaces).unicodeScalars)
        guard !value.isEmpty else { return nil }
        var units = Set<Character>()
        var days = 0
        var minutes = 0
        var index = 0
        while index < value.count {
            let numberStart = index
            var amount = 0
            while index < value.count, let digit = asciiDigit(value[index]) {
                amount = amount * 10 + digit
                // Stops a long run of digits before it overflows.
                if amount > maxMinutes { return nil }
                index += 1
            }
            guard index > numberStart, index < value.count else { return nil }
            let unit = Character(String(value[index]).lowercased())
            guard !units.contains(unit) else { return nil }
            switch unit {
            case "d": days = amount
            case "h": minutes += amount * 60
            case "m": minutes += amount
            default: return nil
            }
            units.insert(unit)
            index += 1
            while index < value.count, value[index] == " " {
                index += 1
            }
        }
        let total = days * minutesPerDay + minutes
        if total > maxMinutes || (kind == .snooze && total < 1) { return nil }
        return ReminderDuration(days: days, minutes: minutes)
    }

    /// Trilium's `formatReminderDuration`: `0m`, `1d`, `90m`, `1d30m`.
    var serverText: String {
        if days == 0, minutes == 0 { return "0m" }
        return (days > 0 ? "\(days)d" : "") + (minutes > 0 ? "\(minutes)m" : "")
    }

    var totalMinutes: Int { days * Self.minutesPerDay + minutes }

    static let zero = ReminderDuration(days: 0, minutes: 0)
    var isZero: Bool { days == 0 && minutes == 0 }

    /// For people: "1 day, 2 hours, 30 minutes" in this device's language.
    var displayText: String {
        var components = DateComponents()
        components.day = days
        components.hour = minutes / 60
        components.minute = minutes % 60
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: components) ?? serverText
    }

    /// The moment a snooze for this long from `start` ends: days as calendar days in `timeZone`, then the minutes.
    func end(from start: Date, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let afterDays = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return afterDays.addingTimeInterval(TimeInterval(minutes * 60))
    }

    private static func asciiDigit(_ scalar: Unicode.Scalar) -> Int? {
        guard scalar.value >= 48, scalar.value <= 57 else { return nil }
        return Int(scalar.value - 48)
    }
}

/// A reminder's start as the reschedule route takes it: `YYYY-MM-DD` or `YYYY-MM-DD HH:mm`, a wall clock in the
/// reminder time zone.
enum ReminderStart {
    /// The date (in this device's calendar, at that wall clock) and whether the text had a time.
    static func parse(_ text: String) -> (date: Date, hasTime: Bool)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for (format, hasTime) in [("yyyy-MM-dd HH:mm", true), ("yyyy-MM-dd'T'HH:mm", true), ("yyyy-MM-dd", false)] {
            if let date = formatter(format).date(from: trimmed) {
                return (date, hasTime)
            }
        }
        return nil
    }

    /// The wall clock the user picked, written for the server.
    static func text(for date: Date, hasTime: Bool) -> String {
        formatter(hasTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd").string(from: date)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }
}
