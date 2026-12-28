import SwiftUI

/// A collection's calendar (`#viewType=calendar`): the events of the notes below it by day, week, month, year or in a list.
/// The journal's calendar is another one (`CalendarNoteView`).
struct EventCalendarView: View {
    let viewModel: NoteDetailViewModel
    let note: NoteItem
    let onOpenNote: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var model: EventCalendarModel
    @State private var sheet: EventSheetTarget?

    init(viewModel: NoteDetailViewModel, note: NoteItem, appState: AppState, onOpenNote: @escaping (String) -> Void) {
        self.viewModel = viewModel
        self.note = note
        self.onOpenNote = onOpenNote
        _model = State(initialValue: EventCalendarModel(viewModel: viewModel, appState: appState))
    }

    /// Changes whenever the events must be read again.
    private var loadKey: String {
        "\(note.noteId)|\(viewModel.childrenRevision)|\(appState.protectedSessionActive)|\(viewModel.isOnline)|\(appState.syncManager.lastSyncDate?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            problems
            Divider()
            if model.isLoaded {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .simultaneousGesture(swipe)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: loadKey) { await model.load(viewModel.note ?? note) }
        .sheet(item: $sheet) { EventSheet(model: model, target: $0, onOpenNote: onOpenNote) }
        .alert(
            String(localized: "Error", comment: "Generic error title"),
            isPresented: Binding(get: { model.errorMessage != nil && sheet == nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.dayChanged() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in model.dayChanged() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.mode {
        case .month: EventCalendarMonthView(model: model, onSelect: select)
        case .day, .week: EventCalendarTimeGridView(model: model, onSelect: select) { sheet = .new($0) }.id(model.mode)
        case .year: EventCalendarYearView(model: model)
        case .list: EventCalendarListView(model: model, onSelect: select).id(model.visibleDays)
        }
    }

    private func select(_ occurrence: CalendarOccurrence) { sheet = .event(occurrence) }

    /// Sideways to the next or previous dates.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 40)
            .onEnded { drag in
                let across = drag.translation.width, down = drag.translation.height
                guard !model.isDragging, abs(across) > 60, abs(across) > abs(down) * 2 else { return }
                model.step((across < 0) == (layoutDirection == .leftToRight) ? 1 : -1)
            }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                CollectionViewMenu(viewModel: viewModel, view: .calendar)
                    .disabled(!viewModel.isOnline || !note.isContentWritable)
                Spacer(minLength: 0)
                modeMenu
                optionsMenu
            }
            HStack(spacing: 4) {
                Text(verbatim: CalendarText.title(mode: model.mode, focusDay: model.focusDay, days: model.mode == .week ? model.gridDays : []))
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                stepButton("chevron.backward", String(localized: "Previous", comment: "Previous"), -1)
                Button(String(localized: "Today", comment: "Due date of a task")) { model.goToToday() }
                    .font(.subheadline)
                    .frame(minHeight: 36)
                stepButton("chevron.forward", String(localized: "Next", comment: "Next"), 1)
                if !model.settings.isReadOnly {
                    Button { sheet = .new(model.newDates) } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 40, height: 36)
                            .contentShape(Rectangle())
                    }
                    .disabled(!model.isLoaded)
                    .accessibilityLabel(String(localized: "New Event", comment: "Calendar: a new event, and its title when none is typed"))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func stepButton(_ systemImage: String, _ title: String, _ direction: Int) -> some View {
        Button { model.step(direction) } label: {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(width: 40, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private var modeMenu: some View {
        Menu {
            Picker(String(localized: "View", comment: "Calendar: day, week, month, year or list"), selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                ForEach(EventCalendarModel.ViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(model.mode.title).font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .accessibilityLabel(String(localized: "View", comment: "Calendar: day, week, month, year or list"))
        .accessibilityValue(model.mode.title)
    }

    private var optionsMenu: some View {
        let settings = model.settings
        return Menu {
            Toggle(String(localized: "Hide Weekends", comment: "Calendar option"), isOn: option("calendar:hideWeekends", settings.hidesWeekends))
            Toggle(String(localized: "Show Week Numbers", comment: "Calendar option"), isOn: option("calendar:weekNumbers", settings.showsWeekNumbers))
            Toggle(isOn: option("calendar:hideRoutineEvents", settings.hidesRoutineEvents)) {
                Text(String(localized: "Hide Routine Events", comment: "Calendar option"))
                Text(String(localized: "Timed events on 4 or more days a week, in the month, year and list views.", comment: "Calendar option: Hide Routine Events"))
            }
            Toggle(String(localized: "Show Archived", comment: "Kanban show archived columns and notes"), isOn: option("includeArchived", settings.includesArchived))
            if model.mode.isTimeGrid {
                Divider()
                slotPicker(String(localized: "Time Slots", comment: "Calendar option: how long a row of the day and week views lasts"), "calendar:slotDuration", settings.slotMinutes, [5, 10, 15, 20, 30, 60])
                slotPicker(String(localized: "Time Labels", comment: "Calendar option: how far apart the times beside the day and week views are"), "calendar:slotLabelInterval", settings.labelMinutes, [15, 30, 60])
            }
            if let defaults = model.reminderDefaults {
                let start = defaults.startEdge, end = defaults.endEdge
                Divider()
                Section(String(localized: "Remind for", comment: "Calendar option: heads the two below (Trilium's wording)")) {
                    Toggle(String(localized: "Start of Every Event", comment: "Calendar option: Remind for"), isOn: Binding(
                        get: { start.isOn }, set: { value in Task { await model.setReminderDefaults(start: value, end: end.isOn) } }
                    ))
                    .disabled(start.isOffElsewhere && !start.isOn)
                    Toggle(String(localized: "End of Every Event", comment: "Calendar option: Remind for"), isOn: Binding(
                        get: { end.isOn }, set: { value in Task { await model.setReminderDefaults(start: start.isOn, end: value) } }
                    ))
                    .disabled(end.isOffElsewhere && !end.isOn)
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { settings.pinnedDay != nil }, set: { value in Task { await model.setPinned(value) } })) {
                Text(String(localized: "Always Open on This Date", comment: "Calendar option: open on the date on screen instead of today"))
                if let day = settings.pinnedDay { Text(verbatim: CalendarText.day(day, "dMMMy")) }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.subheadline)
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
        }
        .disabled(!model.canEdit)
        .accessibilityLabel(String(localized: "Calendar Options", comment: "Calendar: menu button"))
    }

    private func option(_ name: String, _ isOn: Bool) -> Binding<Bool> {
        Binding(get: { isOn }, set: { value in Task { await model.setOption(name, value ? "" : nil) } })
    }

    private func slotPicker(_ title: String, _ name: String, _ minutes: Int, _ choices: [Int]) -> some View {
        Picker(title, selection: Binding(get: { minutes }, set: { value in Task { await model.setSlot(name, minutes: value) } })) {
            ForEach(choices.contains(minutes) ? choices : (choices + [minutes]).sorted(), id: \.self) { value in
                Text(verbatim: Duration.seconds(value * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))).tag(value)
            }
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private var problems: some View {
        if let first = model.problems.first {
            Button { onOpenNote(first.id) } label: {
                Label(
                    model.problems.count == 1
                        ? String(localized: "“\(first.title)” isn’t shown because its repeat rule can’t be read.", comment: "Calendar: an event whose recurrence rule is broken; its title")
                        : String(localized: "\(model.problems.count) events aren’t shown because their repeat rules can’t be read.", comment: "Calendar: events whose recurrence rules are broken"),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
