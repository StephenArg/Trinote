import Foundation
import Observation

/// An event calendar (`#viewType=calendar`): the events of the notes below it, the dates on screen, and the settings its
/// labels hold. Reads from the cache, so it opens offline.
@Observable
@MainActor
final class EventCalendarModel {
    /// The views, by the names `#calendar:view` gives them.
    enum ViewMode: String, CaseIterable, Identifiable {
        case day = "timeGridDay", week = "timeGridWeek", month = "dayGridMonth", year = "multiMonthYear", list = "listMonth"
        var id: String { rawValue }
        var isTimeGrid: Bool { self == .day || self == .week }
    }

    struct Settings: Equatable {
        var hidesWeekends = false
        var showsWeekNumbers = false
        var hidesRoutineEvents = false
        var includesArchived = false
        var slotMinutes = 15
        var labelMinutes = 60
        /// `#calendar:initialDate`: the day the calendar opens on instead of today.
        var pinnedDay: Int?
        var isReadOnly = false
    }

    struct Problem: Identifiable, Equatable {
        let id: String
        let title: String
    }

    let viewModel: NoteDetailViewModel
    let appState: AppState

    private(set) var mode = ViewMode.month
    /// The day the view stands on: selected in the month, the only one of the day view.
    private(set) var focusDay = EventCalendarModel.currentDay()
    private(set) var today = EventCalendarModel.currentDay()
    private(set) var settings = Settings()
    private(set) var isLoaded = false
    /// What stands on the days of the view, in order. A dragged one is at its new place while that is being saved.
    var occurrences: [CalendarOccurrence] {
        guard !moves.isEmpty else { return found }
        return found.map { occurrence in
            moves[occurrence.id].map { CalendarOccurrence(event: occurrence.event, start: $0) } ?? occurrence
        }.sorted(by: CalendarOccurrence.areInOrder)
    }
    private var found: [CalendarOccurrence] = []
    /// New starts by the id of the occurrence.
    var moves: [String: Int] = [:]
    var isSaving = false
    /// An event is under the finger, so a sideways move doesn't turn the page.
    @ObservationIgnored var isDragging = false
    var errorMessage: String?
    /// Events whose rule can't be read.
    private(set) var problems: [Problem] = []

    @ObservationIgnored private(set) var source: CalendarSource?
    @ObservationIgnored private var events: [CalendarEvent] = []
    @ObservationIgnored private let engine = RecurrenceRuleEngine()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var viewSaveTask: Task<Void, Never>?
    @ObservationIgnored private var config: Data?
    @ObservationIgnored private var hasReadConfig = false

    init(viewModel: NoteDetailViewModel, appState: AppState) {
        self.viewModel = viewModel
        self.appState = appState
        config = UserDefaults.standard.data(forKey: configKey)
    }

    var canEdit: Bool { viewModel.isOnline && !settings.isReadOnly }
    var firstWeekday: Int { Calendar.current.firstWeekday }

    nonisolated static func currentDay() -> Int { ReminderIdentity.parseExistingDate(TaskDate.today()) ?? 0 }

    // MARK: - Loading

    func load(_ note: NoteItem) async {
        guard let loaded = await viewModel.loadCalendarSource(for: note, config: config), !Task.isCancelled else { return }
        await show(loaded, note: note)
        // The attributes on the events: the settings of the last visit do until the server's are read.
        guard !hasReadConfig, viewModel.isOnline else { return }
        let read = await viewModel.loadViewConfigData(for: note, title: NoteDetailViewModel.calendarConfigTitle)
        guard !Task.isCancelled else { return }
        hasReadConfig = true
        guard read != config else { return }
        config = read
        UserDefaults.standard.set(read, forKey: configKey)
        if let again = await viewModel.loadCalendarSource(for: note, config: read), !Task.isCancelled { await show(again, note: note) }
    }

    private var configKey: String { "eventCalendar.config.\(viewModel.serverProfileId ?? "").\(viewModel.noteId)" }

    private func show(_ loaded: CalendarSource, note: NoteItem) async {
        source = loaded
        let calendar = loaded.calendar
        func isOn(_ name: String) -> Bool { CollectionNoteModels.isTruthyLabel(calendar.label(name)) }
        settings = Settings(
            hidesWeekends: isOn("calendar:hideWeekends"), showsWeekNumbers: isOn("calendar:weekNumbers"),
            hidesRoutineEvents: isOn("calendar:hideRoutineEvents"), includesArchived: isOn("includeArchived"),
            slotMinutes: CalendarGrid.slotMinutes(calendar.label("calendar:slotDuration")) ?? 15,
            labelMinutes: CalendarGrid.slotMinutes(calendar.label("calendar:slotLabelInterval")) ?? 60,
            pinnedDay: calendar.label("calendar:initialDate").flatMap { ReminderIdentity.parseExistingDate(String($0.prefix(10))) },
            isReadOnly: !note.isContentWritable || isOn("readOnly")
        )
        if !isLoaded {
            mode = calendar.label("calendar:view").flatMap(ViewMode.init) ?? .month
            focusDay = settings.pinnedDay ?? today
            settleOnShownDay(step: 1)
        }

        let engine = self.engine
        let (events, problems) = await Task.detached(priority: .userInitiated) {
            let builder = CalendarEventBuilder(displayedAttributes: loaded.displayedAttributes, targets: loaded.targets)
            var events: [CalendarEvent] = [], problems: [Problem] = []
            for note in loaded.notes {
                do {
                    events += try builder.events(for: note, engine: engine)
                } catch {
                    problems.append(Problem(id: note.noteId, title: note.title))
                }
            }
            return (events, problems)
        }.value
        guard !Task.isCancelled else { return }
        self.events = events
        self.problems = problems
        await refresh().value
        isLoaded = true
    }

    /// Works out the occurrences on the days of the view. The old ones stay until then.
    @discardableResult
    private func refresh() -> Task<Void, Never> {
        refreshTask?.cancel()
        let range = visibleDays.lowerBound * ReminderIdentity.minutesPerDay..<visibleDays.upperBound * ReminderIdentity.minutesPerDay
        let events = settings.hidesRoutineEvents && !mode.isTimeGrid ? self.events.filter { !$0.isRoutine } : self.events
        let engine = self.engine
        let task = Task {
            let found = await Task.detached(priority: .userInitiated) {
                events.flatMap { $0.occurrences(in: range, engine: engine) }.sorted(by: CalendarOccurrence.areInOrder)
            }.value
            if !Task.isCancelled { self.found = found }
        }
        refreshTask = task
        return task
    }

    // MARK: - The days on screen

    var visibleDays: Range<Int> {
        switch mode {
        case .day: return focusDay..<focusDay + 1
        case .week:
            let start = CalendarGrid.weekStart(focusDay, firstWeekday: firstWeekday)
            return start..<start + 7
        case .month:
            let weeks = CalendarGrid.monthWeeks(focusDay, firstWeekday: firstWeekday)
            return weeks[0]..<weeks[weeks.count - 1] + 7
        case .list:
            let start = CalendarGrid.monthStart(focusDay)
            return start..<CalendarGrid.addMonths(start, 1)
        case .year:
            let year = ReminderIdentity.civilDate(focusDay).0
            return ReminderIdentity.dayNumber(year: year, month: 1, day: 1)..<ReminderIdentity.dayNumber(year: year + 1, month: 1, day: 1)
        }
    }

    /// The columns of the day and week views.
    var gridDays: [Int] { mode == .day ? [focusDay] : CalendarGrid.weekDays(visibleDays.lowerBound, hidesWeekends: settings.hidesWeekends) }

    func occurrences(on day: Int) -> [CalendarOccurrence] { occurrences.filter { $0.firstDay <= day && $0.lastDay >= day } }

    func step(_ direction: Int) {
        switch mode {
        case .day: focusDay += direction
        case .week: focusDay += 7 * direction
        case .month, .list: focusDay = CalendarGrid.monthStart(CalendarGrid.addMonths(focusDay, direction))
        case .year: focusDay = CalendarGrid.addMonths(focusDay, 12 * direction)
        }
        // A month opens on today where it holds it, as Calendar does.
        if mode == .month || mode == .list, CalendarGrid.monthStart(focusDay) == CalendarGrid.monthStart(today) { focusDay = today }
        settleOnShownDay(step: direction)
        refresh()
    }

    func goToToday() { go(to: today) }

    func go(to day: Int, mode newMode: ViewMode? = nil) {
        if let newMode, newMode != mode { setMode(newMode, day: day) } else {
            let old = visibleDays
            focusDay = day
            settleOnShownDay(step: 1)
            if visibleDays != old { refresh() }
        }
    }

    func setMode(_ newMode: ViewMode, day: Int? = nil) {
        guard newMode != mode || day != nil else { return }
        mode = newMode
        if let day { focusDay = day }
        settleOnShownDay(step: 1)
        refresh()
        saveMode()
    }

    /// Off a weekend that isn't shown.
    private func settleOnShownDay(step: Int) {
        guard settings.hidesWeekends, mode != .year, mode != .list else { return }
        while CalendarGrid.isWeekend(focusDay) { focusDay += step < 0 ? -1 : 1 }
    }

    func dayChanged() {
        let wasToday = focusDay == today
        today = Self.currentDay()
        if wasToday, focusDay != today { go(to: today) }
    }

    // MARK: - Settings

    /// Trilium keeps the view in the calendar's label. It isn't worth an error where that doesn't work.
    private func saveMode() {
        viewSaveTask?.cancel()
        guard canEdit else { return }
        let name = mode.rawValue
        viewSaveTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, canEdit, let client = viewModel.client, let note = viewModel.note else { return }
            let own = note.attributes.first { $0.type == .label && $0.name == "calendar:view" }
            guard own?.value != name else { return }
            do {
                _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                    noteId: note.noteId, attributeId: own?.attributeId, type: "label", name: "calendar:view", value: name, isInheritable: false
                ))
                await viewModel.applyNoteAfterLabelWrite(try await client.getNote(note.noteId))
            } catch {
                Log.api.debug("The calendar's view was not saved: \(error)")
            }
        }
    }

    func setOption(_ name: String, _ value: String?) async {
        guard let note = viewModel.note else { return }
        if let value {
            await viewModel.setNoteLabel(noteId: note.noteId, name: name, value: value)
        } else if await viewModel.removeNoteLabel(noteId: note.noteId, name: name),
                  CollectionNoteModels.isTruthyLabel(viewModel.note.flatMap { inheritedLabel(name, of: $0) }) {
            // Another note still turns it on.
            await viewModel.setNoteLabel(noteId: note.noteId, name: name, value: "false")
        }
        await reload()
    }

    private func inheritedLabel(_ name: String, of note: NoteItem) -> String? {
        note.inheritedAttributes.first { $0.type == .label && $0.name == name }?.value
    }

    func setSlot(_ name: String, minutes: Int) async {
        await setOption(name, String(format: "%02d:%02d:00", minutes / 60, minutes % 60))
    }

    func setPinned(_ isPinned: Bool) async {
        await setOption("calendar:initialDate", isPinned ? ReminderIdentity.formatLocalDate(focusDay) : nil)
    }

    func reload() async {
        if let note = viewModel.note { await load(note) }
    }
}
