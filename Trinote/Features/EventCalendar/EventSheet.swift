import SwiftUI

/// What the calendar's sheet is open for.
enum EventSheetTarget: Identifiable {
    case new(ReminderForm.DateFields)
    case event(CalendarOccurrence)

    var id: String {
        switch self {
        case .new: "new"
        case .event(let occurrence): occurrence.id
        }
    }
}

/// An event's title, dates, repeat rule, colour and reminder, and what can be done with one date of a repeating event.
struct EventSheet: View {
    let model: EventCalendarModel
    let target: EventSheetTarget
    let onOpenNote: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var form: EventCalendarModel.EventForm
    @State private var original: EventCalendarModel.EventForm
    @State private var picksColor = false
    @State private var movesOccurrence = false
    @State private var showsReminders = false
    @State private var confirmsRemoval = false
    @State private var confirmsDelete = false
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?
    @FocusState private var isTitleFocused: Bool

    /// The calendar's times are the ones on the wall, wherever the device is; in UTC every one of them exists.
    static let zone = TimeZone(identifier: "UTC") ?? .gmt

    init(model: EventCalendarModel, target: EventSheetTarget, onOpenNote: @escaping (String) -> Void) {
        self.model = model
        self.target = target
        self.onOpenNote = onOpenNote
        let form: EventCalendarModel.EventForm
        switch target {
        case .new(let dates):
            var new = EventCalendarModel.EventForm(title: "", dates: dates)
            if let edge = model.reminderDefaults?.startEdge, edge.isOn { new.notice = .lead(edge.leadTime ?? .zero) }
            form = new
        case .event(let occurrence):
            form = model.sourceNote(occurrence.event.noteId).flatMap(model.form)
                ?? EventCalendarModel.EventForm(title: occurrence.event.title, dates: model.dates(of: occurrence))
        }
        _form = State(initialValue: form)
        _original = State(initialValue: form)
    }

    private var occurrence: CalendarOccurrence? { if case .event(let occurrence) = target { occurrence } else { nil } }
    private var noteId: String? { occurrence?.event.noteId }
    private var edits: CalendarEventEdits? { noteId.flatMap(model.sourceNote).map(CalendarEventEdits.init) }
    private var isNew: Bool { occurrence == nil }
    private var canEdit: Bool { isNew ? !model.settings.isReadOnly : model.canEdit }
    private var areDatesValid: Bool { !form.dates.hasEnd || form.dates.end >= form.dates.start }

    /// A rule the Repeat rows can't show.
    private var customRule: String? {
        guard original.rule == nil, let rule = edits?.longhand.date(.recurrence) else { return nil }
        return rule
    }

    var body: some View {
        NavigationStack {
            Form {
                titleSection
                Group {
                    datesSection
                    repeatSection
                    looksSection
                    if appState.supportsNotifications { reminderSection }
                }
                .disabled(!canEdit)
                if let occurrence, occurrence.event.isRecurring { occurrenceSection(occurrence) }
                skippedSection
                if !isNew { removalSection }
            }
            .environment(\.timeZone, Self.zone)
            .disabled(model.isSaving)
            .overlay { if model.isSaving { ProgressView() } }
            .navigationTitle(isNew ? String(localized: "New Event", comment: "Calendar: a new event, and its title when none is typed") : String(localized: "Event", comment: "Calendar: the sheet of an event"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? String(localized: "Add", comment: "Add button") : String(localized: "Save", comment: "Save")) {
                        Task { await save() }
                    }
                    .disabled(!canEdit || model.isSaving || !areDatesValid || (!isNew && form == original))
                }
            }
            .navigationDestination(isPresented: $picksColor) { colorPicker }
            .navigationDestination(isPresented: $movesOccurrence) {
                if let occurrence { MoveOccurrenceForm(model: model, occurrence: occurrence) { dismiss() } }
            }
        }
        .interactiveDismissDisabled(form != original)
        .alert(
            String(localized: "Error", comment: "Generic error title"),
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $showsReminders, onDismiss: { Task { await reread() } }) {
            if let noteId { NoteRemindersSheet(noteId: noteId, title: original.title) }
        }
        .protectedDeleteUnlockPrompt($protectedDeleteRequest)
        .onAppear { if isNew { isTitleFocused = true } }
    }

    // MARK: Fields

    private var titleSection: some View {
        Section {
            TextField(String(localized: "Title", comment: "Note title"), text: $form.title)
                .focused($isTitleFocused)
                .submitLabel(.done)
                .disabled(!canEdit || isTitleHidden)
            if let noteId {
                Button(String(localized: "Open Note", comment: "Open a note"), systemImage: "doc.text") {
                    dismiss()
                    onOpenNote(noteId)
                }
            }
        }
    }

    /// The title of a protected note is a placeholder while protected notes are locked.
    private var isTitleHidden: Bool { original.title == NoteItem.protectedTitlePlaceholder }

    private var datesSection: some View {
        Section {
            EventDateRows(dates: $form.dates, timeOfDay: 9 * 60, zone: Self.zone)
        } footer: {
            if occurrence?.event.isRecurring == true {
                Text(String(localized: "Changes to the dates and the repeat rule apply to every date of this event.", comment: "Calendar: the form of a repeating event"))
            }
        }
    }

    @ViewBuilder
    private var repeatSection: some View {
        if let customRule {
            Section {
                LabeledContent(String(localized: "Repeats", comment: "A repeating task"), value: customRule)
                Button(String(localized: "Remove", comment: "Remove"), role: .destructive) {
                    guard let noteId else { return }
                    Task { if await model.removeRule(noteId) { dismiss() } }
                }
            } footer: {
                Text(String(localized: "This rule says more than the fields here can. Edit it in the attributes of the note.", comment: "Calendar: a recurrence rule only the attribute editor can change"))
            }
        } else {
            RepeatRuleSection(rule: $form.rule, initialRule: original.rule, start: form.dates.start, zone: Self.zone)
        }
    }

    private var looksSection: some View {
        Section {
            Button { picksColor = true } label: {
                LabeledContent(String(localized: "Color", comment: "Color picker title")) {
                    if let color = TriliumNoteColorMapper.swiftUIColor(for: form.color) {
                        Circle().fill(color).frame(width: 20, height: 20)
                    } else {
                        Text(String(localized: "None", comment: "No value"))
                    }
                }
            }
            .tint(.primary)
            if form.rule?.frequency == .yearly, hasOwnTitleTemplate == false {
                Toggle(String(localized: "Show the Years in the Title", comment: "Calendar: a yearly event such as a birthday shows how many years have passed"), isOn: $form.countsYears)
            }
        }
    }

    /// The note has a title template other than the one the switch sets.
    private var hasOwnTitleTemplate: Bool {
        !original.countsYears && edits?.value(CalendarEventEdits.titleTemplateLabel)?.nilIfEmpty != nil
    }

    private var colorPicker: some View {
        NoteColorPickerContent(currentColorLabel: form.color) { color in
            form.color = color
            picksColor = false
        }
        .navigationTitle(String(localized: "Color", comment: "Color picker title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if form.color != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Remove", comment: "Remove")) {
                        form.color = nil
                        picksColor = false
                    }
                }
            }
        }
    }

    private var reminderSection: some View {
        let edge = isNew ? nil : edits?.longhand.startEdge
        let isFixed = edge.map { $0.lock != nil || ($0.isOffElsewhere && form.notice == .off) } ?? false
        return Section {
            Picker(String(localized: "Reminder", comment: "Reminder form title"), selection: $form.notice) {
                ForEach(notices, id: \.self) { notice in Text(Self.title(of: notice)).tag(notice) }
            }
            .disabled(isFixed)
            if !isNew {
                Button(String(localized: "More Reminder Options…", comment: "Calendar: opens the reminders of the event's note")) { showsReminders = true }
            }
        } footer: {
            if isFixed {
                Text(String(localized: "Another label decides this. Change it under More Reminder Options.", comment: "Calendar: the reminder of an event comes from an inherited label, or there are several"))
            }
        }
    }

    private var notices: [ReminderShorthand.Notice] {
        let minutes = form.dates.isAllDay ? [] : [5, 10, 15, 30, 60, 120].map { ReminderDuration(days: 0, minutes: $0) }
        var leads = [.zero] + minutes + [1, 2, 7].map { ReminderDuration(days: $0, minutes: 0) }
        for notice in [form.notice, original.notice] {
            if let lead = notice.lead, !leads.contains(lead) { leads.append(lead) }
        }
        return [.off] + leads.sorted { $0.totalMinutes < $1.totalMinutes }.map(ReminderShorthand.Notice.lead)
    }

    private static func title(of notice: ReminderShorthand.Notice) -> String {
        guard let lead = notice.lead else { return String(localized: "None", comment: "No value") }
        guard !lead.isZero else { return String(localized: "At Start", comment: "Reminder form: notify at the start of the event") }
        return String(format: String(localized: "%@ before", comment: "Reminder form: notify this long before; %@ is a duration such as 30 minutes"), lead.displayText)
    }

    // MARK: One date

    private func occurrenceSection(_ occurrence: CalendarOccurrence) -> some View {
        Section {
            Button(String(localized: "Move This Date…", comment: "Calendar: move one date of a repeating event"), systemImage: "calendar.badge.clock") { movesOccurrence = true }
            Button(String(localized: "Skip This Date", comment: "Calendar: leave out one date of a repeating event"), systemImage: "calendar.badge.minus") {
                Task { if await model.skip(occurrence) { dismiss() } }
            }
            if model.canSplit(occurrence) {
                Button(String(localized: "Split Series Here", comment: "Calendar: from this date on, the repeating event becomes an event of its own (Trilium's wording)"), systemImage: "scissors") {
                    Task { if await model.split(occurrence) { dismiss() } }
                }
            }
        } header: {
            Text(verbatim: CalendarText.day(occurrence.firstDay, "EEEEdMMMM"))
        } footer: {
            if model.canSplit(occurrence) {
                Text(String(localized: "Splitting ends this event the day before and makes a copy that goes on from this date.", comment: "Calendar: what Split Series Here does"))
            }
        }
        .disabled(!canEdit)
    }

    @ViewBuilder
    private var skippedSection: some View {
        if let edits, let noteId, !edits.skippedDays.isEmpty {
            Section {
                DisclosureGroup(String(localized: "Skipped Dates", comment: "Calendar: the dates a repeating event leaves out")) {
                    ForEach(edits.skippedDays, id: \.self) { day in
                        LabeledContent {
                            Button(String(localized: "Restore", comment: "Restore")) { Task { _ = await model.restore(day, noteId: noteId) } }
                                .disabled(!canEdit)
                        } label: {
                            Text(verbatim: CalendarText.day(day, "EEEdMMMy"))
                        }
                    }
                }
            }
        }
    }

    // MARK: Removing

    private var removalSection: some View {
        Section {
            Button(String(localized: "Remove from Calendar", comment: "Calendar: the event's note stays, without its date"), role: .destructive) { confirmsRemoval = true }
                .confirmationDialog(
                    String(localized: "Remove “\(original.title)” from the calendar?", comment: "Calendar: confirm; the event's title"),
                    isPresented: $confirmsRemoval, titleVisibility: .visible
                ) {
                    Button(String(localized: "Remove from Calendar", comment: "Calendar: the event's note stays, without its date"), role: .destructive) {
                        guard let noteId else { return }
                        Task { if await model.removeFromCalendar(noteId) { dismiss() } }
                    }
                } message: {
                    Text(String(localized: "The note stays, without its date.", comment: "Calendar: what Remove from Calendar does"))
                }
            Button(String(localized: "Delete Note…", comment: "Delete a note after asking"), role: .destructive) {
                guard let noteId else { return }
                ProtectedDeleteGuard.requestDelete(noteIds: [noteId], appState: appState, request: $protectedDeleteRequest) { confirmsDelete = true }
            }
            .confirmationDialog(
                String(format: String(localized: "Delete “%@”?", comment: "Confirm deleting a note; %@ is its title"), original.title),
                isPresented: $confirmsDelete, titleVisibility: .visible
            ) {
                Button(String(localized: "Delete", comment: "Delete"), role: .destructive) {
                    guard let noteId else { return }
                    Task { if await model.delete(noteId) { dismiss() } }
                }
            }
        }
        .disabled(!canEdit)
    }

    // MARK: Saving

    private func save() async {
        let isSaved = if let noteId { await model.save(noteId, from: original, to: form) } else { await model.add(form) }
        if isSaved { dismiss() }
    }

    /// After the reminders changed in their own sheet. What was typed here stays.
    private func reread() async {
        await model.reload()
        guard let noteId, let fresh = model.sourceNote(noteId).flatMap(model.form) else { return }
        let old = original
        original = fresh
        if form.title == old.title { form.title = fresh.title }
        if form.dates == old.dates { form.dates = fresh.dates }
        if form.rule == old.rule { form.rule = fresh.rule }
        if form.color == old.color { form.color = fresh.color }
        if form.notice == old.notice { form.notice = fresh.notice }
        if form.countsYears == old.countsYears { form.countsYears = fresh.countsYears }
    }
}

/// New dates for one date of a repeating event.
private struct MoveOccurrenceForm: View {
    let model: EventCalendarModel
    let occurrence: CalendarOccurrence
    let onMoved: () -> Void

    @State private var dates: ReminderForm.DateFields

    init(model: EventCalendarModel, occurrence: CalendarOccurrence, onMoved: @escaping () -> Void) {
        self.model = model
        self.occurrence = occurrence
        self.onMoved = onMoved
        _dates = State(initialValue: model.dates(of: occurrence))
    }

    var body: some View {
        Form {
            Section {
                EventDateRows(dates: $dates, timeOfDay: 9 * 60, zone: EventSheet.zone)
            } footer: {
                Text(String(localized: "This date becomes a note of its own under the event, and the event skips it.", comment: "Calendar: what moving one date of a repeating event does"))
            }
        }
        .environment(\.timeZone, EventSheet.zone)
        .disabled(model.isSaving)
        .navigationTitle(CalendarText.day(occurrence.firstDay, "EEEdMMM"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Move", comment: "Move")) {
                    Task { if await model.moveOccurrence(occurrence, to: dates) { onMoved() } }
                }
                .disabled(model.isSaving || dates == model.dates(of: occurrence))
            }
        }
    }
}
