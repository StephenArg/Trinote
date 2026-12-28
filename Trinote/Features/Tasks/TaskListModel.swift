import Foundation
import Observation

/// A Task List (`#viewType=tasks`, Trilium v0.109): the tasks of a collection, and what a tap changes. Reads from the
/// cache, so it opens offline; changes need the server, except adding a task, which waits in the queue.
@Observable
@MainActor
final class TaskListModel {
    /// A task with what its row shows beyond its dates.
    struct Row: Identifiable, Equatable {
        var item: TaskListItem
        let child: CollectionNoteModels.Child
        /// The note's own icon; most tasks have none.
        let iconClass: String?
        var id: String { item.noteId }
    }

    let viewModel: NoteDetailViewModel
    private let appState: AppState

    private(set) var rows: [String: Row] = [:]
    private(set) var groups: [TaskGroup]?
    private(set) var groupBy = TaskGrouping.dueDate
    private(set) var sortBy = TaskSortOrder.dueDate
    private(set) var includeArchived = false
    /// `#due` on the list: every task notifies when it is due.
    private(set) var notifiesWhenDue = false
    private(set) var isCompletedFolded = false
    /// Whether the tasks can be put in order by hand.
    private(set) var canMoveByHand = false
    private(set) var isReadOnly = false
    /// The tasks a change is on its way for.
    private(set) var busy: Set<String> = []
    /// The state a tap just set, shown until the server's answer is read.
    private(set) var pendingStates: [String: String] = [:]

    private var order: [TaskListItem] = []
    private var creationDates: [String: Date] = [:]
    private var hasReadConfig = false

    /// The `viewConfig` attachment of a Task List: Trilium keeps whether Completed is folded there.
    static let configAttachmentTitle = "tasks.json"

    init(viewModel: NoteDetailViewModel, appState: AppState) {
        self.viewModel = viewModel
        self.appState = appState
    }

    var canEdit: Bool { viewModel.isOnline && !isReadOnly }
    var states: [TaskStateDefinition] { appState.taskStates.states }

    /// The states a task can take, and its current one when it is hidden or unknown.
    func statesOffered(current: String) -> [TaskStateDefinition] {
        ReminderMarkOffer.offered(states, current: current)
    }

    func definition(of stateName: String) -> TaskStateDefinition {
        states.first { $0.name == stateName } ?? (stateName == TaskStateCatalog.noneName ? TaskStateCatalog.none : .unknown(stateName))
    }

    // MARK: - Loading

    func load(_ note: NoteItem) async {
        guard let loaded = await viewModel.loadCollection(for: note, embedsHidden: true), !Task.isCancelled else { return }
        let resolver = loaded.resolver
        func label(_ name: String, _ noteId: String) -> String? { resolver.value(of: name, noteId: noteId) }

        includeArchived = loaded.children.includeArchived
        groupBy = TaskGrouping(label: label(TaskGrouping.labelName, note.noteId))
        sortBy = TaskSortOrder(label: label(TaskSortOrder.labelName, note.noteId))
        notifiesWhenDue = label(TaskLabel.due, note.noteId).map { $0.trimmingCharacters(in: .whitespaces).lowercased() != "off" } ?? false
        isReadOnly = !note.isContentWritable || CollectionNoteModels.isTruthyLabel(label("readOnly", note.noteId))
        let treeSort = label("sorted", note.noteId)
        canMoveByHand = sortBy == .manual && !isReadOnly && (treeSort == nil || treeSort == "off")

        var rows: [String: Row] = [:]
        order = loaded.children.children.map { child in
            let id = child.noteId
            let stateName = label(TaskLabel.state, id)?.nilIfEmpty ?? TaskStateCatalog.noneName
            let own = loaded.items[id]?.attributes ?? []
            let item = TaskListItem(
                noteId: id, title: child.title, stateName: stateName,
                isClosed: TaskPlanner.state(named: stateName, in: states).closesTask,
                dueDateText: label(TaskLabel.dueDate, id)?.nilIfEmpty, dueTimeText: label(TaskLabel.dueTime, id)?.nilIfEmpty,
                priority: TaskPriority(label: label(TaskLabel.priority, id)),
                recurrence: label(TaskLabel.recurrence, id)?.nilIfEmpty,
                completedDateText: label(TaskLabel.completedDate, id),
                dateCreated: creationDates[id],
                reminder: TaskPlanner.ownReminder(Self.planLabels(own: own, inherited: []))?.value
            )
            rows[id] = Row(item: item, child: child, iconClass: IconClassResolver.usableIconClass(from: label("iconClass", id)))
            return item
        }
        self.rows = rows
        pendingStates = pendingStates.filter { busy.contains($0.key) }
        regroup()

        if sortBy == .dateCreated { await loadCreationDates() }
        if !hasReadConfig { await loadConfig(note) }
    }

    private func regroup() {
        groups = TaskListOrganizer.groups(order, today: TaskDate.today(), groupBy: groupBy, sortBy: sortBy)
    }

    /// Groups again when the day changes while the list is open.
    func dayChanged() { if groups != nil { regroup() } }

    private func loadCreationDates() async {
        let missing = order.map(\.noteId).filter { creationDates[$0] == nil && !$0.isOfflineLocalNoteId }
        guard !missing.isEmpty, viewModel.isOnline, let client = viewModel.client,
              let dates = try? await client.noteCreationDates(missing), !dates.isEmpty
        else { return }
        creationDates.merge(dates) { _, new in new }
        order = order.map { item in
            var item = item
            item.dateCreated = creationDates[item.noteId]
            return item
        }
        regroup()
    }

    // MARK: - The Completed section

    private var configKey: String { "taskList.completedFolded.\(viewModel.serverProfileId ?? "").\(viewModel.noteId)" }

    private func loadConfig(_ note: NoteItem) async {
        isCompletedFolded = UserDefaults.standard.bool(forKey: configKey)
        guard let data = await viewModel.loadViewConfigData(for: note, title: Self.configAttachmentTitle) else { return }
        hasReadConfig = true
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        isCompletedFolded = object?["completedCollapsed"] as? Bool ?? false
        UserDefaults.standard.set(isCompletedFolded, forKey: configKey)
    }

    /// Kept in the list's attachment, as in Trilium; only on this device while offline or read-only.
    func setCompletedFolded(_ folded: Bool) async {
        isCompletedFolded = folded
        UserDefaults.standard.set(folded, forKey: configKey)
        guard canEdit else { return }
        await viewModel.saveViewConfig(title: Self.configAttachmentTitle) { $0["completedCollapsed"] = folded }
        hasReadConfig = true
    }

    // MARK: - Changing a task

    /// What a tap on the checkbox does: done, or open again.
    func toggle(_ item: TaskListItem) async {
        let isCompleted = TaskPlanner.state(named: item.stateName, in: states).isCompleted
        await setState(item, to: isCompleted ? TaskStateCatalog.noneName : TaskStateCatalog.doneName)
    }

    func setState(_ item: TaskListItem, to name: String) async {
        pendingStates[item.noteId] = name
        let states = self.states
        var undo: (changes: [TaskPlanChange], labels: [TaskPlanLabel], next: TaskPlanner.NextDate)?
        let isChanged = await change(item.noteId) { labels in
            let plan = TaskPlanner.plan(
                labels: labels, from: TaskPlanner.state(named: TaskPlanner.currentStateName(labels), in: states),
                to: TaskPlanner.state(named: name, in: states)
            )
            if let next = plan.next { undo = (plan.changes, labels, next) }
            return plan.changes
        }
        guard isChanged, let undo else { return }
        let next = TaskDateText.due(date: undo.next.date, time: undo.next.time, today: TaskDate.today())
        UndoNoticeCenter.shared.show(
            title: item.title,
            message: String(localized: "Next: \(next)", comment: "A repeating task moved to its next date; the date")
        ) { [self] in
            await change(item.noteId) { labels in
                TaskPlanner.undoing(
                    undo.changes, labels: undo.labels,
                    currentReminderIds: Set(labels.filter { $0.isOwned && $0.name == TaskLabel.reminder }.map(\.attributeId))
                )
            }
        }
    }

    /// Nil values clear the due date or its time.
    func setDue(_ noteId: String, date: String?, time: String?) async {
        await change(noteId) { labels in
            [
                date.map { TaskPlanChange(name: TaskLabel.dueDate, value: $0) } ?? TaskPlanner.clearing(TaskLabel.dueDate, in: labels),
                date == nil ? TaskPlanner.clearing(TaskLabel.dueTime, in: labels)
                    : time.map { TaskPlanChange(name: TaskLabel.dueTime, value: $0) } ?? TaskPlanner.clearing(TaskLabel.dueTime, in: labels),
            ]
        }
    }

    func setPriority(_ noteId: String, _ priority: TaskPriority?) async {
        await change(noteId) { labels in
            [priority.map { TaskPlanChange(name: TaskLabel.priority, value: $0.rawValue) } ?? TaskPlanner.clearing(TaskLabel.priority, in: labels)]
        }
    }

    func setRecurrence(_ noteId: String, _ rule: String?) async {
        await change(noteId) { labels in
            [rule.map { TaskPlanChange(name: TaskLabel.recurrence, value: $0) } ?? TaskPlanner.clearing(TaskLabel.recurrence, in: labels)]
        }
    }

    func setCompletedDate(_ noteId: String, date: String?, time: String?) async {
        let moment = date.flatMap { TaskDate.completedMoment([$0, time ?? "00:00"].joined(separator: "T")) }
        await change(noteId) { labels in
            [
                moment.map { TaskPlanChange(name: TaskLabel.completedDate, value: TaskDate.completedDate($0)) }
                    ?? TaskPlanner.clearing(TaskLabel.completedDate, in: labels),
            ]
        }
    }

    /// Moves the task's own reminder, keeping the rest of what it says; adds one, or removes it without a date.
    func setReminder(_ noteId: String, date: String?, time: String?) async {
        await change(noteId) { labels in
            let own = TaskPlanner.ownReminder(labels)
            guard let date, let time else {
                return own.map { [TaskPlanChange(name: TaskLabel.reminder, value: nil, attributeId: $0.attributeId)] } ?? []
            }
            let value = own.flatMap { ReminderShorthand.moving($0.value, toDate: date, time: time) } ?? "\(date) \(time)"
            // Without an id the value would go to another `#reminder` the task owns.
            if own == nil, labels.contains(where: { $0.isOwned && $0.name == TaskLabel.reminder }) {
                Task { await self.addReminder(noteId, value) }
                return []
            }
            return [TaskPlanChange(name: TaskLabel.reminder, value: value, attributeId: own?.attributeId)]
        }
    }

    private func addReminder(_ noteId: String, _ value: String) async {
        guard let client = viewModel.client else { return }
        do {
            _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                noteId: noteId, attributeId: nil, type: "label", name: TaskLabel.reminder, value: value, isInheritable: false
            ))
            await viewModel.applyNoteAfterLabelWrite(try await client.getNote(noteId))
            if let note = viewModel.note { await load(note) }
        } catch {
            viewModel.showOffline(APIError.from(error).localizedDescription)
        }
    }

    /// Writes the labels `plan` works out from the task's current ones, read from the server first: another device may
    /// have moved a repeating task meanwhile.
    @discardableResult
    func change(_ noteId: String, _ plan: ([TaskPlanLabel]) -> [TaskPlanChange]) async -> Bool {
        busy.insert(noteId)
        defer {
            busy.remove(noteId)
            pendingStates[noteId] = nil
        }
        guard canEdit, let client = viewModel.client else {
            viewModel.showOffline(String(localized: "Connect to the server to change this task.", comment: "Task List: a change while offline"))
            return false
        }
        do {
            let fresh = try await client.getNote(noteId)
            let labels = Self.planLabels(
                own: fresh.attributes.map(AttributeItem.init), inherited: fresh.inheritedAttributes.map(AttributeItem.init)
            )
            let changes = plan(labels)
            guard !changes.isEmpty else { return true }
            try await client.changeNoteAttributes(noteId: noteId, changes.map { .label($0.name, $0.value, attributeId: $0.attributeId) })
            await viewModel.applyNoteAfterLabelWrite(try await client.getNote(noteId))
            if let note = viewModel.note { await load(note) }
            return true
        } catch {
            viewModel.saveError = APIError.from(error).localizedDescription
            viewModel.showSaveError = true
            return false
        }
    }

    static func planLabels(own: [AttributeItem], inherited: [AttributeItem]) -> [TaskPlanLabel] {
        func labels(_ attributes: [AttributeItem], isOwned: Bool) -> [TaskPlanLabel] {
            attributes.filter { $0.type == .label && TaskLabel.planned.contains($0.name) }.map {
                TaskPlanLabel(attributeId: $0.attributeId, name: $0.name, value: $0.value, position: $0.position, isOwned: isOwned, isInheritable: $0.isInheritable)
            }
        }
        return labels(own, isOwned: true).sorted { ($0.position, $0.attributeId) < ($1.position, $1.attributeId) }
            + labels(inherited, isOwned: false)
    }

    // MARK: - The list

    func addTask(_ draft: TaskDraft) async -> Bool {
        guard await viewModel.createTask(draft) else { return false }
        if let note = viewModel.note { await load(note) }
        return true
    }

    /// Puts a task before or after its neighbour in the group.
    func move(_ noteId: String, by step: Int) async {
        guard let group = groups?.first(where: { $0.tasks.contains { $0.noteId == noteId } }),
              let index = group.tasks.firstIndex(where: { $0.noteId == noteId }), group.tasks.indices.contains(index + step)
        else { return }
        let neighbour = group.tasks[index + step].noteId
        var ids = order.map(\.noteId)
        ids.removeAll { $0 == noteId }
        guard let target = ids.firstIndex(of: neighbour) else { return }
        ids.insert(noteId, at: step < 0 ? target : target + 1)
        if await viewModel.placeChild(noteId, inOrder: ids), let note = viewModel.note { await load(note) }
    }

    func setArchived(_ noteIds: [String], _ isArchived: Bool) async {
        for noteId in noteIds {
            let isChanged = isArchived
                ? await viewModel.setNoteLabel(noteId: noteId, name: "archived", value: "")
                : await viewModel.removeNoteLabel(noteId: noteId, name: "archived")
            guard isChanged else { break }
        }
        if let note = viewModel.note { await load(note) }
    }

    func delete(_ noteIds: [String]) async {
        let branches = viewModel.childBranchIds(noteIds)
        _ = await viewModel.deleteKanbanCards(noteIds.map { (noteId: $0, branchId: branches[$0] ?? "") })
        await viewModel.loadChildNotes()
        if let note = viewModel.note { await load(note) }
    }

    /// An option of the list itself, held by a label; `nil` goes back to the default.
    func setOption(_ name: String, _ value: String?) async {
        guard let note = viewModel.note else { return }
        if let value {
            await viewModel.setNoteLabel(noteId: note.noteId, name: name, value: value)
        } else {
            await viewModel.removeNoteLabel(noteId: note.noteId, name: name)
        }
        if let note = viewModel.note { await load(note) }
    }

    func setNotifiesWhenDue(_ notifies: Bool) async {
        guard let note = viewModel.note, let client = viewModel.client, canEdit else { return }
        do {
            let own = try await client.getNote(note.noteId).attributes.first { $0.type == "label" && $0.name == TaskLabel.due }
            // The label has to reach the tasks. Off is a value of its own only where another note turns them on.
            if notifies {
                if let own, !own.isInheritable {
                    try await client.deleteAttribute(noteId: note.noteId, attributeId: own.attributeId)
                }
                _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                    noteId: note.noteId, attributeId: own?.isInheritable == true ? own?.attributeId : nil, type: "label", name: TaskLabel.due, value: "", isInheritable: true
                ))
            } else if let own {
                try await client.deleteAttribute(noteId: note.noteId, attributeId: own.attributeId)
            }
            let fresh = try await client.getNote(note.noteId)
            if !notifies, fresh.inheritedAttributes.contains(where: { $0.type == "label" && $0.name == TaskLabel.due }) {
                _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                    noteId: note.noteId, attributeId: nil, type: "label", name: TaskLabel.due, value: "off", isInheritable: true
                ))
            }
            await viewModel.applyNoteAfterLabelWrite(try await client.getNote(note.noteId))
            if let note = viewModel.note { await load(note) }
        } catch {
            viewModel.saveError = APIError.from(error).localizedDescription
            viewModel.showSaveError = true
        }
    }
}

/// What the add bar collects for a new task.
struct TaskDraft: Equatable {
    var title = ""
    /// `YYYY-MM-DD` and `HH:mm`.
    var dueDate: String?
    var dueTime: String?
    var priority: TaskPriority?
    /// `YYYY-MM-DD HH:mm`.
    var reminder: String?

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// In the order Trilium's add bar writes them.
    var attributes: [NoteCreationAttribute] {
        var labels: [(String, String)] = []
        if let dueDate {
            labels.append((TaskLabel.dueDate, dueDate))
            if let dueTime { labels.append((TaskLabel.dueTime, dueTime)) }
        }
        if let priority { labels.append((TaskLabel.priority, priority.rawValue)) }
        if let reminder { labels.append((TaskLabel.reminder, reminder)) }
        return labels.map { NoteCreationAttribute(type: "label", name: $0.0, value: $0.1, applyAfterTemplate: true) }
    }
}

extension NoteDetailViewModel {
    func showOffline(_ message: String) {
        saveError = message
        showSaveError = true
    }

    /// A text note under this list with the draft's labels; made on the device and sent right away when online.
    func createTask(_ draft: TaskDraft) async -> Bool {
        guard let profileId = serverProfileId else { return false }
        do {
            _ = try persistence.createOfflineChildNote(
                parentNoteId: noteId, title: draft.trimmedTitle, noteType: "text", mime: "text/html", initialContent: "",
                serverProfileId: profileId, initialAttributes: draft.attributes
            )
            await loadChildNotes()
            if isOnline, client != nil {
                await appState.flushPendingLocalChangesIfPossible()
                await loadChildNotes()
            } else {
                appState.backgroundSyncPendingChanges()
            }
            return true
        } catch {
            showOffline(APIError.from(error).localizedDescription)
            return false
        }
    }

    /// The branch of each child under this note.
    func childBranchIds(_ noteIds: [String]) -> [String: String] {
        guard let profileId = serverProfileId else { return [:] }
        let branches = (try? persistence.fetchCachedChildBranchesByParent(parentNoteIds: [noteId], serverProfileId: profileId))?[noteId] ?? []
        let wanted = Set(noteIds)
        return Dictionary(branches.filter { wanted.contains($0.noteId) }.map { ($0.noteId, $0.branchId) }) { first, _ in first }
    }

    /// Moves a child to its place in `noteIds`, this note's children in their new order.
    func placeChild(_ childId: String, inOrder noteIds: [String]) async -> Bool {
        let branches = childBranchIds(noteIds)
        guard let branchId = branches[childId] else { return false }
        guard await reorderKanbanCard(branchId: branchId, orderedSiblingBranchIds: noteIds.compactMap { branches[$0] }) else { return false }
        // The new positions: the cache would keep the old order until the next sync.
        await fetchDirectChildrenFromServer()
        return true
    }

    /// Changes a view's saved configuration (a `viewConfig` attachment), keeping what it doesn't know.
    @discardableResult
    func saveViewConfig(title: String, _ change: (inout [String: Any]) -> Void) async -> Bool {
        guard let client, isOnline else { return false }
        do {
            let existing = try await client.getNoteAttachments(noteId).first { $0.title == title && $0.role == "viewConfig" }
            var config: [String: Any] = [:]
            if let existing {
                let data = try await client.getAttachmentContent(existing.attachmentId)
                config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
            change(&config)
            let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
            if let existing {
                try await client.uploadAttachmentContent(existing.attachmentId, data: data, contentType: "application/json")
            } else {
                _ = try await client.createAttachment(CreateAttachmentRequest(
                    ownerId: noteId, role: "viewConfig", mime: "application/json", title: title,
                    content: String(decoding: data, as: UTF8.self), position: 0
                ))
            }
            return true
        } catch {
            Log.api.warning("Saving \(title) failed: \(error)")
            return false
        }
    }
}
