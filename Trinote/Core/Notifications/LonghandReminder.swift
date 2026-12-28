import Foundation

/// A class of reminders (`packages/commons/src/lib/reminders/classes.ts`): `reminder` for the entries of a calendar and
/// everything else, `due` for the due dates of tasks (Trilium v0.109+). Its name is the flag and shorthand label.
enum ReminderClass: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case reminder, due

    var id: String { rawValue }
    /// The flag, the shorthand label and the prefix of the parameters.
    var labelName: String { rawValue }
    var hasEnd: Bool { self == .reminder }

    enum DatePart: String, CaseIterable, Sendable {
        case startDate, endDate, startTime, endTime, recurrence
    }

    enum Parameter: String, CaseIterable, Sendable {
        case notifyBeforeStart, notifyBeforeEnd, priority, snooze, askForReschedule, trackOngoingProgress, description
    }

    /// The label of a date; nil for one the class doesn't have.
    func label(_ part: DatePart) -> String? {
        switch (self, part) {
        case (.reminder, _): part.rawValue
        case (.due, .startDate): "dueDate"
        case (.due, .startTime): "dueTime"
        case (.due, .recurrence): "taskRecurrence"
        case (.due, .endDate), (.due, .endTime): nil
        }
    }

    func label(_ parameter: Parameter) -> String? {
        if self == .due, parameter == .notifyBeforeEnd || parameter == .trackOngoingProgress { return nil }
        return "\(labelName):\(parameter.rawValue)"
    }

    /// The labels that define the reminders of the class: the flag and the parameters, with an old name still read.
    var grantLabels: Set<String> {
        var names = Set(Parameter.allCases.compactMap(label)).union([labelName])
        if self == .reminder { names.insert("reminder:notifyInAdvance") }
        return names
    }
}

/// The longhand reminder of a note: the date and rule in labels of their own (`#dueDate`, `#startDate`, …), switched on
/// by an empty `#due` or `#reminder`, with `due:*` or `reminder:*` labels as its options. It can come in part from the
/// note's parents or template. A port of `reminder_model.ts` (client) and `planEventDateWrites` (commons): only labels
/// the note owns are changed, and an inherited one is covered by a label of its own.
struct LonghandReminder: Equatable {
    /// A label that reaches the note.
    struct Label: Equatable {
        let attributeId: String
        let name: String
        let value: String
        let isInheritable: Bool
        let isOwned: Bool
    }

    /// Why the lead time of a notification can't be changed here.
    enum Lock: Equatable { case several, inherited }

    struct Edge: Equatable {
        var isOn: Bool
        var leadTime: ReminderDuration?
        var lock: Lock?
        /// An `off` from another note keeps it off.
        var isOffElsewhere: Bool
    }

    let kind: ReminderClass
    /// The note's own labels by position, then the inherited ones in the server's order.
    let labels: [Label]

    init(_ kind: ReminderClass, labels: [Label]) {
        self.kind = kind
        self.labels = labels
    }

    init(_ kind: ReminderClass, own: [AttributeItem], inherited: [AttributeItem]) {
        func labels(_ attributes: [AttributeItem], isOwned: Bool) -> [Label] {
            attributes.filter { $0.type == .label }.map {
                Label(attributeId: $0.attributeId, name: $0.name, value: $0.value, isInheritable: $0.isInheritable, isOwned: isOwned)
            }
        }
        self.init(
            kind,
            labels: labels(own.sorted { ($0.position, $0.attributeId) < ($1.position, $1.attributeId) }, isOwned: true)
                + labels(inherited, isOwned: false)
        )
    }

    // MARK: - Reading

    func read(_ name: String) -> String? {
        labels.first { $0.name == name }?.value
    }

    /// The name `#calendar:<date>` gives a date label, for calendar entries.
    private func customName(_ part: ReminderClass.DatePart) -> String? {
        kind == .reminder ? read("calendar:\(part.rawValue)")?.nilIfEmpty : nil
    }

    func date(_ part: ReminderClass.DatePart) -> String? {
        customName(part).flatMap(read)?.nilIfEmpty ?? kind.label(part).flatMap(read)?.nilIfEmpty
    }

    private enum Mode { case longhand, off, shorthand }

    private static func mode(_ value: String) -> Mode {
        if ReminderShorthand.isShorthand(value) { return .shorthand }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .longhand : .off
    }

    private func isFlag(_ label: Label, _ mode: Mode) -> Bool {
        label.name == kind.labelName && Self.mode(label.value) == mode
    }

    /// Whether the notifications are switched on: an empty flag reaches the note, and none with `off`.
    var isOn: Bool {
        labels.contains { isFlag($0, .longhand) } && !labels.contains { isFlag($0, .off) }
    }

    /// Whether Trilium lists it among the reminders of the note.
    var isListed: Bool { isOn && date(.startDate) != nil }

    private struct Notices {
        var all: [Label]
        var offs: [Label]
        var leadTimes: [Label]
        var durations: [ReminderDuration]
        var lock: Lock?
        var isOn: Bool
        var leadTime: ReminderDuration
    }

    private enum Side { case start, end }

    private func notices(_ side: Side) -> Notices {
        var names = [kind.label(side == .start ? .notifyBeforeStart : .notifyBeforeEnd)].compactMap { $0 }
        if side == .start, kind == .reminder { names.append("reminder:notifyInAdvance") }
        let all = labels.filter { names.contains($0.name) }
        // An empty notice counts as `on`.
        func notice(_ label: Label) -> ReminderShorthand.Notice? {
            let value = label.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return ReminderShorthand.Notice(value.isEmpty ? "on" : value)
        }
        let offs = all.filter { notice($0) == .off }
        let leadTimes = all.filter { notice($0) != .off }
        let durations = leadTimes.compactMap { notice($0)?.lead }
        return Notices(
            all: all, offs: offs, leadTimes: leadTimes, durations: durations,
            lock: leadTimes.count > 1 ? .several : leadTimes.contains { !$0.isOwned } ? .inherited : nil,
            // Without a lead time, the start notifies at the start and the end doesn't notify.
            isOn: offs.isEmpty && (!durations.isEmpty || (side == .start && leadTimes.isEmpty)),
            leadTime: durations.first ?? .zero
        )
    }

    private func edge(_ side: Side) -> Edge {
        let notices = notices(side)
        let isEdgeOn = isOn && notices.isOn && (side == .start || kind.hasEnd)
        return Edge(
            isOn: isEdgeOn,
            leadTime: isEdgeOn || !notices.durations.isEmpty ? notices.leadTime : nil,
            lock: notices.lock,
            isOffElsewhere: labels.contains { !$0.isOwned && isFlag($0, .off) } || notices.offs.contains { !$0.isOwned }
        )
    }

    var startEdge: Edge { edge(.start) }
    var endEdge: Edge { edge(.end) }

    private func value(_ parameter: ReminderClass.Parameter) -> String? {
        kind.label(parameter).flatMap(read)
    }

    private static func priority(_ value: String?) -> ReminderShorthand.Priority {
        value.flatMap { ReminderShorthand.Priority(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .medium
    }

    /// Present with any value but `false`.
    private static func flag(_ value: String?) -> Bool {
        value.map { $0.trimmingCharacters(in: .whitespaces).lowercased() != "false" } ?? false
    }

    private static func snooze(_ value: String?) -> ReminderDuration? {
        value.flatMap { ReminderDuration.parse($0, kind: .snooze) }
    }

    private static func text(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The reminder as a form edits it; nil without a start date.
    var reminder: ReminderShorthand? {
        guard let startDate = date(.startDate) else { return nil }
        var reminder = ReminderShorthand(startDate: startDate, startTime: date(.startTime))
        reminder.endDate = date(.endDate)
        reminder.endTime = date(.endTime)
        reminder.recurrence = date(.recurrence)
        let start = startEdge, end = endEdge
        reminder.notifyBeforeStart = start.isOn ? .lead(start.leadTime ?? .zero) : .off
        reminder.notifyBeforeEnd = end.isOn && reminder.hasEndAnchor ? .lead(end.leadTime ?? .zero) : .off
        reminder.priority = Self.priority(value(.priority))
        reminder.snooze = Self.snooze(value(.snooze))
        reminder.asksForReschedule = Self.flag(value(.askForReschedule))
        reminder.tracksOngoingProgress = Self.flag(value(.trackOngoingProgress))
        reminder.description = Self.text(value(.description)).nilIfEmpty
        return reminder
    }

    // MARK: - Writing

    /// The changes that give the note the dates, the rule and the options of `wanted`: first the dates, then the options,
    /// and the flag that switches the reminder on last. With both notifications off, a reminder that was on stays with
    /// them switched off, and one that was off gets no labels but its dates.
    func edits(to wanted: ReminderShorthand) -> [OwnedAttributeEdit] {
        let edits = dateEdits(wanted) + ruleEdits(wanted.recurrence)
        let hasEnd = kind.hasEnd && wanted.hasEndAnchor
        let isEndOn = hasEnd && wanted.notifyBeforeEnd != .off
        guard isOn || wanted.notifyBeforeStart != .off || isEndOn else { return edits }

        return edits
            + valueEdits(.description, wanted: wanted.description ?? "", read: Self.text, write: { $0 })
            + edgeEdits(.start, wanted.notifyBeforeStart)
            + (hasEnd ? edgeEdits(.end, wanted.notifyBeforeEnd) : [])
            + valueEdits(.priority, wanted: wanted.priority, read: Self.priority, write: \.rawValue)
            + valueEdits(.trackOngoingProgress, wanted: wanted.tracksOngoingProgress, read: Self.flag, write: { $0 ? "" : "false" })
            + valueEdits(.askForReschedule, wanted: wanted.asksForReschedule, read: Self.flag, write: { $0 ? "" : "false" })
            + valueEdits(.snooze, wanted: wanted.snooze, read: Self.snooze, write: { $0.map(Self.durationText) ?? "" })
            + labels.filter { $0.isOwned && isFlag($0, .off) }.map(Self.removal)
            + (labels.contains { isFlag($0, .longhand) } ? [] : [Self.addition(kind.labelName, "")])
    }

    /// The changes that take the notifications away and leave the dates (Trilium's `removeLonghand`): the note's own
    /// labels for them go, and an `off` covers a flag that still reaches the note.
    var removalEdits: [OwnedAttributeEdit] {
        let parameters = kind.grantLabels.subtracting([kind.labelName])
        let removed = labels.filter {
            $0.isOwned && !$0.isInheritable && (isFlag($0, .longhand) || parameters.contains($0.name))
        }
        let kept = labels.filter { !removed.contains($0) }
        let needsOff = kept.contains { isFlag($0, .longhand) } && !kept.contains { isFlag($0, .off) }
        return (needsOff ? [Self.addition(kind.labelName, "off")] : [])
            + (removed.filter { isFlag($0, .longhand) } + removed.filter { !isFlag($0, .longhand) }).map(Self.removal)
    }

    /// The dates of `wanted`, under the names the note reads them by.
    func dateEdits(_ wanted: ReminderShorthand) -> [OwnedAttributeEdit] {
        let values: [(ReminderClass.DatePart, String?)] = [
            (.startDate, wanted.startDate), (.endDate, wanted.endDate), (.startTime, wanted.startTime), (.endTime, wanted.endTime),
        ]
        return values.flatMap { part, value in date(part) == value?.nilIfEmpty ? [] : dateEdits(part, value?.nilIfEmpty) }
    }

    func ruleEdits(_ rule: String?) -> [OwnedAttributeEdit] {
        date(.recurrence) == rule?.nilIfEmpty ? [] : dateEdits(.recurrence, rule?.nilIfEmpty)
    }

    /// Nothing under any name the note reads a date by.
    func clearing(_ part: ReminderClass.DatePart) -> [OwnedAttributeEdit] { dateEdits(part, nil) }

    // MARK: - Every note of a collection

    /// The labels a collection hands down to its notes, as those of a note. Its own reminder isn't among them.
    static func defaults(_ kind: ReminderClass, own: [AttributeItem], inherited: [AttributeItem]) -> LonghandReminder {
        LonghandReminder(kind, own: own.filter(\.isInheritable), inherited: inherited)
    }

    /// Makes every note of the collection notify at its start, at its end, or not at all. Lead times stay.
    func defaultsEdits(start: Bool, end: Bool) -> [OwnedAttributeEdit] {
        let edits: [OwnedAttributeEdit]
        if start || end {
            edits = edgeEdits(.start, start ? .lead(startEdge.leadTime ?? .zero) : .off)
                + (kind.hasEnd ? edgeEdits(.end, end ? .lead(endEdge.leadTime ?? .zero) : .off) : [])
                + labels.filter { $0.isOwned && isFlag($0, .off) }.map(Self.removal)
                + (labels.contains { isFlag($0, .longhand) } ? [] : [Self.addition(kind.labelName, "")])
        } else {
            let own = labels.filter { $0.isOwned && ($0.name == kind.labelName ? isFlag($0, .longhand) : isNotice($0)) }
            let isOnElsewhere = labels.contains { !$0.isOwned && isFlag($0, .longhand) } && !labels.contains { isFlag($0, .off) }
            edits = own.map(Self.removal) + (isOnElsewhere ? [Self.addition(kind.labelName, "off")] : [])
        }
        return edits.map { edit in
            guard case .add(var draft) = edit else { return edit }
            draft.isInheritable = true
            return .add(draft)
        }
    }

    private func isNotice(_ label: Label) -> Bool {
        [kind.label(.notifyBeforeStart), kind.label(.notifyBeforeEnd)].contains(label.name)
    }

    private func dateEdits(_ part: ReminderClass.DatePart, _ value: String?) -> [OwnedAttributeEdit] {
        guard let stockName = kind.label(part) else { return [] }
        let customName = customName(part)
        if let value { return setEdits(customName ?? stockName, value) }
        // An empty label covers one that comes from another note.
        return [customName, stockName].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .flatMap { name in setEdits(name, labels.contains { !$0.isOwned && $0.name == name } ? "" : nil) }
    }

    /// One label `name` of the note's own with `value`, or none for nil.
    private func setEdits(_ name: String, _ value: String?) -> [OwnedAttributeEdit] {
        setOwnValues(labels.filter { $0.isOwned && $0.name == name }, name, value.map { [$0] } ?? [])
    }

    private func edgeEdits(_ side: Side, _ wanted: ReminderShorthand.Notice) -> [OwnedAttributeEdit] {
        guard let name = kind.label(side == .start ? .notifyBeforeStart : .notifyBeforeEnd) else { return [] }
        let notices = notices(side)
        let own = notices.all.filter(\.isOwned)
        if let lead = wanted.lead {
            // Its lead times stay as they are.
            if notices.lock != nil { return notices.offs.filter(\.isOwned).map(Self.removal) }
            if notices.isOn, notices.leadTime == lead { return [] }
            return setOwnValues(own, name, lead.isZero ? (side == .start ? [] : ["on"]) : [Self.durationText(lead)])
        }
        guard notices.isOn else { return [] }
        if notices.lock != nil { return [Self.addition(name, "off")] }
        return setOwnValues(own, name, side == .start ? ["off"] : [])
    }

    /// Nothing where the note reads `wanted` already; its own labels go where it reads `wanted` without them.
    private func valueEdits<Value: Equatable>(
        _ parameter: ReminderClass.Parameter, wanted: Value, read: (String?) -> Value, write: (Value) -> String
    ) -> [OwnedAttributeEdit] {
        guard let name = kind.label(parameter) else { return [] }
        let named = labels.filter { $0.name == name }
        let own = named.filter(\.isOwned)
        if read(named.first?.value) == wanted { return [] }
        if read(named.first { !$0.isOwned }?.value) == wanted { return own.map(Self.removal) }
        return setOwnValues(own, name, [write(wanted)])
    }

    /// One label `name` of the note's own for each value: labels of that name in `own` are used again, the others go.
    private func setOwnValues(_ own: [Label], _ name: String, _ values: [String]) -> [OwnedAttributeEdit] {
        let reused = own.filter { $0.name == name }
        var edits = own.filter { $0.name != name }.map(Self.removal)
        for (index, label) in reused.enumerated() {
            if index >= values.count {
                edits.append(Self.removal(label))
            } else if values[index] != label.value {
                edits.append(.update(
                    attributeId: label.attributeId,
                    AttributeDraft(type: .label, name: name, value: values[index], isInheritable: label.isInheritable)
                ))
            }
        }
        return edits + values.dropFirst(reused.count).map { Self.addition(name, $0) }
    }

    private static func removal(_ label: Label) -> OwnedAttributeEdit { .delete(attributeId: label.attributeId) }

    private static func addition(_ name: String, _ value: String) -> OwnedAttributeEdit {
        .add(AttributeDraft(type: .label, name: name, value: value))
    }

    /// With the largest units, as Trilium writes a lead time in a label: `5m`, `1h`, `1h30m`, `2d`.
    static func durationText(_ duration: ReminderDuration) -> String {
        let hours = duration.minutes / 60, minutes = duration.minutes % 60
        return (duration.days > 0 ? "\(duration.days)d" : "") + (hours > 0 ? "\(hours)h" : "") + (minutes > 0 ? "\(minutes)m" : "")
    }
}
