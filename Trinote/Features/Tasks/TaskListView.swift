import SwiftUI

/// A collection's Task List view (`#viewType=tasks`, Trilium v0.109), drawn natively in the note's scroll view: the open
/// tasks grouped and sorted as the list's labels say, then the completed ones, and a bar that adds a task.
struct TaskListView: View {
    let viewModel: NoteDetailViewModel
    let note: NoteItem
    let onOpenNote: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: TaskListModel
    @State private var details: TaskDetailsTarget?
    @State private var toDelete: [String] = []
    @State private var confirmsDelete = false
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?

    init(viewModel: NoteDetailViewModel, note: NoteItem, appState: AppState, onOpenNote: @escaping (String) -> Void) {
        self.viewModel = viewModel
        self.note = note
        self.onOpenNote = onOpenNote
        _model = State(initialValue: TaskListModel(viewModel: viewModel, appState: appState))
    }

    /// Changes whenever the tasks must be read again.
    private var loadKey: String {
        "\(note.noteId)|\(viewModel.childrenRevision)|\(appState.protectedSessionActive)|\(appState.taskStates.revision)|\(viewModel.isOnline)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let groups = model.groups {
                if groups.isEmpty {
                    ContentUnavailableView(
                        String(localized: "No Tasks", comment: "Empty Task List"), systemImage: "checklist"
                    )
                    .padding(.vertical, 24)
                }
                ForEach(groups) { group in
                    section(group, isTitled: groups.count > 1 || group.id == .completed)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            }
            if !model.isReadOnly {
                TaskAddBar { await model.addTask($0) }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 24)
        .task(id: loadKey) { await model.load(viewModel.note ?? note) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.dayChanged() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in model.dayChanged() }
        .sheet(item: $details) { target in
            TaskDetailsSheet(model: model, noteId: target.id, onOpenNote: onOpenNote)
        }
        .confirmationDialog(deleteTitle, isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(String(localized: "Delete", comment: "Delete"), role: .destructive) {
                let noteIds = toDelete
                Task { await model.delete(noteIds) }
            }
        }
        .protectedDeleteUnlockPrompt($protectedDeleteRequest)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            CollectionViewMenu(viewModel: viewModel, view: .tasks)
                .disabled(!viewModel.isOnline || !note.isContentWritable)
            Spacer(minLength: 0)
            Menu {
                Picker(String(localized: "Group By", comment: "Task List: how the tasks are grouped"), selection: grouping) {
                    Text(String(localized: "Due Date", comment: "Task List")).tag(TaskGrouping.dueDate)
                    Text(String(localized: "Priority", comment: "Task priority")).tag(TaskGrouping.priority)
                    Text(String(localized: "None", comment: "No value")).tag(TaskGrouping.none)
                }
                .pickerStyle(.menu)
                Picker(String(localized: "Sort By", comment: "Task List: the order of the tasks"), selection: sortOrder) {
                    Text(String(localized: "Due Date", comment: "Task List")).tag(TaskSortOrder.dueDate)
                    Text(String(localized: "Priority", comment: "Task priority")).tag(TaskSortOrder.priority)
                    Text(String(localized: "Title", comment: "Note title")).tag(TaskSortOrder.title)
                    Text(String(localized: "Date Created", comment: "Task List: sort order")).tag(TaskSortOrder.dateCreated)
                    Text(String(localized: "Manual", comment: "Task List: sort order set by hand")).tag(TaskSortOrder.manual)
                }
                .pickerStyle(.menu)
                Divider()
                if appState.serverIsV0109 {
                    Toggle(String(localized: "Notify When Tasks Are Due", comment: "Task List option"), isOn: notifies)
                }
                Toggle(String(localized: "Show Archived", comment: "Kanban show archived columns and notes"), isOn: showsArchived)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline)
                    .padding(8)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .disabled(!model.canEdit)
            .accessibilityLabel(String(localized: "Task List Options", comment: "Task List: menu button"))
        }
        .padding(.vertical, 8)
    }

    private var grouping: Binding<TaskGrouping> {
        Binding(get: { model.groupBy }, set: { value in
            Task { await model.setOption(TaskGrouping.labelName, value == .dueDate ? nil : value.rawValue) }
        })
    }

    private var sortOrder: Binding<TaskSortOrder> {
        Binding(get: { model.sortBy }, set: { value in
            Task { await model.setOption(TaskSortOrder.labelName, value == .dueDate ? nil : value.rawValue) }
        })
    }

    private var showsArchived: Binding<Bool> {
        Binding(get: { model.includeArchived }, set: { value in Task { await model.setOption("includeArchived", value ? "" : nil) } })
    }

    private var notifies: Binding<Bool> {
        Binding(get: { model.notifiesWhenDue }, set: { value in Task { await model.setNotifiesWhenDue(value) } })
    }

    // MARK: Groups

    private func section(_ group: TaskGroup, isTitled: Bool) -> some View {
        let isFolded = group.id == .completed && model.isCompletedFolded
        return VStack(alignment: .leading, spacing: 8) {
            if isTitled {
                HStack(spacing: 6) {
                    if group.id == .completed {
                        Button {
                            Task { await model.setCompletedFolded(!isFolded) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                                Text(Self.title(of: group.id))
                                Text(verbatim: "\(group.tasks.count)")
                                    .fontWeight(.regular)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                        if model.canEdit { completedMenu(group.tasks) }
                    } else {
                        Text(Self.title(of: group.id))
                            .foregroundStyle(group.id == .overdue ? Color.red : Color.secondary)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            }
            if !isFolded {
                VStack(spacing: 0) {
                    ForEach(Array(group.tasks.enumerated()), id: \.element.id) { index, task in
                        if index > 0 { Divider().padding(.leading, 48) }
                        if let row = model.rows[task.noteId] {
                            TaskRowView(
                                model: model, row: row, now: TaskDate.localDateTime(),
                                onOpen: { onOpenNote(task.noteId) },
                                onEdit: { details = TaskDetailsTarget(id: task.noteId) }
                            )
                            .contextMenu { taskMenu(row, group: group, index: index) }
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .animation(.snappy(duration: 0.2), value: isFolded)
    }

    static func title(of group: TaskGroupID) -> String {
        switch group {
        case .overdue: String(localized: "Overdue", comment: "Task List group")
        case .today: String(localized: "Today", comment: "Due date of a task")
        case .tomorrow: String(localized: "Tomorrow", comment: "Due date of a task")
        case .upcoming: String(localized: "Upcoming", comment: "Task List group")
        case .undated: String(localized: "No Due Date", comment: "Task List group")
        case .high: String(localized: "High Priority", comment: "Task List group")
        case .medium: String(localized: "Medium Priority", comment: "Task List group")
        case .low: String(localized: "Low Priority", comment: "Task List group")
        case .noPriority: String(localized: "No Priority", comment: "Task List group")
        case .open: String(localized: "Open Tasks", comment: "Task List group: the tasks not done yet")
        case .completed: String(localized: "Completed", comment: "Task List group")
        }
    }

    private func completedMenu(_ tasks: [TaskListItem]) -> some View {
        Menu {
            let toArchive = tasks.map(\.noteId).filter { model.rows[$0]?.child.isArchived != true }
            Button(String(localized: "Archive Completed Tasks", comment: "Task List"), systemImage: "archivebox") {
                Task { await model.setArchived(toArchive, true) }
            }
            .disabled(toArchive.isEmpty)
            Button(String(localized: "Delete Completed Tasks…", comment: "Task List"), systemImage: "trash", role: .destructive) {
                requestDelete(tasks.map(\.noteId))
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 32, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "Completed Tasks", comment: "Task List: menu button"))
    }

    // MARK: One task

    @ViewBuilder
    private func taskMenu(_ row: TaskListModel.Row, group: TaskGroup, index: Int) -> some View {
        let id = row.id
        Button(String(localized: "Open Note", comment: "Open a note"), systemImage: "doc.text") { onOpenNote(id) }
        if model.canEdit {
            Button(String(localized: "Edit Task…", comment: "Task List: open the task's details"), systemImage: "pencil") {
                details = TaskDetailsTarget(id: id)
            }
            Menu(String(localized: "Status", comment: "The state of a task")) {
                TaskStateMenuItems(model: model, item: row.item)
            }
            Menu(String(localized: "Priority", comment: "Task priority")) {
                TaskPriorityMenuItems(current: row.item.priority) { priority in Task { await model.setPriority(id, priority) } }
            }
            if model.canMoveByHand, group.id != .completed {
                Divider()
                Button(String(localized: "Move Up", comment: "Kanban move card up"), systemImage: "arrow.up") {
                    Task { await model.move(id, by: -1) }
                }
                .disabled(index == 0)
                Button(String(localized: "Move Down", comment: "Kanban move card down"), systemImage: "arrow.down") {
                    Task { await model.move(id, by: 1) }
                }
                .disabled(index == group.tasks.count - 1)
            }
            Divider()
            Button(
                NoteArchiving.menuTitle(isArchived: row.child.isArchived),
                systemImage: NoteArchiving.menuSystemImage(isArchived: row.child.isArchived)
            ) {
                Task { await model.setArchived([id], !row.child.isArchived) }
            }
            Button(String(localized: "Delete…", comment: "Delete a note after asking"), systemImage: "trash", role: .destructive) {
                requestDelete([id])
            }
        }
    }

    private var deleteTitle: String {
        if toDelete.count == 1, let title = model.rows[toDelete[0]]?.item.title {
            return String(format: String(localized: "Delete “%@”?", comment: "Confirm deleting a note; %@ is its title"), title)
        }
        return String(localized: "Delete \(toDelete.count) tasks?", comment: "Task List: confirm deleting all completed tasks")
    }

    private func requestDelete(_ noteIds: [String]) {
        ProtectedDeleteGuard.requestDelete(noteIds: noteIds, appState: appState, request: $protectedDeleteRequest) {
            toDelete = noteIds
            confirmsDelete = true
        }
    }
}

struct TaskDetailsTarget: Identifiable { let id: String }

/// The states a task can take, the current one ticked.
struct TaskStateMenuItems: View {
    let model: TaskListModel
    let item: TaskListItem

    var body: some View {
        ForEach(model.statesOffered(current: item.stateName)) { state in
            Button {
                Task { await model.setState(item, to: state.name) }
            } label: {
                Text(verbatim: state.name == item.stateName ? "\(state.displayTitle) \u{2713}" : state.displayTitle)
            }
        }
    }
}

struct TaskPriorityMenuItems: View {
    let current: TaskPriority?
    let onPick: (TaskPriority?) -> Void

    var body: some View {
        ForEach([nil, .low, .medium, .high] as [TaskPriority?], id: \.self) { priority in
            Button {
                onPick(priority)
            } label: {
                Text(verbatim: priority == current ? "\(Self.title(priority)) \u{2713}" : Self.title(priority))
            }
        }
    }

    static func title(_ priority: TaskPriority?) -> String {
        switch priority {
        case nil: String(localized: "None", comment: "No value")
        case .low: String(localized: "Low", comment: "Priority")
        case .medium: String(localized: "Medium", comment: "Priority")
        case .high: String(localized: "High", comment: "Priority")
        }
    }
}

/// One task: its checkbox (a tap completes or reopens it, holding it offers the states), its title, and its dates.
struct TaskRowView: View {
    let model: TaskListModel
    let row: TaskListModel.Row
    /// `YYYY-MM-DDTHH:mm`.
    let now: String
    let onOpen: () -> Void
    let onEdit: () -> Void

    private var item: TaskListItem { row.item }
    private var stateName: String { model.pendingStates[item.noteId] ?? item.stateName }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Menu {
                TaskStateMenuItems(model: model, item: item)
            } label: {
                TaskStateBoxView(state: model.definition(of: stateName), size: 22)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            } primaryAction: {
                Task { await model.toggle(item) }
            }
            .buttonStyle(.plain)
            .disabled(!model.canEdit || model.busy.contains(item.noteId))
            .accessibilityLabel(item.title)
            .accessibilityValue(model.definition(of: stateName).displayTitle)

            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let iconClass = row.iconClass {
                            NoteIconView(iconClass: iconClass, fallbackNoteType: row.child.type, size: .compact, foregroundStyle: .secondary)
                        }
                        Text(item.title)
                            .foregroundStyle(titleColor)
                            .strikethrough(item.isClosed, color: .secondary)
                            .multilineTextAlignment(.leading)
                    }
                    if hasDetails { detailLine }
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let priority = item.priority, !item.isClosed {
                Image(systemName: priority.systemImage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Self.color(of: priority))
                    .frame(height: 32)
                    .accessibilityLabel(TaskListView.title(of: priority == .high ? .high : priority == .medium ? .medium : .low))
            }
            Button(action: onEdit) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Task Details", comment: "Task List: a task's dates, state and priority"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .opacity(row.child.isArchived ? 0.5 : 1)
    }

    private var titleColor: Color {
        if item.isClosed { return .secondary }
        return TriliumNoteColorMapper.swiftUIColor(for: row.child.colorLabel) ?? .primary
    }

    private var hasDetails: Bool {
        item.dueDateText != nil || item.reminder != nil || (item.isClosed && completedText != nil) || (item.recurrence != nil && !item.isClosed)
    }

    private var completedText: String? {
        guard let moment = TaskDate.completedMoment(item.completedDateText) else { return nil }
        let local = TaskDate.localDateTime(moment)
        return TaskDateText.due(date: String(local.prefix(10)), time: String(local.suffix(5)), today: String(now.prefix(10)))
    }

    private var detailLine: some View {
        HStack(spacing: 10) {
            if item.isClosed, let completedText {
                Label(completedText, systemImage: "checkmark")
            } else if let text = item.dueDateText {
                let isOverdue = !item.isClosed && item.isOverdue(now: now)
                Label(
                    item.dueDate.map { TaskDateText.due(date: $0, time: item.dueTime, today: String(now.prefix(10))) } ?? text,
                    systemImage: "calendar"
                )
                .foregroundStyle(isOverdue ? Color.red : Color.secondary)
            }
            if !item.isClosed, item.recurrence.flatMap(ReminderRepeat.parse) != nil {
                Image(systemName: "repeat")
                    .accessibilityLabel(String(localized: "Repeats", comment: "A repeating task"))
            }
            if let reminder = item.reminder.flatMap(ReminderShorthand.read) {
                Label(
                    TaskDateText.due(date: reminder.startDate, time: reminder.startTime, today: String(now.prefix(10))),
                    systemImage: "bell"
                )
            }
        }
        .labelStyle(TaskChipLabelStyle())
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    static func color(of priority: TaskPriority) -> Color {
        switch priority {
        case .low: Color(red: 0.30, green: 0.49, blue: 0.90)
        case .medium: Color(red: 0.90, green: 0.64, blue: 0.24)
        case .high: .red
        }
    }
}

private struct TaskChipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
