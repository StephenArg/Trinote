import Foundation

/// `#calendar:titleTemplate`: the title of one occurrence, such as `${title} (${years})` for a birthday. Reads the
/// variables Trilium offers, `title`, `years`, `date` and `startDate`, the dates with `.format('…')` as dayjs has it.
enum CalendarTitleTemplate {
    /// `title` itself where the template can't be read, as Trilium shows it.
    static func title(of occurrence: CalendarOccurrence, locale: Locale = .current) -> String {
        let event = occurrence.event
        guard let template = event.titleTemplate else { return event.title }
        let first = ReminderIdentity.floorDiv(event.start, ReminderIdentity.minutesPerDay)
        return evaluate(template, title: event.title, day: occurrence.firstDay, startDay: first, locale: locale) ?? event.title
    }

    static func evaluate(_ template: String, title: String, day: Int, startDay: Int, locale: Locale = .current) -> String? {
        guard let expression = try? NSRegularExpression(pattern: #"\$\{([^{}]+)\}"#) else { return nil }
        let text = template as NSString
        var result = "", position = 0
        for match in expression.matches(in: template, range: NSRange(location: 0, length: text.length)) {
            result += text.substring(with: NSRange(location: position, length: match.range.location - position))
            let source = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard let value = value(of: source, title: title, day: day, startDay: startDay, locale: locale) else { return nil }
            result += value
            position = NSMaxRange(match.range)
        }
        return result + text.substring(from: position)
    }

    private static func value(of source: String, title: String, day: Int, startDay: Int, locale: Locale) -> String? {
        switch source {
        case "title": return title
        case "years": return String(years(from: startDay, to: day))
        case "date": return formatted(day, "ddd, DD MMM YYYY", locale: locale)
        case "startDate": return formatted(startDay, "ddd, DD MMM YYYY", locale: locale)
        default: break
        }
        guard let call = source.wholeMatch(of: #/(date|startDate)\.format\(\s*(?:'([^']*)'|"([^"]*)")?\s*\)/#) else { return nil }
        return formatted(call.1 == "date" ? day : startDay, (call.2 ?? call.3).map(String.init) ?? "YYYY-MM-DDTHH:mm:ssZ", locale: locale)
    }

    /// The whole years between two days.
    static func years(from start: Int, to end: Int) -> Int {
        let a = ReminderIdentity.civilDate(start), b = ReminderIdentity.civilDate(end)
        let isBeforeAnniversary = (b.1, b.2) < (a.1, a.2)
        if end >= start { return b.0 - a.0 - (isBeforeAnniversary ? 1 : 0) }
        return b.0 - a.0 + ((b.1, b.2) > (a.1, a.2) ? 1 : 0)
    }

    // MARK: - dayjs formats

    /// A day by a dayjs format, `[…]` taken as it is written. The day has no time, so hours and minutes read as midnight.
    static func formatted(_ day: Int, _ format: String, locale: Locale) -> String {
        guard let pattern = try? NSRegularExpression(pattern: #"\[([^\]]*)\]|Y{4}|YY|Q|Do|M{1,4}|D{1,2}|d{1,4}|H{1,2}|h{1,2}|k{1,2}|A|a|m{1,2}|s{1,2}|SSS|Z{1,2}|ww?|WW?"#) else { return format }
        let text = format as NSString
        var result = "", position = 0
        for match in pattern.matches(in: format, range: NSRange(location: 0, length: text.length)) {
            result += text.substring(with: NSRange(location: position, length: match.range.location - position))
            result += match.range(at: 1).location != NSNotFound
                ? text.substring(with: match.range(at: 1))
                : token(text.substring(with: match.range), day: day, locale: locale)
            position = NSMaxRange(match.range)
        }
        return result + text.substring(from: position)
    }

    private static func token(_ token: String, day: Int, locale: Locale) -> String {
        let (year, month, dayOfMonth) = ReminderIdentity.civilDate(day)
        func padded(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        func localized(_ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.locale = locale
            formatter.dateFormat = pattern
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(day) * 86_400))
        }
        switch token {
        case "YYYY": return String(format: "%04d", year)
        case "YY": return padded(year % 100)
        case "Q": return "\((month + 2) / 3)"
        case "M": return "\(month)"
        case "MM": return padded(month)
        case "MMM": return localized("LLL")
        case "MMMM": return localized("LLLL")
        case "D": return "\(dayOfMonth)"
        case "DD": return padded(dayOfMonth)
        case "Do":
            let formatter = NumberFormatter()
            formatter.numberStyle = .ordinal
            formatter.locale = locale
            return formatter.string(from: NSNumber(value: dayOfMonth)) ?? "\(dayOfMonth)"
        case "d": return "\((CalendarGrid.weekday(day) + 1) % 7)"
        case "dd": return localized("cccccc")
        case "ddd": return localized("ccc")
        case "dddd": return localized("cccc")
        case "H", "m", "s": return "0"
        case "h": return "12"
        case "hh": return "12"
        case "k", "kk": return "24"
        case "HH", "mm", "ss": return "00"
        case "SSS": return "000"
        case "A": return "AM"
        case "a": return "am"
        case "Z": return "+00:00"
        case "ZZ": return "+0000"
        case "w", "W": return "\(CalendarGrid.isoWeek(day))"
        case "ww", "WW": return padded(CalendarGrid.isoWeek(day))
        default: return token
        }
    }
}
