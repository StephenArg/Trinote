import SwiftUI

/// A task's fields, as Trilium's task pane has them: status, when it was completed, due date, repeat, priority and
/// reminder. Every change is saved at once; the note itself opens from the button.
struct TaskDetailsSheet: View {
    let model: TaskListModel
    let noteId: String
    let onOpenNote: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picks: Pick?
    @State private var rule: ReminderRepeat?
    @State private var savedRule: ReminderRepeat?

    private enum Pick: String, Identifiable {
        case due, reminder, completed
        var id: String { rawValue }
    }

    private var item: TaskListItem? { model.rows[noteId]?.item }

    var body: some View {
        NavigationStack {
            Form {
                if let item {
                    Section {
                        Text(item.title)
                            .font(.headline)
                        Button(String(localized: "Open Note", comment: "Open a note"), systemImage: "doc.text") {
                            dismiss()
                            onOpenNote(noteId)
                        }
                    }
                    Section {
                        statusRow(item)
                        if TaskPlanner.state(named: item.stateName, in: model.states).isCompleted {
                            dateRow(
                                String(localized: "Completed", comment: "Task List group"),
                                TaskDate.completedMoment(item.completedDateText).map { text(of: TaskDate.localDateTime($0)) }, pick: .completed
                            )
                        }
                        Picker(String(localized: "Priority", comment: "Task priority"), selection: priority(item)) {
                            ForEach([nil, .low, .medium, .high] as [TaskPriority?], id: \.self) { priority in
                                Text(TaskPriorityMenuItems.title(priority)).tag(priority)
                            }
                        }
                    }
                    Section {
                        dateRow(
                            String(localized: "Due Date", comment: "Task List"),
                            item.dueDate.map { TaskDateText.due(date: $0, time: item.dueTime, today: TaskDate.today()) } ?? item.dueDateText,
                            pick: .due
                        )
                        dateRow(
                            String(localized: "Reminder", comment: "Reminder form title"),
                            item.reminder.flatMap(ReminderShorthand.read).map {
                                TaskDateText.due(date: $0.startDate, time: $0.startTime, today: TaskDate.today())
                            },
                            pick: .reminder
                        )
                    }
                    if let recurrence = item.recurrence, ReminderRepeat.parse(recurrence) == nil {
                        Section {
                            LabeledContent(String(localized: "Repeats", comment: "A repeating task"), value: recurrence)
                            Button(String(localized: "Remove", comment: "Remove"), role: .destructive) { save(rule: nil) }
                        } footer: {
                            Text(String(
                                localized: "Tasks can’t repeat by this rule, so the task is simply completed when it is marked as done.",
                                comment: "Task List: a #taskRecurrence the reminders don't support"
                            ))
                        }
                    } else {
                        RepeatRuleSection(rule: $rule, initialRule: savedRule, start: start(of: item), zone: .current)
                    }
                }
            }
            .disabled(!model.canEdit || model.busy.contains(noteId))
            .navigationTitle(String(localized: "Task Details", comment: "Task List: a task's dates, state and priority"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Done")) { dismiss() }
                }
            }
        }
        .undoNoticeOverlay()
        .sheet(item: $picks, content: picker)
        .onAppear { readRule() }
        .onChange(of: item?.recurrence) { _, _ in readRule() }
        .task(id: rule) {
            guard rule != savedRule else { return }
            // Steppers and weekdays change several times in a row; one request for all of it.
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled, rule != savedRule { save(rule: rule) }
        }
        .onDisappear { if rule != savedRule { save(rule: rule) } }
    }

    // MARK: Rows

    private func statusRow(_ item: TaskListItem) -> some View {
        LabeledContent(String(localized: "Status", comment: "The state of a task")) {
            Menu {
                TaskStateMenuItems(model: model, item: item)
            } label: {
                let state = model.definition(of: model.pendingStates[noteId] ?? item.stateName)
                HStack(spacing: 8) {
                    TaskStateBoxView(state: state, size: 18)
                    Text(state.displayTitle)
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private func dateRow(_ title: String, _ value: String?, pick: Pick) -> some View {
        Button {
            picks = pick
        } label: {
            LabeledContent(title, value: value ?? String(localized: "None", comment: "No value"))
                .foregroundStyle(.primary)
        }
    }

    private func priority(_ item: TaskListItem) -> Binding<TaskPriority?> {
        Binding(get: { item.priority }, set: { priority in Task { await model.setPriority(noteId, priority) } })
    }

    private func text(of local: String) -> String {
        TaskDateText.due(date: String(local.prefix(10)), time: String(local.suffix(5)), today: TaskDate.today())
    }

    @ViewBuilder
    private func picker(_ pick: Pick) -> some View {
        switch pick {
        case .due:
            TaskDatePickerSheet(
                title: String(localized: "Due Date", comment: "Task List"), date: item?.dueDate, time: item?.dueTime, isTimeRequired: false
            ) { date, time in Task { await model.setDue(noteId, date: date, time: time) } }
        case .reminder:
            let shorthand = item?.reminder.flatMap(ReminderShorthand.read)
            TaskDatePickerSheet(
                title: String(localized: "Reminder", comment: "Reminder form title"),
                date: shorthand?.startDate, time: shorthand?.startTime, isTimeRequired: true
            ) { date, time in Task { await model.setReminder(noteId, date: date, time: time) } }
        case .completed:
            let local = TaskDate.completedMoment(item?.completedDateText).map { TaskDate.localDateTime($0) }
            TaskDatePickerSheet(
                title: String(localized: "Completed", comment: "Task List group"),
                date: local.map { String($0.prefix(10)) }, time: local.map { String($0.suffix(5)) }, isTimeRequired: true
            ) { date, time in Task { await model.setCompletedDate(noteId, date: date, time: time) } }
        }
    }

    // MARK: Repeat

    /// The first date the rule counts from, for its weekday and its end date.
    private func start(of item: TaskListItem) -> Int {
        let date = item.dueDate ?? item.reminder.flatMap(ReminderShorthand.read)?.startDate ?? TaskDate.today()
        return (ReminderIdentity.parseExistingDate(date) ?? 0) * ReminderIdentity.minutesPerDay
    }

    private func readRule() {
        savedRule = item?.recurrence.flatMap(ReminderRepeat.parse)
        rule = savedRule
    }

    private func save(rule: ReminderRepeat?) {
        savedRule = rule
        Task { await model.setRecurrence(noteId, rule?.ruleText) }
    }
}
