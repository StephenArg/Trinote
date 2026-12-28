import Foundation

/// The priority of a task (`#taskPriority`).
enum TaskPriority: String, CaseIterable, Codable, Hashable, Sendable {
    case low, medium, high

    init?(label: String?) {
        guard let label, let priority = TaskPriority(rawValue: label) else { return nil }
        self = priority
    }

    /// 0 for high, up to 3 for none.
    static func rank(_ priority: TaskPriority?) -> Int {
        switch priority {
        case .high: 0
        case .medium: 1
        case .low: 2
        case nil: 3
        }
    }

    /// The shapes tell the priorities apart without color, as Trilium's do.
    var systemImage: String {
        switch self {
        case .low: "arrowtriangle.down.fill"
        case .medium: "minus"
        case .high: "arrowtriangle.up.fill"
        }
    }
}

/// `#tasks:groupBy`: how a Task List groups its open tasks.
enum TaskGrouping: String, CaseIterable, Hashable, Sendable {
    case dueDate, priority, none

    static let labelName = "tasks:groupBy"

    init(label: String?) { self = label.flatMap(TaskGrouping.init(rawValue:)) ?? .dueDate }

    var groups: [TaskGroupID] {
        switch self {
        case .dueDate: [.overdue, .today, .tomorrow, .upcoming, .undated, .completed]
        case .priority: [.high, .medium, .low, .noPriority, .completed]
        case .none: [.open, .completed]
        }
    }
}

/// `#tasks:sortBy`: the order of the open tasks in each group.
enum TaskSortOrder: String, CaseIterable, Hashable, Sendable {
    case dueDate, priority, title, dateCreated, manual

    static let labelName = "tasks:sortBy"

    init(label: String?) { self = label.flatMap(TaskSortOrder.init(rawValue:)) ?? .dueDate }
}

/// Raw values are Trilium's group names.
enum TaskGroupID: String, Hashable, Sendable {
    case overdue, today, tomorrow, upcoming, undated
    case high, medium, low, noPriority = "no-priority"
    case open, completed
}

/// One task of a Task List, as its labels describe it.
struct TaskListItem: Identifiable, Equatable, Sendable {
    let noteId: String
    var title: String
    /// `#taskState`, `none` without one.
    var stateName: String
    /// Whether the state closes the task: a completed one, or Cancelled.
    var isClosed: Bool
    /// `#dueDate` as written, also when it is no date.
    var dueDateText: String?
    var dueTimeText: String?
    var priority: TaskPriority?
    var recurrence: String?
    var completedDateText: String?
    var dateCreated: Date?
    /// The task's own `#reminder` shorthand, as written.
    var reminder: String?

    var id: String { noteId }

    /// `YYYY-MM-DD`; nil without a due date, and for one that isn't a date.
    var dueDate: String? { TaskDate.due(date: dueDateText, time: nil).date }
    var dueTime: String? { TaskDate.due(date: dueDateText, time: dueTimeText).time }

    /// Whether the due date has passed at `now` (`YYYY-MM-DDTHH:mm`): one without a time is due until the end of its day.
    func isOverdue(now: String) -> Bool {
        guard let dueDate else { return false }
        return dueTime.map { "\(dueDate)T\($0)" < now } ?? (dueDate < now.prefix(10))
    }
}

struct TaskGroup: Identifiable, Equatable, Sendable {
    let id: TaskGroupID
    var tasks: [TaskListItem]
}

/// Groups and sorts the tasks of a list as Trilium does (`grouping.ts`, v0.109).
enum TaskListOrganizer {
    static func groups(
        _ tasks: [TaskListItem], today: String, groupBy: TaskGrouping, sortBy: TaskSortOrder, timeZone: TimeZone = .current
    ) -> [TaskGroup] {
        let tomorrow = ReminderIdentity.parseExistingDate(today).map { ReminderIdentity.formatLocalDate($0 + 1) } ?? today
        let byGroup = Dictionary(grouping: tasks) { task in
            task.isClosed ? .completed : openGroup(of: task, groupBy: groupBy, today: today, tomorrow: tomorrow)
        }
        return groupBy.groups.compactMap { id in
            guard let members = byGroup[id], !members.isEmpty else { return nil }
            return TaskGroup(id: id, tasks: id == .completed ? sortedByCompletion(members, timeZone: timeZone) : sorted(members, by: sortBy))
        }
    }

    private static func openGroup(of task: TaskListItem, groupBy: TaskGrouping, today: String, tomorrow: String) -> TaskGroupID {
        switch groupBy {
        case .none:
            return .open
        case .priority:
            switch task.priority {
            case .high: return .high
            case .medium: return .medium
            case .low: return .low
            case nil: return .noPriority
            }
        case .dueDate:
            guard let dueDate = task.dueDate else { return .undated }
            if dueDate < today { return .overdue }
            if dueDate == today { return .today }
            return dueDate == tomorrow ? .tomorrow : .upcoming
        }
    }

    /// An undated task sorts after the dated ones, and an untimed one after the timed ones of its day: `~` comes after
    /// every digit.
    private static func sorted(_ tasks: [TaskListItem], by order: TaskSortOrder) -> [TaskListItem] {
        switch order {
        case .manual:
            return tasks
        case .title:
            return stableSort(tasks) {
                $0.title.compare($1.title, options: [.numeric, .caseInsensitive, .diacriticInsensitive], locale: .current) == .orderedAscending
            }
        case .dateCreated:
            // One just added has no date yet and counts as the newest.
            return stableSort(tasks) { ($0.dateCreated ?? .distantFuture) > ($1.dateCreated ?? .distantFuture) }
        case .priority:
            return stableSort(tasks) { priorityKey($0) < priorityKey($1) }
        case .dueDate:
            return stableSort(tasks) { dueKey($0) < dueKey($1) }
        }
    }

    private static func dueKey(_ task: TaskListItem) -> String {
        "\(task.dueDate ?? "~") \(TaskPriority.rank(task.priority)) \(task.dueTimeText?.nilIfEmpty ?? "~")"
    }

    private static func priorityKey(_ task: TaskListItem) -> String {
        "\(TaskPriority.rank(task.priority)) \(task.dueDate ?? "~") \(task.dueTimeText?.nilIfEmpty ?? "~")"
    }

    /// The latest first, then the ones without a date.
    private static func sortedByCompletion(_ tasks: [TaskListItem], timeZone: TimeZone) -> [TaskListItem] {
        let moments = Dictionary(tasks.map { ($0.noteId, TaskDate.completedMoment($0.completedDateText, timeZone: timeZone) ?? .distantPast) }) { first, _ in first }
        return stableSort(tasks) { (moments[$0.noteId] ?? .distantPast) > (moments[$1.noteId] ?? .distantPast) }
    }

    private static func stableSort(_ tasks: [TaskListItem], by precedes: (TaskListItem, TaskListItem) -> Bool) -> [TaskListItem] {
        tasks.enumerated()
            .sorted { precedes($0.element, $1.element) || (!precedes($1.element, $0.element) && $0.offset < $1.offset) }
            .map(\.element)
    }
}
