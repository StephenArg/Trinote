import Foundation

/// The labels of a task (Trilium's Task List, v0.109).
enum TaskLabel {
    static let state = "taskState"
    static let completedDate = "taskCompletedDate"
    static let dueDate = "dueDate"
    static let dueTime = "dueTime"
    static let priority = "taskPriority"
    static let recurrence = "taskRecurrence"
    static let series = "taskSeries"
    static let due = "due"
    static let reminder = "reminder"

    /// What a change of a task's state is worked out from: Trilium's `TASK_PLAN_LABELS`.
    static let planned: Set<String> = [dueDate, dueTime, recurrence, series, reminder, completedDate, state, due]
}

/// One label that reaches a task, its own or an inherited one.
struct TaskPlanLabel: Equatable, Sendable {
    let attributeId: String
    let name: String
    let value: String
    let position: Int
    let isOwned: Bool
    var isInheritable = false
}

/// One label a change of a task writes: `nil` removes the task's own label.
struct TaskPlanChange: Equatable, Sendable {
    let name: String
    let value: String?
    /// The label to change, where the task can have several of the name (`reminder`).
    var attributeId: String?
}

/// What a new state does to a task, and what a repeating task does when one of its dates is done: a port of
/// `planTaskState` and what it uses (`apps/client/src/widgets/collections/tasks`, v0.109). Trilium's list, its
/// notifications and Trinote must write the same labels in the same order, since the reminders of a task are told
/// apart by them.
enum TaskPlanner {
    struct State: Equatable, Sendable {
        let name: String
        let isCompleted: Bool

        /// Whether it closes a task: a completed state does, and Cancelled by its name.
        var closesTask: Bool { isCompleted || name == TaskPlanner.cancelledName }
    }

    /// The date a notification asks about, and the day of the answer in the reminder time zone.
    struct Round: Equatable, Sendable {
        /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`.
        let occurrence: String
        let day: String
    }

    struct NextDate: Equatable, Sendable {
        let date: String
        let time: String?
    }

    struct Plan: Equatable, Sendable {
        /// In the order to write them, the state last.
        var changes: [TaskPlanChange]
        /// The next due date, where the state moves a repeating task instead of closing it.
        var next: NextDate?
        /// The state closes a repeating task because no date is left.
        var endsSeries = false
    }

    static let cancelledName = "cancelled"

    /// What the state named `name` means by the definitions; one they lack counts as completed only when it is `done`.
    static func state(named name: String, in states: [TaskStateDefinition]) -> State {
        let isCompleted = states.first { $0.name == name }?.isCompleted ?? (name == TaskStateCatalog.doneName)
        return State(name: name, isCompleted: isCompleted)
    }

    /// The state the labels give, `none` without one.
    static func currentStateName(_ labels: [TaskPlanLabel]) -> String {
        value(of: TaskLabel.state, in: labels)?.nilIfEmpty ?? TaskStateCatalog.noneName
    }

    /// - Parameters:
    ///   - labels: the labels that reach the task, its own first, in the order Trilium reads them.
    ///   - round: the answer to a notification, which also moves a task that is closed already.
    ///   - now: today, and the time a completion is recorded with.
    static func plan(
        labels: [TaskPlanLabel], from: State, to: State, round: Round? = nil, now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Plan {
        let isSkip = to.name == cancelledName
        let isClosed = from.isCompleted || (isSkip && from.name == cancelledName)
        let isMove = to.closesTask && (round != nil || !isClosed)
        let clearedState = clearing(TaskLabel.state, in: labels, emptyValue: TaskStateCatalog.noneName)
        let clearedDate = clearing(TaskLabel.completedDate, in: labels)

        let today = TaskDate.today(now: now, timeZone: timeZone)
        if isMove, let move = planMove(labels: labels, isSkip: isSkip, round: round, today: today) {
            return Plan(changes: move.changes + [clearedDate, clearedState], next: move.next)
        }

        let lastDate = isMove ? round.map { planLastDate(labels: labels, round: $0) } ?? [] : []
        if round != nil, from.name == to.name {
            return Plan(changes: lastDate, endsSeries: !lastDate.isEmpty)
        }

        var changes = lastDate
        if !to.isCompleted {
            changes.append(clearedDate)
        } else if !from.isCompleted {
            changes.append(TaskPlanChange(name: TaskLabel.completedDate, value: TaskDate.completedDate(now, timeZone: timeZone)))
        }
        changes.append(to.name == TaskStateCatalog.noneName ? clearedState : TaskPlanChange(name: TaskLabel.state, value: to.name))
        let repeats = value(of: TaskLabel.recurrence, in: labels).flatMap(ReminderRepeat.parse) != nil
        return Plan(changes: changes, endsSeries: isMove && repeats)
    }

    /// The change that removes the task's own label, or sets it to `emptyValue` where another one is inherited.
    static func clearing(_ name: String, in labels: [TaskPlanLabel], emptyValue: String = "") -> TaskPlanChange {
        let isInherited = labels.contains { $0.name == name && !$0.isOwned }
        return TaskPlanChange(name: name, value: isInherited ? emptyValue : nil)
    }

    /// What puts back the labels `changes` replaced. A reminder removed meanwhile is left out: Trilium refuses the
    /// whole request over it.
    static func undoing(_ changes: [TaskPlanChange], labels: [TaskPlanLabel], currentReminderIds: Set<String>) -> [TaskPlanChange] {
        changes.compactMap { change in
            if let attributeId = change.attributeId, !currentReminderIds.contains(attributeId) { return nil }
            let own = labels.first {
                $0.isOwned && $0.name == change.name && (change.attributeId == nil || $0.attributeId == change.attributeId)
            }
            return TaskPlanChange(name: change.name, value: own?.value, attributeId: change.attributeId)
        }
    }

    static func value(of name: String, in labels: [TaskPlanLabel]) -> String? {
        labels.first { $0.name == name }?.value
    }

    // MARK: - Moving a repeating task

    /// The next date after both the due date and today; an overdue task skips the dates it missed.
    private static func planMove(
        labels: [TaskPlanLabel], isSkip: Bool, round: Round?, today: String
    ) -> (changes: [TaskPlanChange], next: NextDate)? {
        let recurrence = value(of: TaskLabel.recurrence, in: labels)
        let dueDate = value(of: TaskLabel.dueDate, in: labels)
        let time = round.map { String($0.occurrence.dropFirst(11)).nilIfEmpty }
            ?? TaskDate.due(date: dueDate, time: value(of: TaskLabel.dueTime, in: labels)).time
        let currentDay: String
        if let round {
            let date = String(round.occurrence.prefix(10))
            currentDay = max(date, round.day)
        } else {
            currentDay = today
        }
        // In the list, a task without a due date repeats from the day of its reminder, or else from today.
        let date = dueDate?.nilIfEmpty
            ?? (round != nil ? "" : ownReminder(labels)?.shorthand.startDate ?? currentDay)

        guard let recurrence, let rule = ReminderRepeat.parse(recurrence),
              let day = ReminderIdentity.parseExistingDate(date),
              let current = ReminderIdentity.parseExistingDate(currentDay)
        else { return nil }
        let series = RecurrenceSeries(rule: rule, start: startMinutes(day: day, time: time))
        let next = series.occurrence(after: (max(day, current) + 1) * ReminderIdentity.minutesPerDay - 1)

        var remaining = recurrence
        if case .count(let count) = rule.end {
            // `COUNT` counts the completions left, whatever dates were missed between them.
            if !isSkip {
                guard count > 1 else { return nil }
                var shorter = rule
                shorter.end = .count(count - 1)
                remaining = shorter.ruleText
            }
        } else if !series.end.includes(next) {
            return nil
        }

        let nextDay = ReminderIdentity.floorDiv(next, ReminderIdentity.minutesPerDay)
        let nextDate = ReminderIdentity.formatLocalDate(nextDay)
        return (
            dateChanges(labels: labels, date: nextDate, days: nextDay - day, recurrence: remaining),
            NextDate(date: nextDate, time: time)
        )
    }

    /// Puts a repeating task on the last date of its rule, for an answer that closes it there: closed on an earlier
    /// date, it could notify about a later one.
    private static func planLastDate(labels: [TaskPlanLabel], round: Round) -> [TaskPlanChange] {
        guard let recurrence = value(of: TaskLabel.recurrence, in: labels), let rule = ReminderRepeat.parse(recurrence),
              let day = ReminderIdentity.parseExistingDate(value(of: TaskLabel.dueDate, in: labels) ?? "")
        else { return [] }
        let start = startMinutes(day: day, time: String(round.occurrence.dropFirst(11)))
        guard case .at(let last) = RecurrenceSeries(rule: rule, start: start, countsStart: true).end else { return [] }
        let lastDay = ReminderIdentity.floorDiv(last, ReminderIdentity.minutesPerDay)
        guard lastDay != day else { return [] }
        return dateChanges(
            labels: labels, date: ReminderIdentity.formatLocalDate(lastDay), days: lastDay - day, recurrence: recurrence
        )
    }

    private static func startMinutes(day: Int, time: String?) -> Int {
        day * ReminderIdentity.minutesPerDay + (time.flatMap(ReminderIdentity.parseLocalTime) ?? 0)
    }

    private static func dateChanges(labels: [TaskPlanLabel], date: String, days: Int, recurrence: String) -> [TaskPlanChange] {
        var changes = [TaskPlanChange(name: TaskLabel.dueDate, value: date)]
        if recurrence != value(of: TaskLabel.recurrence, in: labels) {
            changes.append(TaskPlanChange(name: TaskLabel.recurrence, value: recurrence))
        }
        if let series = seriesLabel(labels: labels, changes: changes) {
            changes.append(TaskPlanChange(name: TaskLabel.series, value: series))
        }
        if let reminder = movedReminder(labels, days: days) {
            changes.append(reminder)
        }
        return changes
    }

    // MARK: - The reminder

    /// The first shorthand by position among the task's own `#reminder` labels.
    static func ownReminder(_ labels: [TaskPlanLabel]) -> (attributeId: String, value: String, shorthand: ReminderShorthand)? {
        let own = labels
            .filter { $0.isOwned && $0.name == TaskLabel.reminder }
            .sorted { ($0.position, $0.attributeId) < ($1.position, $1.attributeId) }
        for label in own where ReminderShorthand.isShorthand(label.value) {
            if let shorthand = ReminderShorthand.read(label.value) { return (label.attributeId, label.value, shorthand) }
        }
        return nil
    }

    /// The reminder moved with the due date. One that repeats by a rule of its own stays.
    private static func movedReminder(_ labels: [TaskPlanLabel], days: Int) -> TaskPlanChange? {
        guard let own = ownReminder(labels), own.shorthand.recurrence == nil,
              let day = ReminderIdentity.parseExistingDate(own.shorthand.startDate),
              let value = ReminderShorthand.moving(
                own.value, toDate: ReminderIdentity.formatLocalDate(day + days), time: own.shorthand.startTime
              )
        else { return nil }
        return TaskPlanChange(name: TaskLabel.reminder, value: value, attributeId: own.attributeId)
    }

    // MARK: - The identity of the series

    /// The `#taskSeries` a move writes, so that the notifications about the due date answered already stay answered:
    /// the start and rule from before the first move, and those this move writes. Only with `#due` notifications on.
    private static func seriesLabel(labels: [TaskPlanLabel], changes: [TaskPlanChange]) -> String? {
        let flags = labels.filter { $0.name == TaskLabel.due }.map { mode($0.value) }
        guard flags.contains(.longhand), !flags.contains(.off) else { return nil }

        func read(_ name: String) -> String? { value(of: name, in: labels) }
        func readMoved(_ name: String) -> String? { changes.first { $0.name == name }.map(\.value) ?? read(name) }
        guard let form = seriesForm(read), let moved = seriesForm(readMoved) else { return nil }

        var identity = form
        for label in labels where label.isOwned && label.name == TaskLabel.series {
            let parts = label.value.components(separatedBy: " ")
            guard parts.count > 2, parts.dropFirst(2).joined(separator: " ") == form,
                  isLocalDateTime(parts[0]), parts[1] == parts[1].uppercased(), ReminderRepeat.parse(parts[1]) != nil
            else { continue }
            identity = parts[0] + " " + parts[1]
            break
        }
        return identity + " " + moved
    }

    private enum FlagMode { case longhand, off, shorthand }

    private static func mode(_ value: String) -> FlagMode {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty ? .longhand : text == "off" ? .off : .shorthand
    }

    private static func seriesForm(_ read: (String) -> String?) -> String? {
        guard let date = read(TaskLabel.dueDate)?.nilIfEmpty, let rule = read(TaskLabel.recurrence)?.nilIfEmpty,
              ReminderRepeat.parse(rule) != nil,
              let times = ReminderIdentity.eventTimes(
                startDate: date, startTime: read(TaskLabel.dueTime)?.nilIfEmpty, endDate: nil, endTime: nil
              )
        else { return nil }
        return times.startText + " " + rule.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func isLocalDateTime(_ text: String) -> Bool {
        if ReminderIdentity.parseExistingDate(text) != nil { return true }
        guard text.count == 16, text.dropFirst(10).first == "T" else { return false }
        return ReminderIdentity.parseExistingDate(String(text.prefix(10))) != nil
            && ReminderIdentity.parseLocalTime(String(text.dropFirst(11))) != nil
    }
}

/// The dates of a task as its labels hold them.
enum TaskDate {
    /// `YYYY-MM-DD` on the clock of this device.
    static func today(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        String(localDateTime(now, timeZone: timeZone).prefix(10))
    }

    /// `YYYY-MM-DDTHH:mm` on the clock of this device.
    static func localDateTime(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let parts = components(date, timeZone: timeZone)
        return String(format: "%04d-%02d-%02dT%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `#taskCompletedDate`: the local time with the offset of its zone, so tasks completed in different zones sort by
    /// the moment.
    static func completedDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let offset = timeZone.secondsFromGMT(for: date) / 60
        let seconds = components(date, timeZone: timeZone).second ?? 0
        return localDateTime(date, timeZone: timeZone)
            + String(format: ":%02d%@%02d:%02d", seconds, offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
    }

    /// The due date and time as the list reads them: only `YYYY-MM-DD`, and a time only with a date.
    static func due(date: String?, time: String?) -> (date: String?, time: String?) {
        guard let date, isShape(date, "dddd-dd-dd") else { return (nil, nil) }
        return (date, time.flatMap { isShape($0, "dd:dd") ? $0 : nil })
    }

    /// The moment of a `#taskCompletedDate`: with or without an offset (then local), a time, or a `T`.
    static func completedMoment(_ value: String?, timeZone: TimeZone = .current) -> Date? {
        guard let value, let match = value.replacingOccurrences(of: " ", with: "T").wholeMatch(of: completedPattern),
              let day = ReminderIdentity.parseExistingDate(String(match.output.1))
        else { return nil }
        var minutes = 0
        if let time = match.output.2 {
            guard let parsed = ReminderIdentity.parseLocalTime(String(time)) else { return nil }
            minutes = parsed
        }
        let local = Double((day * ReminderIdentity.minutesPerDay + minutes) * 60) + (match.output.3.flatMap { Double($0) } ?? 0)
        if let zone = match.output.4 {
            guard zone.count > 1 else { return Date(timeIntervalSince1970: local) }
            let digits = zone.filter(\.isNumber)
            let offset = (Int(digits.prefix(2)) ?? 0) * 60 + (Int(digits.suffix(2)) ?? 0)
            return Date(timeIntervalSince1970: local - Double((zone.first == "-" ? -offset : offset) * 60))
        }
        // The wall clock in the zone: its offset at that moment.
        let guess = Date(timeIntervalSince1970: local - Double(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: local))))
        return Date(timeIntervalSince1970: local - Double(timeZone.secondsFromGMT(for: guess)))
    }

    nonisolated(unsafe) private static let completedPattern =
        /(\d{4}-\d{2}-\d{2})(?:T(\d{2}:\d{2})(?::(\d{2}(?:\.\d+)?))?(Z|[+-]\d{2}:?\d{2})?)?/

    private static func components(_ date: Date, timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    /// `d` in the shape stands for an ASCII digit.
    private static func isShape(_ text: String, _ shape: String) -> Bool {
        text.utf8.count == shape.utf8.count
            && zip(text.utf8, shape.utf8).allSatisfy { $1 == UInt8(ascii: "d") ? (48...57).contains($0) : $0 == $1 }
    }
}
