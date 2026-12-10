import SwiftUI

/// The Attributes sheet's Notifications form: every option of a Trilium reminder (sync 42+) as controls, saved as the
/// note's `#reminder` label in Trilium's shorthand, and the note's `#notificationGroup`. Times are wall-clock times in
/// Trilium's reminder time zone, as the label stores them.
struct ReminderForm: View {
    let model: NoteAttributesModel

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// What the form opened with, kept while the sheet's list changes under it (a save gives the label a new id).
    @State private var existing: AttributeItem?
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

    init(model: NoteAttributesModel, attributeId: String?, options: NotificationOptions) {
        self.model = model
        let existing = attributeId.flatMap { id in model.owned.first { $0.attributeId == id } }
        let original = existing.flatMap { ReminderShorthand.read($0.value) }
        let zone = options.timeZone ?? .current
        let dates = original.flatMap(DateFields.init(reading:))
            ?? DateFields.new(now: ReminderWallClock.minutes(of: Date(), in: zone))
        let rule = original?.recurrence.flatMap(ReminderRepeat.parse)
        let ownedGroup = model.owned.first { $0.type == .label && $0.name == ReminderShorthand.groupLabelName }
        _existing = State(initialValue: existing)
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

    /// Whether `attribute` is a `#reminder` this form edits: a shorthand it reads.
    static func opens(_ attribute: AttributeItem) -> Bool {
        attribute.type == .label && attribute.name == ReminderShorthand.labelName
            && ReminderShorthand.read(attribute.value) != nil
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

        /// A new reminder: at the next whole hour.
        static func new(now: Int) -> DateFields {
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

    private enum Problem {
        case duration, dates, noNotification, tooLong, unreadable
    }

    private var problem: Problem? {
        guard let reminder = built else { return .duration }
        if reminder.eventTimes == nil { return .dates }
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
            whenSection
            repeatSection
            noticeSection
            prioritySection
            snoozeSection
            textSection
            labelSection
            if existing != nil {
                Section {
                    Button(String(localized: "Delete Reminder", comment: "Reminder form: delete the #reminder label"), role: .destructive) {
                        confirmsDelete = true
                    }
                }
            }
        }
        .environment(\.timeZone, zone)
        .disabled(!model.canEdit || model.isSaving)
        .navigationTitle(existing == nil
            ? String(localized: "New Reminder", comment: "Reminder form title for a new reminder")
            : String(localized: "Reminder", comment: "Reminder form title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(existing == nil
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
                "#" + ReminderShorthand.labelName
            ),
            isPresented: $confirmsDelete
        ) {
            Button(String(localized: "Delete", comment: "Delete"), role: .destructive) {
                Task { await delete() }
            }
            Button(String(localized: "Cancel", comment: "Dismiss sheet"), role: .cancel) {}
        } message: {
            Text(String(localized: "Trilium will remove it from this note.", comment: "Attributes: deleting an attribute"))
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

    // MARK: When

    private var whenSection: some View {
        Section {
            Toggle(String(localized: "All Day", comment: "Reminder form: a reminder without a time"), isOn: allDayBinding)
            DatePicker(
                String(localized: "Starts", comment: "Reminder form: the start of the event"),
                selection: startBinding,
                displayedComponents: dates.isAllDay ? [.date] : [.date, .hourAndMinute]
            )
            Toggle(String(localized: "Ends", comment: "Reminder form: whether the event has an end"), isOn: hasEndBinding)
            if dates.hasEnd {
                HStack {
                    Spacer()
                    DatePicker(
                        String(localized: "Ends", comment: "Reminder form: whether the event has an end"),
                        selection: endBinding,
                        in: ReminderWallClock.date(minutes: dates.start, in: zone)...,
                        displayedComponents: dates.isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                }
            }
        } header: {
            Text(String(localized: "Date", comment: "Reminder form section: when the event is"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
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

    private var allDayBinding: Binding<Bool> {
        Binding(
            get: { dates.isAllDay },
            set: { allDay in
                guard allDay != dates.isAllDay else { return }
                let startDay = ReminderWallClock.day(dates.start)
                let endDay = max(ReminderWallClock.day(dates.end), startDay)
                if allDay {
                    dates.start = startDay * ReminderIdentity.minutesPerDay
                    dates.end = endDay * ReminderIdentity.minutesPerDay
                } else {
                    dates.start = startDay * ReminderIdentity.minutesPerDay + allDayTime
                    dates.end = endDay > startDay ? endDay * ReminderIdentity.minutesPerDay + allDayTime : dates.start + 60
                }
                dates.isAllDay = allDay
            }
        )
    }

    private var startBinding: Binding<Date> {
        Binding(
            get: { ReminderWallClock.date(minutes: dates.start, in: zone) },
            set: { date in
                var minutes = ReminderWallClock.minutes(of: date, in: zone)
                if dates.isAllDay { minutes = ReminderWallClock.day(minutes) * ReminderIdentity.minutesPerDay }
                // The end moves with the start, as in Calendar.
                dates.end += minutes - dates.start
                dates.start = minutes
            }
        )
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { ReminderWallClock.date(minutes: dates.end, in: zone) },
            set: { date in
                var minutes = ReminderWallClock.minutes(of: date, in: zone)
                if dates.isAllDay { minutes = ReminderWallClock.day(minutes) * ReminderIdentity.minutesPerDay }
                dates.end = max(minutes, dates.start)
            }
        )
    }

    private var hasEndBinding: Binding<Bool> {
        Binding(
            get: { dates.hasEnd },
            set: { hasEnd in
                if hasEnd, dates.end <= dates.start {
                    // A whole day ends the next day, so its end can have a notification.
                    dates.end = dates.start + (dates.isAllDay ? ReminderIdentity.minutesPerDay : 60)
                }
                dates.hasEnd = hasEnd
            }
        )
    }

    // MARK: Repeat

    private var repeatSection: some View {
        Section {
            Picker(String(localized: "Repeat", comment: "Reminder form: how the reminder repeats"), selection: frequencyBinding) {
                Text(String(localized: "Never", comment: "Reminder form: doesn't repeat / repeat never ends"))
                    .tag(ReminderRepeat.Frequency?.none)
                ForEach(ReminderRepeat.Frequency.allCases, id: \.self) { frequency in
                    Text(Self.title(of: frequency)).tag(Optional(frequency))
                }
            }
            if let rule = repeatRule {
                Stepper(value: intervalBinding, in: 1...ReminderRepeat.maxInterval) {
                    LabeledContent(
                        String(localized: "Every", comment: "Reminder form: repeat interval, followed by e.g. 2 weeks"),
                        value: Self.intervalText(rule)
                    )
                }
                if rule.frequency == .weekly {
                    WeekdayChips(selected: Set(effectiveWeekdays(rule))) { toggle($0) }
                }
                Picker(String(localized: "End Repeat", comment: "Reminder form: when a repeating reminder stops"), selection: repeatEndBinding) {
                    Text(String(localized: "Never", comment: "Reminder form: doesn't repeat / repeat never ends")).tag(RepeatEnd.never)
                    Text(String(localized: "On Date", comment: "Reminder form: the repeat ends on a date")).tag(RepeatEnd.onDate)
                    Text(String(localized: "After a Number of Times", comment: "Reminder form: the repeat ends after a count")).tag(RepeatEnd.afterCount)
                }
                switch rule.end {
                case .never:
                    EmptyView()
                case .until:
                    HStack {
                        Spacer()
                        DatePicker(
                            String(localized: "End Repeat", comment: "Reminder form: when a repeating reminder stops"),
                            selection: untilBinding,
                            in: ReminderWallClock.date(minutes: dates.start, in: zone)...,
                            displayedComponents: [.date]
                        )
                        .labelsHidden()
                    }
                case .count(let count):
                    Stepper(value: countBinding, in: 1...ReminderRepeat.maxCount) {
                        LabeledContent(
                            String(localized: "Number of Times", comment: "Reminder form: how many times a repeating reminder comes"),
                            value: count.formatted()
                        )
                    }
                }
            }
        } footer: {
            if let rule = repeatRule {
                if rule.frequency == .weekly, rule.weekdays.isEmpty {
                    Text(String(localized: "Repeats on the weekday of the start.", comment: "Reminder form: a weekly repeat without chosen days"))
                } else if rule.frequency == .monthly || rule.frequency == .yearly, dayOfMonth(dates.start) > 28 {
                    Text(String(localized: "Months without this day are skipped.", comment: "Reminder form: a monthly or yearly repeat on the 29th, 30th or 31st"))
                }
            }
        }
    }

    static func title(of frequency: ReminderRepeat.Frequency) -> String {
        switch frequency {
        case .daily: return String(localized: "Daily", comment: "Reminder form: repeat frequency")
        case .weekly: return String(localized: "Weekly", comment: "Reminder form: repeat frequency")
        case .monthly: return String(localized: "Monthly", comment: "Reminder form: repeat frequency")
        case .yearly: return String(localized: "Yearly", comment: "Reminder form: repeat frequency")
        }
    }

    /// "2 weeks", "1 day", in this device's language.
    static func intervalText(_ rule: ReminderRepeat) -> String {
        var components = DateComponents()
        switch rule.frequency {
        case .daily: components.day = rule.interval
        case .weekly: components.weekOfMonth = rule.interval
        case .monthly: components.month = rule.interval
        case .yearly: components.year = rule.interval
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .weekOfMonth, .month, .year]
        return formatter.string(from: components) ?? "\(rule.interval)"
    }

    private enum RepeatEnd: Hashable { case never, onDate, afterCount }

    private var frequencyBinding: Binding<ReminderRepeat.Frequency?> {
        Binding(
            get: { repeatRule?.frequency },
            set: { frequency in
                guard let frequency else {
                    repeatRule = nil
                    return
                }
                if var rule = repeatRule {
                    rule.frequency = frequency
                    if frequency != .weekly { rule.weekdays = [] }
                    repeatRule = rule
                } else if let initialRepeat, initialRepeat.frequency == frequency {
                    repeatRule = initialRepeat
                } else {
                    repeatRule = ReminderRepeat(frequency: frequency)
                }
            }
        )
    }

    private var intervalBinding: Binding<Int> {
        Binding(get: { repeatRule?.interval ?? 1 }, set: { repeatRule?.interval = $0 })
    }

    private var repeatEndBinding: Binding<RepeatEnd> {
        Binding(
            get: {
                switch repeatRule?.end {
                case .until?: return .onDate
                case .count?: return .afterCount
                default: return .never
                }
            },
            set: { kind in
                switch kind {
                case .never:
                    repeatRule?.end = .never
                case .onDate:
                    if case .until? = repeatRule?.end { return }
                    repeatRule?.end = .until(ReminderRepeat.untilText(endOfDay: ReminderWallClock.day(dates.start) + 30))
                case .afterCount:
                    if case .count? = repeatRule?.end { return }
                    repeatRule?.end = .count(10)
                }
            }
        )
    }

    private var untilBinding: Binding<Date> {
        Binding(
            get: {
                guard case .until(let text)? = repeatRule?.end, let day = ReminderRepeat.untilDay(text) else {
                    return ReminderWallClock.date(minutes: dates.start, in: zone)
                }
                return ReminderWallClock.date(minutes: day * ReminderIdentity.minutesPerDay, in: zone)
            },
            set: { date in
                let day = ReminderWallClock.day(ReminderWallClock.minutes(of: date, in: zone))
                repeatRule?.end = .until(ReminderRepeat.untilText(endOfDay: day))
            }
        )
    }

    private var countBinding: Binding<Int> {
        Binding(
            get: {
                if case .count(let count)? = repeatRule?.end { return count }
                return 1
            },
            set: { repeatRule?.end = .count($0) }
        )
    }

    private var startWeekday: ReminderRepeat.Weekday {
        ReminderRepeat.Weekday(calendarWeekday: ReminderWallClock.calendarWeekday(day: ReminderWallClock.day(dates.start))) ?? .monday
    }

    /// The days a weekly rule comes on: its own, or the start's when it names none.
    private func effectiveWeekdays(_ rule: ReminderRepeat) -> [ReminderRepeat.Weekday] {
        rule.weekdays.isEmpty ? [startWeekday] : rule.weekdays
    }

    private func toggle(_ weekday: ReminderRepeat.Weekday) {
        guard let rule = repeatRule else { return }
        var days = effectiveWeekdays(rule)
        if let index = days.firstIndex(of: weekday) {
            // At least one day stays.
            guard days.count > 1 else { return }
            days.remove(at: index)
        } else {
            days.append(weekday)
        }
        let ordered = ReminderRepeat.Weekday.allCases.filter(days.contains)
        repeatRule?.weekdays = ordered == [startWeekday] ? [] : ordered
    }

    private func dayOfMonth(_ minutes: Int) -> Int {
        Int(ReminderIdentity.formatLocalDate(ReminderWallClock.day(minutes)).suffix(2)) ?? 1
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
                String(localized: "Start", comment: "Reminder form: the notification about the start"),
                atEdge: String(localized: "At Start", comment: "Reminder form: notify at the start of the event"),
                selection: $startLead
            )
            if startLead == .custom {
                durationField($startCustom)
            }
            if dates.hasEnd {
                leadPicker(
                    String(localized: "End", comment: "Reminder form: the notification about the end"),
                    atEdge: String(localized: "At End", comment: "Reminder form: notify at the end of the event"),
                    selection: $endLead
                )
                .disabled(!hasEndAnchor)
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

    @ViewBuilder
    private func noticeFooter(hasEndAnchor: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
                    format: String(localized: "About the start: %@", comment: "Reminder form: when the notification about the start comes; %@ is a date and time"),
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
        if let built {
            Section {
                Text(verbatim: "#\(ReminderShorthand.labelName)=\"\(built.value)\"")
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
        if let existing {
            if built != original {
                edits.append(.update(
                    attributeId: existing.attributeId,
                    AttributeDraft(type: .label, name: existing.name, value: built.value, isInheritable: existing.isInheritable)
                ))
            }
        } else {
            edits.append(.add(AttributeDraft(type: .label, name: ReminderShorthand.labelName, value: built.value)))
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
        guard let existing else { return }
        if await model.save(.delete(attributeId: existing.attributeId)) {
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

/// The days of a weekly repeat, in this device's week order.
private struct WeekdayChips: View {
    let selected: Set<ReminderRepeat.Weekday>
    let toggle: (ReminderRepeat.Weekday) -> Void

    var body: some View {
        let calendar = Calendar.current
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        HStack(spacing: 6) {
            ForEach(order, id: \.self) { number in
                if let weekday = ReminderRepeat.Weekday(calendarWeekday: number) {
                    let isOn = selected.contains(weekday)
                    Button {
                        toggle(weekday)
                    } label: {
                        Text(calendar.veryShortStandaloneWeekdaySymbols[number - 1])
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(Circle().fill(isOn ? Color.accentColor : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(calendar.standaloneWeekdaySymbols[number - 1])
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The note's reminders, when it has more than one or one the form can't read: each opens in the form, or as a plain
/// label when it isn't a shorthand the form reads (the longhand `#reminder` of a calendar event, `off`, a rule Trilium
/// doesn't support yet).
struct ReminderChooser: View {
    let model: NoteAttributesModel

    private var labels: [AttributeItem] {
        model.owned.filter { $0.type == .label && $0.name == ReminderShorthand.labelName }
    }

    var body: some View {
        List {
            if !labels.isEmpty {
                Section {
                    ForEach(labels) { attribute in
                        if ReminderForm.opens(attribute), let reminder = ReminderShorthand.read(attribute.value) {
                            NavigationLink(value: AttributeRoute.reminder(attributeId: attribute.attributeId)) {
                                row(reminder, value: attribute.value)
                            }
                        } else {
                            NavigationLink(value: AttributeRoute.edit(attribute)) {
                                AttributeRowLabel(attribute: attribute)
                            }
                        }
                    }
                } footer: {
                    if labels.contains(where: { ReminderShorthand.read($0.value) == nil }) {
                        Text(String(
                            localized: "A reminder written another way opens as its label.",
                            comment: "Reminders list: a #reminder label the form can't read"
                        ))
                    }
                }
            }
            Section {
                NavigationLink(value: AttributeRoute.reminder(attributeId: nil)) {
                    Label(String(localized: "New Reminder", comment: "Reminder form title for a new reminder"), systemImage: "plus")
                }
            }
        }
        .navigationTitle(String(localized: "Reminders", comment: "Reminders list title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ reminder: ReminderShorthand, value: String) -> some View {
        let times = reminder.eventTimes
        let when = times.map { ReminderScheduler.localText($0.start, hasTime: !$0.isAllDay) } ?? reminder.startDate
        return HStack(spacing: 10) {
            Image(systemName: reminder.recurrence == nil ? "bell" : "repeat")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.description ?? when)
                    .lineLimit(1)
                Text(verbatim: reminder.description == nil ? value : when)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
