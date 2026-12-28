import SwiftUI

/// What the reminder form edits.
enum ReminderSource: Hashable {
    case new(ReminderClass)
    /// A `#reminder` or `#due` label with the whole reminder in its value.
    case label(attributeId: String)
    /// The date of a task or calendar entry, in labels of its own.
    case longhand(ReminderClass)
}

/// Every option of a Trilium reminder (sync 42+) as controls, saved as the note's `#reminder` label in Trilium's
/// shorthand, or `#due` for a due date (v0.109+), and the note's `#notificationGroup`. A task's `#dueDate` and a
/// calendar entry's `#startDate` are edited in the same form (`LonghandReminder`). Times are wall-clock times in
/// Trilium's reminder time zone, as the labels store them.
struct ReminderForm: View {
    let model: NoteAttributesModel

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// What the form opened with, kept while the sheet's list changes under it (a save gives the label a new id).
    @State private var existing: AttributeItem?
    @State private var longhand: LonghandReminder?
    @State private var kind: ReminderClass
    @State private var original: ReminderShorthand?
    @State private var initialDates: DateFields
    @State private var initialRepeat: ReminderRepeat?
    @State private var ownedGroup: AttributeItem?

    @State private var options: NotificationOptions
    @State private var dates: DateFields
    @State private var repeatRule: ReminderRepeat?
    @State private var startLead: LeadChoice
    @State private var startCustom = ""
    @State private var endLead: LeadChoice
    @State private var endCustom = ""
    @State private var priority: ReminderShorthand.Priority
    @State private var snooze: SnoozeChoice
    @State private var snoozeCustom = ""
    @State private var asksForReschedule: Bool
    @State private var descriptionText: String
    @State private var group: String
    @State private var confirmsDelete = false

    init(model: NoteAttributesModel, source: ReminderSource, options: NotificationOptions) {
        self.model = model
        var existing: AttributeItem?
        var longhand: LonghandReminder?
        var original: ReminderShorthand?
        var kind = ReminderClass.reminder
        switch source {
        case .new(let new):
            kind = new
        case .label(let attributeId):
            existing = model.owned.first { $0.attributeId == attributeId }
            original = existing.flatMap { ReminderShorthand.read($0.value) }
            kind = existing.flatMap { ReminderClass(rawValue: $0.name) } ?? .reminder
        case .longhand(let written):
            kind = written
            longhand = model.longhand(written)
            original = longhand?.reminder
        }
        let zone = options.timeZone ?? .current
        let dates = original.flatMap(DateFields.init(reading:))
            ?? DateFields.new(kind, now: ReminderWallClock.minutes(of: Date(), in: zone))
        let rule = original?.recurrence.flatMap(ReminderRepeat.parse)
        let ownedGroup = model.owned.first { $0.type == .label && $0.name == ReminderShorthand.groupLabelName }
        _existing = State(initialValue: existing)
        _longhand = State(initialValue: longhand)
        _kind = State(initialValue: kind)
        _original = State(initialValue: original)
        _initialDates = State(initialValue: dates)
        _initialRepeat = State(initialValue: rule)
        _ownedGroup = State(initialValue: ownedGroup)
        _options = State(initialValue: options)
        _dates = State(initialValue: dates)
        _repeatRule = State(initialValue: rule)
        _startLead = State(initialValue: LeadChoice(original?.notifyBeforeStart ?? .atEdge))
        _endLead = State(initialValue: LeadChoice(original?.notifyBeforeEnd ?? .off))
        _priority = State(initialValue: original?.priority ?? .medium)
        _snooze = State(initialValue: original?.snooze.map(SnoozeChoice.duration) ?? .serverDefault)
        _asksForReschedule = State(initialValue: original?.asksForReschedule ?? false)
        _descriptionText = State(initialValue: original?.description ?? "")
        _group = State(initialValue: ownedGroup?.value ?? "")
    }

    /// Whether `attribute` is a `#reminder` or `#due` this form edits: a shorthand it reads. A due date has no end.
    static func opens(_ attribute: AttributeItem, isV0109: Bool) -> Bool {
        guard attribute.type == .label, let kind = ReminderClass(rawValue: attribute.name), kind == .reminder || isV0109,
              let reminder = ReminderShorthand.read(attribute.value)
        else { return false }
        return kind.hasEnd || !reminder.hasEnd
    }

    static func opens(_ source: ReminderSource, model: NoteAttributesModel) -> Bool {
        guard case .label(let attributeId) = source else { return true }
        return model.owned.first { $0.attributeId == attributeId }.map { opens($0, isV0109: true) } ?? false
    }

    // MARK: - The dates

    /// The start and the end as the form edits them, in local minutes.
    struct DateFields: Equatable {
        var isAllDay: Bool
        /// A whole day at its midnight.
        var start: Int
        var hasEnd: Bool
        /// A timed end, or the last day of a whole-day event at its midnight.
        var end: Int

        init(isAllDay: Bool, start: Int, hasEnd: Bool, end: Int) {
            self.isAllDay = isAllDay
            self.start = start
            self.hasEnd = hasEnd
            self.end = end
        }

        init?(reading reminder: ReminderShorthand) {
            guard let times = reminder.eventTimes else { return nil }
            isAllDay = times.isAllDay
            start = times.start
            hasEnd = reminder.hasEnd
            if hasEnd, let end = times.end {
                // A whole day's end is the midnight after its last day.
                self.end = times.isAllDay ? end - ReminderIdentity.minutesPerDay : end
            } else {
                end = times.isAllDay ? times.start : times.start + 60
            }
        }

        /// A new reminder: at the next whole hour. A new due date: tomorrow, without a time.
        static func new(_ kind: ReminderClass, now: Int) -> DateFields {
            if kind == .due {
                let tomorrow = (ReminderWallClock.day(now) + 1) * ReminderIdentity.minutesPerDay
                return DateFields(isAllDay: true, start: tomorrow, hasEnd: false, end: tomorrow)
            }
            let start = (ReminderIdentity.floorDiv(now, 60) + 1) * 60
            return DateFields(isAllDay: false, start: start, hasEnd: false, end: start + 60)
        }

        /// Writes the dates as Trilium's calendar does: a timed end on the start's day as its time alone.
        func apply(to reminder: inout ReminderShorthand) {
            let startDay = ReminderWallClock.day(start)
            reminder.startDate = ReminderIdentity.formatLocalDate(startDay)
            reminder.startTime = isAllDay ? nil : ReminderWallClock.timeText(start)
            guard hasEnd else {
                reminder.endDate = nil
                reminder.endTime = nil
                return
            }
            let endDay = ReminderWallClock.day(end)
            if isAllDay {
                reminder.endDate = ReminderIdentity.formatLocalDate(endDay)
                reminder.endTime = nil
            } else {
                reminder.endDate = endDay == startDay ? nil : ReminderIdentity.formatLocalDate(endDay)
                reminder.endTime = ReminderWallClock.timeText(end)
            }
        }
    }

    private var zone: TimeZone { options.timeZone ?? .current }

    private var allDayTime: Int {
        ReminderIdentity.parseLocalTime(options.reminderAllDayTime) ?? 9 * 60
    }

    /// The reminder with the form's dates and rule. What was written stays as it was while it isn't changed.
    private var scheduled: ReminderShorthand {
        var reminder = original ?? ReminderShorthand(startDate: "")
        if original == nil || dates != initialDates {
            dates.apply(to: &reminder)
        }
        if original == nil || repeatRule != initialRepeat {
            reminder.recurrence = repeatRule?.ruleText
        }
        return reminder
    }

    /// The reminder to save; nil while a typed duration doesn't read.
    private var built: ReminderShorthand? {
        var reminder = scheduled
        guard let start = startLead.notice(custom: startCustom) else { return nil }
        reminder.notifyBeforeStart = start
        if reminder.hasEndAnchor {
            guard let end = endLead.notice(custom: endCustom) else { return nil }
            reminder.notifyBeforeEnd = end
        } else {
            reminder.notifyBeforeEnd = .off
        }
        reminder.priority = priority
        switch snooze {
        case .serverDefault:
            reminder.snooze = nil
        case .duration(let duration):
            reminder.snooze = duration
        case .custom:
            guard let duration = ReminderDuration.parse(snoozeCustom, kind: .snooze) else { return nil }
            reminder.snooze = duration
        }
        reminder.asksForReschedule = asksForReschedule
        reminder.description = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return reminder
    }

    /// A rule the Repeat rows can't show, as a calendar entry can have one.
    private var customRule: String? {
        guard repeatRule == nil, initialRepeat == nil else { return nil }
        return original?.recurrence
    }

    private enum Problem {
        case duration, dates, noNotification, tooLong, unreadable
    }

    private var problem: Problem? {
        guard let reminder = built else { return .duration }
        if reminder.eventTimes == nil { return .dates }
        // The date of a task or event stays without a notification too, and its labels have no length to keep to.
        if longhand != nil { return nil }
        if reminder.notifyBeforeStart == .off, reminder.notifyBeforeEnd == .off { return .noNotification }
        if reminder.value.utf16.count > ReminderShorthand.maxLength { return .tooLong }
        // What Trilium reads back must be what the form wrote.
        if ReminderShorthand.read(reminder.value) != reminder { return .unreadable }
        return nil
    }

    private var trimmedGroup: String { group.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var groupChanged: Bool { trimmedGroup != (ownedGroup?.value ?? "") }

    private var hasChanges: Bool {
        original == nil || built != original || groupChanged
    }

    private var inheritedGroup: String? {
        model.inherited.first { $0.type == .label && $0.name == ReminderShorthand.groupLabelName }?.value.nilIfEmpty
    }

    // MARK: - Body

    var body: some View {
        Form {
            if case .new = sourceKind, appState.serverIsV0109 { kindSection }
            whenSection
            if let customRule {
                Section {
                    LabeledContent(String(localized: "Repeats", comment: "A repeating task"), value: customRule)
                } footer: {
                    Text(String(localized: "Reminders support only the rules that the fields of Repeats can set.", comment: "Reminder form: a rule Trilium's reminders don't support (Trilium's wording)"))
                }
            } else {
                RepeatRuleSection(rule: $repeatRule, initialRule: initialRepeat, start: dates.start, zone: zone)
            }
            noticeSection
            prioritySection
            snoozeSection
            textSection
            labelSection
            if existing != nil || longhand?.isOn == true {
                Section {
                    Button(String(localized: "Delete Reminder", comment: "Reminder form: delete the #reminder label"), role: .destructive) {
                        confirmsDelete = true
                    }
                }
            }
        }
        .environment(\.timeZone, zone)
        .disabled(!model.canEdit || model.isSaving)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew
                    ? String(localized: "Add", comment: "Add button")
                    : String(localized: "Save", comment: "Save")) {
                    Task { await save() }
                }
                .disabled(!model.canEdit || model.isSaving || problem != nil || !hasChanges)
            }
        }
        .overlay {
            if model.isSaving {
                ProgressView()
            }
        }
        .alert(
            String(
                format: String(localized: "Delete %@?", comment: "Attributes sheet: confirm deleting an attribute"),
                "#" + kind.labelName
            ),
            isPresented: $confirmsDelete
        ) {
            Button(String(localized: "Delete", comment: "Delete"), role: .destructive) {
                Task { await delete() }
            }
            Button(String(localized: "Cancel", comment: "Dismiss sheet"), role: .cancel) {}
        } message: {
            Text(longhand == nil
                ? String(localized: "Trilium will remove it from this note.", comment: "Attributes: deleting an attribute")
                : String(localized: "The date stays on the note.", comment: "Reminder form: deleting the reminder of a task's due date or of a calendar event"))
        }
        .onAppear {
            // Back from Edit as Label after a save there: the label this form opened with is gone.
            if let existing, !model.isSaving, !model.owned.contains(where: { $0.attributeId == existing.attributeId }) {
                dismiss()
            }
        }
        .task {
            if let fresh = await appState.refreshNotificationOptions() {
                options = fresh
            }
        }
    }

    private enum SourceKind { case new, label, longhand }

    private var sourceKind: SourceKind {
        longhand != nil ? .longhand : existing != nil ? .label : .new
    }

    private var isNew: Bool { sourceKind == .new }

    private var title: String {
        switch (kind, isNew) {
        case (.reminder, true): String(localized: "New Reminder", comment: "Reminder form title for a new reminder")
        case (.reminder, false): String(localized: "Reminder", comment: "Reminder form title")
        case (.due, true): String(localized: "New Due Date", comment: "Reminder form title for a new due date (Trilium's wording)")
        case (.due, false): String(localized: "Due Date", comment: "The due date of a task")
        }
    }

    // MARK: Kind

    private var kindSection: some View {
        Section {
            Picker(String(localized: "Type", comment: "Reminder form: a reminder or a due date"), selection: kindBinding) {
                Text(String(localized: "Reminder", comment: "Reminder form title")).tag(ReminderClass.reminder)
                Text(String(localized: "Due Date", comment: "The due date of a task")).tag(ReminderClass.due)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private var kindBinding: Binding<ReminderClass> {
        Binding(
            get: { kind },
            set: { new in
                guard new != kind else { return }
                // A date nobody changed becomes the other type's own.
                if dates == initialDates {
                    dates = .new(new, now: ReminderWallClock.minutes(of: Date(), in: zone))
                    initialDates = dates
                }
                if !new.hasEnd {
                    dates.hasEnd = false
                    endLead = .off
                }
                kind = new
            }
        )
    }

    // MARK: When

    private var whenSection: some View {
        Section {
            EventDateRows(
                dates: $dates,
                startTitle: kind == .due
                    ? String(localized: "Due Date", comment: "The due date of a task")
                    : String(localized: "Starts", comment: "Reminder form: the start of the event"),
                canHaveEnd: kind.hasEnd, timeOfDay: allDayTime, zone: zone
            )
        } header: {
            Text(String(localized: "Date", comment: "Reminder form section: when the event is"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if longhand != nil {
                    Text(kind == .due
                        ? String(localized: "Changing the date and time will also change the due date of the task.", comment: "Reminder form: a task's own due date (Trilium's wording)")
                        : String(localized: "Changing the date and time will also move the calendar event to the new date.", comment: "Reminder form: a calendar event's own date (Trilium's wording)"))
                }
                if dates.isAllDay {
                    Text(String(
                        format: String(localized: "An all-day reminder notifies at %@, the time set in Settings → Notifications.", comment: "Reminder form: when an all-day reminder rings; %@ is a time such as 09:00"),
                        ReminderWallClock.timeText(allDayTime)
                    ))
                }
                if zone.identifier != TimeZone.current.identifier {
                    Text(String(
                        format: String(localized: "Times are in %@, the reminder time zone.", comment: "Reminder form: the reminder time zone differs from the device's; %@ is a time zone name"),
                        zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
                    ))
                }
            }
        }
    }

    // MARK: Notifications

    private var leadPresets: [ReminderDuration] {
        let minutes = [5, 10, 15, 30, 60, 120].map { ReminderDuration(days: 0, minutes: $0) }
        let days = (dates.isAllDay ? [1, 2, 3, 7, 14, 30] : [1, 2, 7]).map { ReminderDuration(days: $0, minutes: 0) }
        return dates.isAllDay ? days : minutes + days
    }

    private var noticeSection: some View {
        let hasEndAnchor = scheduled.hasEndAnchor
        return Section {
            leadPicker(
                kind == .due
                    ? String(localized: "Notify", comment: "Reminder form: when the notification about a due date comes (Trilium's wording)")
                    : String(localized: "Start", comment: "Reminder form: the notification about the start"),
                atEdge: kind == .due
                    ? String(localized: "When Due", comment: "Reminder form: notify when the task is due (Trilium's wording)")
                    : String(localized: "At Start", comment: "Reminder form: notify at the start of the event"),
                selection: $startLead
            )
            .disabled(isFixed(longhand?.startEdge, isOn: startLead != .off))
            if startLead == .custom {
                durationField($startCustom)
            }
            if dates.hasEnd {
                leadPicker(
                    String(localized: "End", comment: "Reminder form: the notification about the end"),
                    atEdge: String(localized: "At End", comment: "Reminder form: notify at the end of the event"),
                    selection: $endLead
                )
                .disabled(!hasEndAnchor || isFixed(longhand?.endEdge, isOn: endLead != .off))
                if endLead == .custom, hasEndAnchor {
                    durationField($endCustom)
                }
            }
        } header: {
            Text(String(localized: "Notifications", comment: "Settings row: notifications and reminders (Trilium sync 42+)"))
        } footer: {
            noticeFooter(hasEndAnchor: hasEndAnchor)
        }
    }

    /// Whether labels from another note, or several of them, decide when this notification comes.
    private func isFixed(_ edge: LonghandReminder.Edge?, isOn: Bool) -> Bool {
        guard let edge else { return false }
        return edge.lock != nil || (edge.isOffElsewhere && !isOn)
    }

    private var fixedHint: String? {
        guard let longhand else { return nil }
        let edges = dates.hasEnd ? [longhand.startEdge, longhand.endEdge] : [longhand.startEdge]
        if edges.contains(where: \.isOffElsewhere) {
            return String(localized: "This notification is turned off by a label that the note inherits, for example from its task list or calendar.", comment: "Reminder form: a notification that can't be switched on here (Trilium's wording)")
        }
        if edges.contains(where: { $0.lock == .inherited }) {
            return String(localized: "This time is set by a label that the note inherits, for example from its task list or calendar.", comment: "Reminder form: a lead time that can't be changed here (Trilium's wording)")
        }
        if edges.contains(where: { $0.lock == .several }) {
            return String(localized: "This note has several notification times. To change them, edit the attributes of the note.", comment: "Reminder form: a lead time that can't be changed here (Trilium's wording)")
        }
        return nil
    }

    @ViewBuilder
    private func noticeFooter(hasEndAnchor: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fixedHint { Text(fixedHint) }
            if dates.hasEnd, !hasEndAnchor {
                Text(String(
                    localized: "For a notification about the end, an all-day reminder needs an end date after its start date.",
                    comment: "Reminder form: the end notification needs a later end date (Trilium's rule)"
                ))
            }
            switch problem {
            case .duration? where isNoticeInvalid(hasEndAnchor: hasEndAnchor):
                Self.durationHint
            case .noNotification?:
                Text(String(localized: "Turn on at least one notification.", comment: "Reminder form: both notifications are off"))
                    .foregroundStyle(.red)
            case .dates?:
                Text(String(localized: "The end comes before the start.", comment: "Reminder form: invalid dates"))
                    .foregroundStyle(.red)
            default:
                if repeatRule == nil, let built {
                    noticeTimes(built)
                }
            }
        }
    }

    /// When the notifications of a reminder that doesn't repeat come, and whether that has passed.
    @ViewBuilder
    private func noticeTimes(_ reminder: ReminderShorthand) -> some View {
        if let times = reminder.eventTimes {
            let startAnchor = times.isAllDay ? times.start + allDayTime : times.start
            let startAt = reminder.notifyBeforeStart.lead.map { Self.minutes(startAnchor, before: $0) }
            let endAt: Int? = {
                guard let lead = reminder.notifyBeforeEnd.lead, reminder.hasEndAnchor, let end = times.end else { return nil }
                let anchor = times.isAllDay ? end - ReminderIdentity.minutesPerDay + allDayTime : end
                return Self.minutes(anchor, before: lead)
            }()
            if let startAt {
                Text(String(
                    format: kind == .due
                        ? String(localized: "Notification: %@", comment: "Reminder form: when the notification about a due date comes; %@ is a date and time")
                        : String(localized: "About the start: %@", comment: "Reminder form: when the notification about the start comes; %@ is a date and time"),
                    ReminderScheduler.localText(startAt, hasTime: true)
                ))
            }
            if let endAt {
                Text(String(
                    format: String(localized: "About the end: %@", comment: "Reminder form: when the notification about the end comes; %@ is a date and time"),
                    ReminderScheduler.localText(endAt, hasTime: true)
                ))
            }
            let now = ReminderWallClock.minutes(of: Date(), in: zone)
            if [startAt, endAt].compactMap({ $0 }).allSatisfy({ $0 <= now }), startAt != nil || endAt != nil {
                Text(String(localized: "This time has already passed.", comment: "Reminder form: the notification time is in the past"))
                    .foregroundStyle(.orange)
            }
        }
    }

    static func minutes(_ anchor: Int, before lead: ReminderDuration) -> Int {
        anchor - lead.days * ReminderIdentity.minutesPerDay - lead.minutes
    }

    private func leadPicker(_ title: String, atEdge: String, selection: Binding<LeadChoice>) -> some View {
        var presets = leadPresets
        if case .lead(let current) = selection.wrappedValue, !current.isZero, !presets.contains(current) {
            presets.append(current)
            presets.sort { $0.totalMinutes < $1.totalMinutes }
        }
        return Picker(title, selection: selection) {
            Text(String(localized: "Off", comment: "Generic off value")).tag(LeadChoice.off)
            Text(atEdge).tag(LeadChoice.lead(.zero))
            ForEach(presets, id: \.self) { lead in
                Text(String(
                    format: String(localized: "%@ before", comment: "Reminder form: notify this long before; %@ is a duration such as 30 minutes"),
                    lead.displayText
                ))
                .tag(LeadChoice.lead(lead))
            }
            Text(String(localized: "Custom…", comment: "Custom value option")).tag(LeadChoice.custom)
        }
    }

    private func durationField(_ text: Binding<String>) -> some View {
        TextField(
            String(localized: "Duration, such as 1h30m", comment: "Reminder form: field for a typed duration"),
            text: text
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(.body.monospaced())
    }

    // MARK: Priority

    private var prioritySection: some View {
        Section {
            Picker(String(localized: "Priority", comment: "Reminder form: how much attention the notifications ask for"), selection: $priority) {
                Text(String(localized: "Low", comment: "Reminder priority, as in Trilium")).tag(ReminderShorthand.Priority.low)
                Text(String(localized: "Medium", comment: "Reminder priority, as in Trilium")).tag(ReminderShorthand.Priority.medium)
                Text(String(localized: "High", comment: "Reminder priority, as in Trilium")).tag(ReminderShorthand.Priority.high)
            }
        } footer: {
            switch priority {
            case .low:
                Text(String(localized: "Only in the notification list: no banner and no sound.", comment: "Reminder form: low priority"))
            case .medium:
                Text(String(localized: "A banner with a sound. The default.", comment: "Reminder form: medium priority"))
            case .high:
                Text(String(localized: "A banner with a sound. In Trilium on a computer, it stays on the screen until it's closed.", comment: "Reminder form: high priority"))
            }
        }
    }

    // MARK: Snooze

    private var snoozeSection: some View {
        Section {
            snoozePicker
            if snooze == .custom {
                durationField($snoozeCustom)
            }
            Toggle(
                String(localized: "Ask for a New Date on Dismiss", comment: "Reminder form: Trilium's askForReschedule"),
                isOn: $asksForReschedule
            )
            .disabled(repeatRule != nil)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if isSnoozeInvalid {
                    Self.durationHint
                }
                if repeatRule != nil {
                    Text(String(localized: "A repeating reminder doesn't ask for a new date: the next date comes by itself.", comment: "Reminder form: askForReschedule on a repeating reminder"))
                } else {
                    Text(String(localized: "Snooze suggests this delay. After Dismiss, you can be asked for the next date, which moves the reminder.", comment: "Reminder form: what snooze and askForReschedule do"))
                }
            }
        }
    }

    private func isNoticeInvalid(hasEndAnchor: Bool) -> Bool {
        startLead.notice(custom: startCustom) == nil || (hasEndAnchor && endLead.notice(custom: endCustom) == nil)
    }

    private var isSnoozeInvalid: Bool {
        snooze == .custom && ReminderDuration.parse(snoozeCustom, kind: .snooze) == nil
    }

    private static var durationHint: some View {
        Text(String(localized: "Enter a duration such as 30m, 2h or 1d.", comment: "Reminder form: a typed duration doesn't read"))
            .foregroundStyle(.red)
    }

    private var snoozePicker: some View {
        var presets = [5, 10, 15, 30, 60].map { ReminderDuration(days: 0, minutes: $0) } + [ReminderDuration(days: 1, minutes: 0)]
        if case .duration(let current) = snooze, !presets.contains(current) {
            presets.append(current)
            presets.sort { $0.totalMinutes < $1.totalMinutes }
        }
        let defaultText = ReminderDuration.parse(options.reminderDefaultSnooze, kind: .snooze)?.displayText ?? options.reminderDefaultSnooze
        return Picker(String(localized: "Snooze", comment: "Reminder action, as in Trilium"), selection: $snooze) {
            Text(String(
                format: String(localized: "Default (%@)", comment: "Reminder form: the server's default snooze; %@ is a duration"),
                defaultText
            ))
            .tag(SnoozeChoice.serverDefault)
            ForEach(presets, id: \.self) { duration in
                Text(duration.displayText).tag(SnoozeChoice.duration(duration))
            }
            Text(String(localized: "Custom…", comment: "Custom value option")).tag(SnoozeChoice.custom)
        }
    }

    // MARK: Text

    private var textSection: some View {
        Section {
            TextField(
                String(localized: "Description", comment: "Reminder form: the text of the notification"),
                text: $descriptionText,
                axis: .vertical
            )
            .lineLimit(1...4)
            LabeledContent(String(localized: "Notification Group", comment: "Reminder form: Trilium's #notificationGroup")) {
                TextField(
                    String(localized: "Notification Group", comment: "Reminder form: Trilium's #notificationGroup"),
                    text: $group,
                    prompt: Text(inheritedGroup ?? String(localized: "None", comment: "No value"))
                )
                .multilineTextAlignment(.trailing)
            }
        } footer: {
            Text(String(
                localized: "The description is the notification's text. The group goes before the note's title, for every reminder of this note.",
                comment: "Reminder form: what the description and #notificationGroup do"
            ))
        }
    }

    // MARK: The label

    @ViewBuilder
    private var labelSection: some View {
        if longhand == nil, let built {
            Section {
                Text(verbatim: "#\(kind.labelName)=\"\(built.value)\"")
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                if !trimmedGroup.isEmpty {
                    Text(verbatim: "#\(ReminderShorthand.groupLabelName)=\"\(trimmedGroup)\"")
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                if let existing {
                    NavigationLink(value: AttributeRoute.edit(existing)) {
                        Text(String(localized: "Edit as Label", comment: "Reminder form: open the #reminder label in the attribute editor"))
                    }
                }
            } header: {
                Text(String(localized: "Label", comment: "Attribute kind"))
            } footer: {
                if problem == .tooLong {
                    Text(String(localized: "This reminder is longer than Trilium reads. Shorten the description.", comment: "Reminder form: the label value is over 1000 characters"))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Saving

    private func save() async {
        guard let built, problem == nil else { return }
        var edits: [OwnedAttributeEdit] = []
        if let longhand {
            edits += longhand.edits(to: built)
        } else if let existing {
            if built != original {
                edits.append(.update(
                    attributeId: existing.attributeId,
                    AttributeDraft(type: .label, name: existing.name, value: built.value, isInheritable: existing.isInheritable)
                ))
            }
        } else {
            edits.append(.add(AttributeDraft(type: .label, name: kind.labelName, value: built.value)))
        }
        if groupChanged {
            if let ownedGroup {
                edits.append(trimmedGroup.isEmpty
                    ? .delete(attributeId: ownedGroup.attributeId)
                    : .update(
                        attributeId: ownedGroup.attributeId,
                        AttributeDraft(type: .label, name: ownedGroup.name, value: trimmedGroup, isInheritable: ownedGroup.isInheritable)
                    ))
            } else {
                edits.append(.add(AttributeDraft(type: .label, name: ReminderShorthand.groupLabelName, value: trimmedGroup)))
            }
        }
        guard !edits.isEmpty else { return }
        if await model.save(edits.count == 1 ? edits[0] : .batch(edits)) {
            dismiss()
        }
    }

    private func delete() async {
        if let longhand {
            if await model.save(.batch(longhand.removalEdits)) { dismiss() }
        } else if let existing, await model.save(.delete(attributeId: existing.attributeId)) {
            dismiss()
        }
    }
}

/// A notification's lead time as the form's picker holds it.
enum LeadChoice: Hashable {
    case off
    case lead(ReminderDuration)
    case custom

    init(_ notice: ReminderShorthand.Notice) {
        switch notice {
        case .off: self = .off
        case .lead(let duration): self = .lead(duration)
        }
    }

    /// Nil for a typed duration that doesn't read.
    func notice(custom: String) -> ReminderShorthand.Notice? {
        switch self {
        case .off: return .off
        case .lead(let duration): return .lead(duration)
        case .custom: return ReminderDuration.parse(custom, kind: .lead).map(ReminderShorthand.Notice.lead)
        }
    }
}

enum SnoozeChoice: Hashable {
    case serverDefault
    case duration(ReminderDuration)
    case custom
}

/// The note's reminders, when it has more than one or one the form can't read: the due date of a task and the date of a
/// calendar event, then the labels that hold a whole reminder. Each opens in the form, or as a plain label when the form
/// can't read it (a rule Trilium doesn't support yet, `off`, or an empty `#reminder` without a date).
struct ReminderChooser: View {
    let model: NoteAttributesModel

    @Environment(AppState.self) private var appState

    var body: some View {
        let sources = model.reminderSources(isV0109: appState.serverIsV0109)
        List {
            AttributesReadOnlyNotice(model: model)
            if !sources.isEmpty {
                Section {
                    ForEach(sources, id: \.self) { row($0) }
                } footer: {
                    if sources.contains(where: { !ReminderForm.opens($0, model: model) }) {
                        Text(String(
                            localized: "A reminder written another way opens as its label.",
                            comment: "Reminders list: a #reminder label the form can't read"
                        ))
                    }
                }
            }
            Section {
                NavigationLink(value: AttributeRoute.reminder(.new(.reminder))) {
                    Label(String(localized: "New Reminder", comment: "Reminder form title for a new reminder"), systemImage: "plus")
                }
                .disabled(!model.canEdit)
            }
        }
        .navigationTitle(String(localized: "Reminders", comment: "Reminders list title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ source: ReminderSource) -> some View {
        switch source {
        case .longhand(let kind):
            let longhand = model.longhand(kind)
            if let reminder = longhand.reminder {
                NavigationLink(value: AttributeRoute.reminder(source)) {
                    row(reminder, kind: kind, isOn: longhand.isOn, detail: longhand.isOn ? nil : String(localized: "Off", comment: "Generic off value"))
                }
            }
        case .label(let attributeId):
            if let attribute = model.owned.first(where: { $0.attributeId == attributeId }) {
                if ReminderForm.opens(source, model: model), let reminder = ReminderShorthand.read(attribute.value) {
                    NavigationLink(value: AttributeRoute.reminder(source)) {
                        row(reminder, kind: ReminderClass(rawValue: attribute.name) ?? .reminder, isOn: true, detail: attribute.value)
                    }
                } else {
                    NavigationLink(value: AttributeRoute.edit(attribute)) {
                        AttributeRowLabel(attribute: attribute)
                    }
                }
            }
        case .new:
            EmptyView()
        }
    }

    private func row(_ reminder: ReminderShorthand, kind: ReminderClass, isOn: Bool, detail: String?) -> some View {
        let times = reminder.eventTimes
        var when = times.map { ReminderScheduler.localText($0.start, hasTime: !$0.isAllDay) } ?? reminder.startDate
        if kind == .due { when = String(localized: "Due Date", comment: "The due date of a task") + ": " + when }
        return HStack(spacing: 10) {
            Image(systemName: !isOn ? "bell.slash" : reminder.recurrence != nil ? "repeat" : kind == .due ? "calendar" : "bell")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.description ?? when)
                    .lineLimit(1)
                if let second = reminder.description == nil ? detail : when {
                    Text(verbatim: second)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
