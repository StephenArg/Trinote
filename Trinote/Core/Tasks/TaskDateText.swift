import Foundation

/// Due dates as a task row shows them (Trilium's `formatDueDate`): Today, Tomorrow or Yesterday, the weekday for the rest
/// of the coming week, else the month and day, with the year outside the current one.
enum TaskDateText {
    static func due(date: String, time: String?, today: String) -> String {
        guard let day = ReminderIdentity.parseExistingDate(date), let current = ReminderIdentity.parseExistingDate(today) else { return date }
        let text: String
        switch day - current {
        case 0: text = String(localized: "Today", comment: "Due date of a task")
        case 1: text = String(localized: "Tomorrow", comment: "Due date of a task")
        case -1: text = String(localized: "Yesterday", comment: "Due date of a task")
        case 2...6: text = format(day * ReminderIdentity.minutesPerDay, "EEEE")
        default: text = format(day * ReminderIdentity.minutesPerDay, date.prefix(4) == today.prefix(4) ? "MMMd" : "yMMMd")
        }
        guard let time, let minutes = ReminderIdentity.parseLocalTime(time) else { return text }
        return "\(text), \(format(minutes, "jjmm"))"
    }

    /// A date with its short weekday, and with its time where `localText` (`YYYY-MM-DD[THH:mm]`) has one: Trilium's
    /// `formatDateWithWeekday`.
    static func weekday(_ localText: String, today: String) -> String {
        guard let day = ReminderIdentity.parseExistingDate(String(localText.prefix(10))) else { return localText }
        let time = localText.count > 11 ? ReminderIdentity.parseLocalTime(String(localText.dropFirst(11))) : nil
        let template = (localText.prefix(4) == today.prefix(4) ? "EEEMMMd" : "EEEyMMMd") + (time == nil ? "" : "jjmm")
        return format(day * ReminderIdentity.minutesPerDay + (time ?? 0), template)
    }

    /// Whether `localText`, wall clock in `zone`, is another moment on this device's clock. A date alone never is.
    static func differs(_ localText: String?, zone: TimeZone, device: TimeZone = .current) -> Bool {
        guard let localText, localText.contains("T"), let moment = TaskDate.completedMoment(localText, timeZone: zone) else { return false }
        return zone.secondsFromGMT(for: moment) != device.secondsFromGMT(for: moment)
    }

    /// Local minutes in this device's language.
    static func format(_ minutes: Int, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(minutes) * 60))
    }
}
