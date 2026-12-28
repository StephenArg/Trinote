import SwiftUI

/// The bar under a Task List that adds a task: its title, a due date, a priority and a reminder.
struct TaskAddBar: View {
    /// Whether the task was made; what was typed comes back when it wasn't.
    let onAdd: (TaskDraft) async -> Bool

    @State private var draft = TaskDraft()
    @State private var isSaving = false
    @State private var picks: Pick?
    /// Goes up with each task made, which moves the bar down.
    @State private var addedCount = 0
    @FocusState private var isFocused: Bool

    private enum Pick: String, Identifiable {
        case due, reminder
        var id: String { rawValue }
    }

    private var hasOptions: Bool { isFocused || draft != TaskDraft() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Above the field: the keyboard comes up right under what is typed in, and would cover them there.
            if hasOptions {
                HStack(spacing: 8) {
                    chip(
                        dueText ?? String(localized: "Due Date", comment: "Task List"), systemImage: "calendar", isSet: draft.dueDate != nil
                    ) { picks = .due }
                    Menu {
                        TaskPriorityMenuItems(current: draft.priority) { draft.priority = $0 }
                    } label: {
                        chipLabel(
                            draft.priority.map(TaskPriorityMenuItems.title) ?? String(localized: "Priority", comment: "Task priority"),
                            systemImage: draft.priority?.systemImage ?? "flag", isSet: draft.priority != nil
                        )
                    }
                    chip(
                        reminderText ?? String(localized: "Remind Me", comment: "Task List: set a reminder for a new task"),
                        systemImage: "bell", isSet: draft.reminder != nil
                    ) { picks = .reminder }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .foregroundStyle(.secondary)
                TextField(String(localized: "Add a Task", comment: "Task List: the field for a new task's title"), text: $draft.title)
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit(add)
                if !draft.trimmedTitle.isEmpty {
                    Button(String(localized: "Add", comment: "Add button"), action: add)
                        .font(.body.weight(.semibold))
                        .disabled(isSaving)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background { if isFocused { ScrollIntoView(trigger: addedCount) } }
        .animation(.snappy(duration: 0.2), value: hasOptions)
        .sheet(item: $picks) { pick in
            switch pick {
            case .due:
                TaskDatePickerSheet(
                    title: String(localized: "Due Date", comment: "Task List"), date: draft.dueDate, time: draft.dueTime, isTimeRequired: false
                ) { draft.dueDate = $0; draft.dueTime = $1 }
            case .reminder:
                let shorthand = draft.reminder.flatMap(ReminderShorthand.read)
                TaskDatePickerSheet(
                    title: String(localized: "Reminder", comment: "Reminder form title"),
                    date: shorthand?.startDate ?? draft.dueDate, time: shorthand?.startTime ?? draft.dueTime, isTimeRequired: true
                ) { date, time in draft.reminder = date.flatMap { date in time.map { "\(date) \($0)" } } }
            }
        }
    }

    private var dueText: String? {
        draft.dueDate.map { TaskDateText.due(date: $0, time: draft.dueTime, today: TaskDate.today()) }
    }

    private var reminderText: String? {
        draft.reminder.flatMap(ReminderShorthand.read).map {
            TaskDateText.due(date: $0.startDate, time: $0.startTime, today: TaskDate.today())
        }
    }

    private func chip(_ text: String, systemImage: String, isSet: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(text, systemImage: systemImage, isSet: isSet) }
            .buttonStyle(.plain)
    }

    private func chipLabel(_ text: String, systemImage: String, isSet: Bool) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .foregroundStyle(isSet ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func add() {
        guard !draft.trimmedTitle.isEmpty, !isSaving else { return }
        let submitted = draft
        // Cleared at once, so the next task can be typed meanwhile.
        draft = TaskDraft()
        isSaving = true
        isFocused = true
        Task {
            if await onAdd(submitted) { addedCount += 1 } else if draft.title.isEmpty { draft = submitted }
            isSaving = false
        }
    }
}

/// Keeps what it is behind in sight, above the keyboard, when `trigger` changes.
private struct ScrollIntoView: UIViewRepresentable {
    let trigger: Int

    func makeCoordinator() -> Coordinator { Coordinator(trigger: trigger) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard context.coordinator.trigger != trigger else { return }
        context.coordinator.trigger = trigger
        // After the row that was added has pushed it down.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak view] in
            guard let view else { return }
            var parent = view.superview
            while let current = parent, !(current is UIScrollView) { parent = current.superview }
            guard let scrollView = parent as? UIScrollView else { return }
            scrollView.scrollRectToVisible(view.convert(view.bounds, to: scrollView).insetBy(dx: 0, dy: -8), animated: true)
        }
    }

    final class Coordinator {
        var trigger: Int
        init(trigger: Int) { self.trigger = trigger }
    }
}

/// Picks a day, and a time when wanted. Dates are wall-clock text, as the labels hold them.
struct TaskDatePickerSheet: View {
    let title: String
    let isTimeRequired: Bool
    /// Nil date: removed.
    let onPick: (String?, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var hasTime: Bool
    private let hadDate: Bool

    init(title: String, date: String?, time: String?, isTimeRequired: Bool, onPick: @escaping (String?, String?) -> Void) {
        self.title = title
        self.isTimeRequired = isTimeRequired
        self.onPick = onPick
        hadDate = date != nil
        let now = ReminderWallClock.minutes(of: Date(), in: .current)
        let nextHour = (ReminderIdentity.floorDiv(now, 60) + 1) * 60
        let day = date.flatMap(ReminderIdentity.parseExistingDate)
        let minutes = time.flatMap(ReminderIdentity.parseLocalTime)
        let start = day.map { $0 * ReminderIdentity.minutesPerDay + (minutes ?? 9 * 60) } ?? nextHour
        _date = State(initialValue: ReminderWallClock.date(minutes: start, in: .current))
        _hasTime = State(initialValue: isTimeRequired || minutes != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker(title, selection: $date, displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                if !isTimeRequired {
                    Toggle(String(localized: "Time", comment: "Whether a date has a time"), isOn: $hasTime.animation())
                }
                if hasTime {
                    DatePicker(String(localized: "Time", comment: "Whether a date has a time"), selection: $date, displayedComponents: [.hourAndMinute])
                }
                if hadDate {
                    Button(String(localized: "Remove", comment: "Remove"), role: .destructive) {
                        onPick(nil, nil)
                        dismiss()
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Done")) {
                        let text = TaskDate.localDateTime(date)
                        onPick(String(text.prefix(10)), hasTime ? String(text.suffix(5)) : nil)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}
