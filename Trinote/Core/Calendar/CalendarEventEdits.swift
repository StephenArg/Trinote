import Foundation

/// The label changes behind the calendar's actions on an event note, as Trilium's calendar writes them: under the names
/// the note reads its dates by, and with an empty label over one that comes from another note.
struct CalendarEventEdits {
    /// The note's own attributes, those Trilium keeps itself left out.
    let own: [AttributeItem]
    let inherited: [AttributeItem]
    let longhand: LonghandReminder

    static let exceptionLabel = "recurrenceException"
    static let titleTemplateLabel = "calendar:titleTemplate"
    /// What "Show the Number of Years" gives the event.
    static let yearCountTemplate = "${title} (${years})"

    init(own: [AttributeItem], inherited: [AttributeItem]) {
        self.own = OwnedAttributeEdits.editable(own)
        self.inherited = inherited
        longhand = LonghandReminder(.reminder, own: self.own, inherited: inherited)
    }

    init(_ note: CalendarSourceNote) {
        self.init(
            own: note.attributes.filter { $0.noteId == note.noteId }, inherited: note.attributes.filter { $0.noteId != note.noteId }
        )
    }

    /// What the note reads for a label.
    func value(_ name: String) -> String? { longhand.read(name) }

    // MARK: - Dates

    /// The event with changed dates; a missing part of what it has now stays as it is.
    func moving(to dates: ReminderForm.DateFields) -> [OwnedAttributeEdit] {
        var wanted = longhand.reminder ?? ReminderShorthand(startDate: "")
        dates.apply(to: &wanted)
        return longhand.dateEdits(wanted)
    }

    /// Takes the event off the calendar: without a start date the rest of its dates puts nothing there.
    var removal: [OwnedAttributeEdit] { longhand.clearing(.startDate) }

    // MARK: - One date of a series

    /// The dates the series skips that the note names itself, so that they can come back.
    var skippedDays: [Int] {
        own.filter { $0.type == .label && $0.name == Self.exceptionLabel }
            .compactMap { ReminderIdentity.parseExistingDate($0.value.trimmingCharacters(in: .whitespaces)) }
            .reduce(into: Set<Int>()) { $0.insert($1) }.sorted()
    }

    func skipping(_ date: String) -> [OwnedAttributeEdit] {
        let isSkipped = (own + inherited).contains {
            $0.type == .label && $0.name == Self.exceptionLabel && $0.value.trimmingCharacters(in: .whitespaces) == date
        }
        return isSkipped ? [] : [.add(AttributeDraft(type: .label, name: Self.exceptionLabel, value: date))]
    }

    func restoring(_ date: String) -> [OwnedAttributeEdit] {
        own.filter { $0.type == .label && $0.name == Self.exceptionLabel && $0.value.trimmingCharacters(in: .whitespaces) == date }
            .map { .delete(attributeId: $0.attributeId) }
    }

    /// The attributes of a note that takes one occurrence out of the series: the series' own ones that wouldn't reach it
    /// as its child, without the dates, the rule and the skipped dates, then its own dates, and an empty rule over one
    /// that still reaches it.
    func part(at dates: ReminderForm.DateFields) -> [AttributeDraft] {
        var seriesLabels: Set<String> = [Self.exceptionLabel]
        for part in ReminderClass.DatePart.allCases {
            seriesLabels.insert(part.rawValue)
            if let renamed = value("calendar:\(part.rawValue)")?.nilIfEmpty { seriesLabels.insert(renamed) }
        }
        let copied = own.filter { !$0.isInheritable && !($0.type == .label && seriesLabels.contains($0.name)) }
        let child = LonghandReminder(.reminder, own: copied, inherited: own.filter(\.isInheritable) + inherited)
        var wanted = ReminderShorthand(startDate: "")
        dates.apply(to: &wanted)
        let added = (child.dateEdits(wanted) + child.ruleEdits(nil)).compactMap { edit -> AttributeDraft? in
            if case .add(let draft) = edit { draft } else { nil }
        }
        return copied.map(AttributeDraft.init) + added
    }

    /// Whether the series can go on as a second note from `day`: only a rule the form shows, after its first date.
    func canSplit(at day: Int) -> Bool {
        guard let start = longhand.date(.startDate).flatMap(ReminderIdentity.parseExistingDate), day > start else { return false }
        return longhand.date(.recurrence).flatMap(ReminderRepeat.parse) != nil
    }

    // MARK: - Looks

    /// One own label `name` with `value`; nil takes the note's own away.
    func label(_ name: String, _ value: String?) -> [OwnedAttributeEdit] {
        let own = own.filter { $0.type == .label && $0.name == name }
        guard let value else { return own.map { .delete(attributeId: $0.attributeId) } }
        guard let first = own.first else { return [.add(AttributeDraft(type: .label, name: name, value: value))] }
        return first.value == value ? [] : [.update(
            attributeId: first.attributeId, AttributeDraft(type: .label, name: name, value: value, isInheritable: first.isInheritable)
        )]
    }

    // MARK: - A new event

    /// The labels of a new event under `calendar`, whose inheritable labels reach it.
    static func newEvent(_ wanted: ReminderShorthand, color: String?, in calendar: CalendarSourceNote) -> [AttributeDraft] {
        let reaching = calendar.attributes.filter { $0.isInheritable || $0.noteId != calendar.noteId }
        let edits = LonghandReminder(.reminder, own: [], inherited: reaching).edits(to: wanted)
        return edits.compactMap { edit in if case .add(let draft) = edit { draft } else { nil } }
            + (color.map { [AttributeDraft(type: .label, name: "color", value: $0)] } ?? [])
    }
}
