import Foundation

/// What a new state of a task needs from the card of its own due date (`mark` of a card's prompt, Trilium v0.109+).
struct ReminderMarkInfo: Codable, Equatable, Sendable {
    struct Card: Codable, Equatable, Sendable {
        let id: String
        let raisedAt: String
        /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`, wall clock in the reminder time zone.
        let occurrence: String
    }

    /// Today in the reminder time zone, by the server's clock.
    let day: String
    /// The other cards of the task's due date that wait.
    let otherCards: [Card]
    /// When the same date notifies again if the task stays open, in UTC; nil for never.
    var nextAt: String?
}

/// `POST /api/reminders/mark`: the chosen state with all it was worked out from. The server refuses it as `stale` where
/// any of that has changed.
struct ReminderMarkRequest: Encodable, Sendable {
    struct State: Encodable, Equatable, Sendable {
        /// The note that defines the state; nil for a state without a definition.
        let id: String?
        let name: String
        let isCompleted: Bool

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(isCompleted, forKey: .isCompleted)
        }

        private enum CodingKeys: String, CodingKey { case id, name, isCompleted }
    }

    let ref: TriliumNotificationRef
    let from: State
    let to: State
    let otherCards: [TriliumNotificationRef]
    /// Sent only with a state that leaves the task open, then also when there is none.
    let nextAt: String??
    let labels: [TaskPlanLabel]
    let changes: [TaskPlanChange]
    /// Sent only with a new due date.
    let day: String?

    private enum CodingKeys: String, CodingKey {
        case id, raisedAt, from, to, otherCards, nextAt, labels, changes, day
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ref.id, forKey: .id)
        try container.encode(ref.raisedAt, forKey: .raisedAt)
        try container.encode(from, forKey: .from)
        try container.encode(to, forKey: .to)
        try container.encode(otherCards, forKey: .otherCards)
        if case .some(let nextAt) = nextAt { try container.encode(nextAt, forKey: .nextAt) }
        try container.encode(labels.map(Label.init), forKey: .labels)
        try container.encode(changes.map(Change.init), forKey: .changes)
        try container.encodeIfPresent(day, forKey: .day)
    }

    private struct Label: Encodable {
        let attributeId: String, name: String, value: String, position: Int, isInheritable: Bool, isOwned: Bool

        init(_ label: TaskPlanLabel) {
            attributeId = label.attributeId
            name = label.name
            value = label.value
            position = label.position
            isInheritable = label.isInheritable
            isOwned = label.isOwned
        }
    }

    private struct Change: Encodable {
        let change: TaskPlanChange

        init(_ change: TaskPlanChange) { self.change = change }

        private enum CodingKeys: String, CodingKey { case name, value, attributeId }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(change.name, forKey: .name)
            // `null` removes the label.
            try container.encode(change.value, forKey: .value)
            // Only a value can name one of several reminders.
            if change.value != nil { try container.encodeIfPresent(change.attributeId, forKey: .attributeId) }
        }
    }
}

/// Mark as… on the card of a task's due date: the states to choose from, each with what it does, by Trilium's
/// `reminder_mark.ts`.
struct ReminderMarkOffer: Equatable, Sendable {
    struct Card: Identifiable, Equatable, Sendable {
        var id: TriliumNotificationRef { ref }
        let ref: TriliumNotificationRef
        let noteId: String
        /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`.
        let occurrence: String

        init(ref: TriliumNotificationRef, noteId: String, occurrence: String) {
            self.ref = ref
            self.noteId = noteId
            self.occurrence = occurrence
        }

        /// Nil for a card that takes no state: not one of a task's own due date.
        init?(_ item: TriliumNotificationItem) {
            guard item.isReminderCard, item.actions?.contains(where: { $0.id == "mark" }) == true,
                  let noteId = item.noteId?.nilIfEmpty, let occurrence = Self.occurrence(tag: item.tag)
            else { return nil }
            ref = item.ref
            self.noteId = noteId
            self.occurrence = occurrence
        }

        /// The occurrence of a card's tag, `trilium:reminders:<key>:<YYYYMMDD[THHmm]>…`.
        static func occurrence(tag: String?) -> String? {
            let prefix = TriliumNotificationConstants.reminderProducer + ":"
            guard let tag, tag.hasPrefix(prefix) else { return nil }
            let parts = tag.dropFirst(prefix.count).split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count > 1, let match = parts[1].wholeMatch(of: /(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2}))?/) else { return nil }
            let date = "\(match.output.1)-\(match.output.2)-\(match.output.3)"
            guard ReminderIdentity.parseExistingDate(date) != nil else { return nil }
            guard let hour = match.output.4, let minute = match.output.5 else { return date }
            return "\(date)T\(hour):\(minute)"
        }
    }

    struct Choice: Identifiable, Equatable, Sendable {
        let state: TaskStateDefinition
        let plan: TaskPlanner.Plan
        var id: String { state.name }
        var closesTask: Bool { state.isCompleted || state.name == TaskPlanner.cancelledName }
    }

    let card: Card
    let mark: ReminderMarkInfo
    let title: String
    let labels: [TaskPlanLabel]
    let states: [TaskStateDefinition]
    let currentName: String
    let choices: [Choice]

    init(card: Card, mark: ReminderMarkInfo, title: String, labels: [TaskPlanLabel], states: [TaskStateDefinition], now: Date = Date()) {
        self.card = card
        self.mark = mark
        self.title = title
        self.labels = labels
        self.states = states
        currentName = TaskPlanner.currentStateName(labels)
        let current = TaskPlanner.state(named: currentName, in: states)
        let round = TaskPlanner.Round(occurrence: card.occurrence, day: mark.day)
        choices = Self.offered(states, current: currentName).map { state in
            Choice(state: state, plan: TaskPlanner.plan(
                labels: labels, from: current, to: TaskPlanner.state(named: state.name, in: states), round: round, now: now
            ))
        }
    }

    /// The visible states, and the current one when it is hidden or unknown.
    static func offered(_ states: [TaskStateDefinition], current: String) -> [TaskStateDefinition] {
        let visible = states.filter { !$0.isHidden }
        guard !visible.contains(where: { $0.name == current }) else { return visible }
        return visible + [states.first { $0.name == current } ?? .unknown(current)]
    }

    /// Whether two offers ask the same question, so that a refused answer to one is refused again for the other.
    func isSame(as other: ReminderMarkOffer) -> Bool {
        mark == other.mark && labels == other.labels && states == other.states
    }

    /// The request of a choice. The task is completed at the pick, not when the choices opened.
    func request(for choice: Choice, now: Date = Date()) -> ReminderMarkRequest {
        func state(_ name: String) -> ReminderMarkRequest.State {
            .init(id: states.first { $0.name == name }?.noteId, name: name, isCompleted: TaskPlanner.state(named: name, in: states).isCompleted)
        }
        return ReminderMarkRequest(
            ref: card.ref, from: state(currentName), to: state(choice.state.name),
            otherCards: mark.otherCards.map { TriliumNotificationRef(id: $0.id, raisedAt: $0.raisedAt) },
            nextAt: choice.closesTask ? .none : .some(mark.nextAt), labels: labels,
            changes: choice.plan.changes.map { change in
                guard change.name == TaskLabel.completedDate, change.value?.nilIfEmpty != nil else { return change }
                return TaskPlanChange(name: change.name, value: TaskDate.completedDate(now))
            },
            day: choice.plan.changes.contains { $0.name == TaskLabel.dueDate } ? mark.day : nil
        )
    }

    // MARK: - What the choices say

    /// The cards about the date of this one, itself included.
    var sameDateCount: Int { 1 + mark.otherCards.filter { $0.occurrence == card.occurrence }.count }

    /// Other dates with waiting cards that `choice` answers too, and how many each has.
    func otherDatesAnswered(by choice: Choice) -> [(date: String, count: Int)] {
        let dates = mark.otherCards.map(\.occurrence).filter { date in
            guard date != card.occurrence, choice.closesTask else { return false }
            // An occurrence starts with its date, so it sorts before a later date and not before its own.
            return choice.plan.next.map { date < $0.date } ?? true
        }
        return Set(dates).sorted().map { date in (date, dates.filter { $0 == date }.count) }
    }

    /// When the same date notifies again if the task stays open, wall clock in `zone`.
    func nextNotice(zone: TimeZone?) -> String? {
        guard let zone, let date = mark.nextAt.flatMap(TriliumNotificationConstants.parseDate) else { return nil }
        return TaskDate.localDateTime(date, timeZone: zone)
    }

    /// Everything a choice does, a line each.
    func lines(for choice: Choice, zone: TimeZone?) -> [String] {
        func day(_ date: String) -> String { TaskDateText.weekday(String(date.prefix(10)), today: mark.day) }
        var lines: [String] = []
        if choice.plan.changes.isEmpty {
            lines.append(String(localized: "Dismisses \(sameDateCount) notifications", comment: "Mark as…: a choice that leaves the task as it is (Trilium's wording)"))
        }
        if let next = choice.plan.next {
            lines.append(choice.state.name == TaskPlanner.cancelledName
                ? String(localized: "Skips \(day(card.occurrence))", comment: "Mark as…: Cancelled skips this date of a repeating task (Trilium's wording)")
                : String(localized: "Completes \(day(card.occurrence))", comment: "Mark as…: the state completes this date of a repeating task (Trilium's wording)"))
            let nextText = TaskDateText.weekday(next.localText, today: mark.day)
            lines.append(String(localized: "Next: \(nextText)", comment: "A repeating task moved to its next date; the date"))
        }
        if choice.plan.endsSeries {
            lines.append(String(localized: "Ends the series", comment: "Mark as…: a repeating task has no date left (Trilium's wording)"))
        }
        if !choice.closesTask, let notice = nextNotice(zone: zone) {
            let noticeText = TaskDateText.weekday(notice, today: mark.day)
            lines.append(String(localized: "Reminds again \(noticeText)", comment: "Mark as…: when a task that stays open notifies again (Trilium's wording)"))
        }
        for (date, count) in otherDatesAnswered(by: choice) {
            lines.append(String(localized: "Also dismisses \(count) notifications of \(day(date))", comment: "Mark as…: other waiting notifications the choice answers; count, date (Trilium's wording)"))
        }
        return lines
    }

    /// The reminder time zone where it differs from this device's at one of the times shown.
    func otherZone(_ zone: TimeZone?, device: TimeZone = .current) -> TimeZone? {
        guard let zone else { return nil }
        let texts = [nextNotice(zone: zone)] + choices.map(\.plan.next?.localText)
        return texts.contains { TaskDateText.differs($0, zone: zone, device: device) } ? zone : nil
    }
}

extension TaskPlanner.NextDate {
    /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm`.
    var localText: String { time.map { "\(date)T\($0)" } ?? date }
}
