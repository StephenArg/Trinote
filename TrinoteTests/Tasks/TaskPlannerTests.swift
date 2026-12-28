import XCTest
@testable import Trinote

/// `tasks-trilium-0.109.json` and `recurrence-trilium-0.109.json` hold what Trilium v0.109's own code answers.
final class TaskPlannerTests: XCTestCase {
    private func fixture<T>(_ name: String, as type: T.Type) throws -> T {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? T)
    }

    /// 2026-12-25 14:30 UTC, the fixture's current time.
    private let now = Date(timeIntervalSince1970: 1_798_209_000)
    private let utc = TimeZone(identifier: "UTC")!

    func testPlansMatchTrilium() throws {
        let plans = try XCTUnwrap(try fixture("tasks-trilium-0.109", as: [String: Any].self)["plans"] as? [[String: Any]])
        XCTAssertEqual(TaskDate.localDateTime(now, timeZone: utc), "2026-12-25T14:30")
        XCTAssertEqual(plans.count, 700)
        var failures = 0
        for (index, item) in plans.enumerated() {
            let labels = try XCTUnwrap(item["labels"] as? [[Any]]).map {
                TaskPlanLabel(
                    attributeId: $0[0] as! String, name: $0[1] as! String, value: $0[2] as! String,
                    position: $0[3] as! Int, isOwned: ($0[4] as! Int) == 1
                )
            }
            func state(_ key: String) -> TaskPlanner.State {
                let pair = item[key] as! [Any]
                return TaskPlanner.State(name: pair[0] as! String, isCompleted: pair[1] as! Bool)
            }
            let round = (item["round"] as? [String]).map { TaskPlanner.Round(occurrence: $0[0], day: $0[1]) }
            let plan = TaskPlanner.plan(labels: labels, from: state("from"), to: state("to"), round: round, now: now, timeZone: utc)
            let expected = (item["changes"] as! [[Any]]).map { change -> TaskPlanChange in
                let value = change[1] as? String
                return TaskPlanChange(
                    name: change[0] as! String, value: value == "COMPLETED" ? "2026-12-25T14:30:00+00:00" : value,
                    attributeId: change[2] as? String
                )
            }
            let next = (item["next"] as? [Any]).map { TaskPlanner.NextDate(date: $0[0] as! String, time: $0[1] as? String) }
            if plan != TaskPlanner.Plan(changes: expected, next: next, endsSeries: item["endsSeries"] as! Bool) {
                failures += 1
                if failures <= 5 { XCTFail("Plan \(index): \(item)\n→ \(plan)") }
            }
        }
        XCTAssertEqual(failures, 0)
    }

    func testGroupsMatchTrilium() throws {
        let cases = try XCTUnwrap(try fixture("tasks-trilium-0.109", as: [String: Any].self)["groups"] as? [[String: Any]])
        let closed: Set<String> = ["done", "shipped", "cancelled"]
        for (index, item) in cases.enumerated() {
            let tasks = (item["tasks"] as! [[String: Any]]).map { task -> TaskListItem in
                let labels = task["labels"] as! [String: String]
                return TaskListItem(
                    noteId: task["id"] as! String, title: task["title"] as! String, stateName: labels["taskState"] ?? "none",
                    isClosed: closed.contains(labels["taskState"] ?? ""), dueDateText: labels["dueDate"], dueTimeText: labels["dueTime"],
                    priority: TaskPriority(label: labels["taskPriority"]), completedDateText: labels["taskCompletedDate"],
                    dateCreated: (task["created"] as? Double).map(Date.init(timeIntervalSince1970:))
                )
            }
            let groups = TaskListOrganizer.groups(
                tasks, today: "2026-12-25", groupBy: TaskGrouping(label: item["groupBy"] as? String),
                sortBy: TaskSortOrder(label: item["sortBy"] as? String), timeZone: utc
            )
            let expected = (item["groups"] as! [[Any]]).map { "\($0[0]): \(($0[1] as! [String]).joined(separator: " "))" }
            XCTAssertEqual(groups.map { "\($0.id.rawValue): \($0.tasks.map(\.noteId).joined(separator: " "))" }, expected, "Group \(index) \(item["sortBy"]!)")
        }
    }

    func testRecurrenceMatchesTrilium() throws {
        let cases = try fixture("recurrence-trilium-0.109", as: [[String: Any]].self)
        XCTAssertEqual(cases.count, 400)
        for (index, item) in cases.enumerated() {
            let rule = try XCTUnwrap(ReminderRepeat.parse(item["rule"] as! String), "\(item["rule"]!)")
            let start = item["start"] as! Int
            let series = RecurrenceSeries(
                rule: rule, start: start, exceptions: RecurrenceSeries.exceptionDays(item["exceptions"] as! [String]),
                countsStart: item["countsStart"] as! Bool
            )
            var next: [Int] = [], time = start - 1
            for _ in 0..<6 { time = series.occurrence(after: time); next.append(time) }
            XCTAssertEqual(next, item["next"] as! [Int], "Series \(index) \(item["rule"]!)")
            for probe in item["probes"] as! [[Any]] {
                XCTAssertEqual(series.occurrence(atOrBefore: probe[0] as! Int), probe[1] as? Int, "Series \(index) \(item["rule"]!)")
            }
            let end = switch series.end { case .at(let last): "\(last)"; case .endless: "endless"; case .empty: "empty" }
            XCTAssertEqual(end, item["last"] as? String, "Series \(index) \(item["rule"]!)")
        }
    }

    func testUndoPutsBackOnlyWhatIsStillThere() {
        let labels = [
            TaskPlanLabel(attributeId: "d", name: "dueDate", value: "2026-12-24", position: 10, isOwned: true),
            TaskPlanLabel(attributeId: "s", name: "taskState", value: "doing", position: 20, isOwned: false),
            TaskPlanLabel(attributeId: "r", name: "reminder", value: "2026-12-24 08:00", position: 30, isOwned: true),
        ]
        let changes = [
            TaskPlanChange(name: "dueDate", value: "2026-12-26"), TaskPlanChange(name: "reminder", value: "2026-12-26 08:00", attributeId: "r"),
            TaskPlanChange(name: "taskState", value: "none"),
        ]
        XCTAssertEqual(TaskPlanner.undoing(changes, labels: labels, currentReminderIds: ["r"]), [
            TaskPlanChange(name: "dueDate", value: "2026-12-24"), TaskPlanChange(name: "reminder", value: "2026-12-24 08:00", attributeId: "r"),
            TaskPlanChange(name: "taskState", value: nil),
        ])
        XCTAssertEqual(TaskPlanner.undoing(changes, labels: labels, currentReminderIds: []).map(\.name), ["dueDate", "taskState"])
    }

    func testAnUnknownStateCountsAsCompletedOnlyWhenItIsDone() {
        XCTAssertTrue(TaskPlanner.state(named: "done", in: []).isCompleted)
        XCTAssertFalse(TaskPlanner.state(named: "odd", in: TaskStateCatalog.defaults).isCompleted)
        XCTAssertTrue(TaskPlanner.state(named: "cancelled", in: []).closesTask)
    }

    // MARK: - Mark as…

    private func markOffer(occurrence: String, nextAt: String? = nil, others: [String] = [], more: [TaskPlanLabel] = []) throws -> ReminderMarkOffer {
        var item = TriliumNotificationItem(
            notificationId: "g", id: "card", raisedAt: "2026-12-25 14:00:00.000Z", category: "reminder", type: "persistent",
            attentionLevel: "medium", state: "pending"
        )
        item.noteId = "task"
        item.handler = "trilium:reminders:due"
        item.tag = "trilium:reminders:abcdefABCDEF:" + occurrence.replacingOccurrences(of: "[-:]", with: "", options: .regularExpression)
        XCTAssertNil(ReminderMarkOffer.Card(item), "without the action the card takes no state")
        item.actions = [TriliumNotificationAction(id: "mark", caption: nil, icon: nil)]
        let card = try XCTUnwrap(ReminderMarkOffer.Card(item))
        XCTAssertEqual(card.occurrence, occurrence)
        return ReminderMarkOffer(
            card: card,
            mark: ReminderMarkInfo(day: "2026-12-25", otherCards: others.map { .init(id: $0, raisedAt: "r", occurrence: $0) }, nextAt: nextAt),
            title: "Task",
            labels: [
                TaskPlanLabel(attributeId: "d", name: "dueDate", value: String(occurrence.prefix(10)), position: 10, isOwned: true),
                TaskPlanLabel(attributeId: "t", name: "dueTime", value: "09:00", position: 20, isOwned: true),
            ] + more,
            states: TaskStateCatalog.defaults
        )
    }

    func testMarkChoicesSayWhatTheyDo() throws {
        let rule = TaskPlanLabel(attributeId: "r", name: "taskRecurrence", value: "RRULE:FREQ=DAILY", position: 30, isOwned: true)
        let offer = try markOffer(
            occurrence: "2026-12-25T09:00", nextAt: "2026-12-25 23:00:00.000Z",
            others: ["2026-12-24T09:00", "2026-12-25T09:00", "2026-12-26T09:00"], more: [rule]
        )
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func text(_ date: String) -> String { TaskDateText.weekday(date, today: "2026-12-25") }
        func lines(_ name: String) throws -> [String] {
            offer.lines(for: try XCTUnwrap(offer.choices.first { $0.id == name }), zone: zone)
        }
        // The next date's own card keeps waiting.
        XCTAssertEqual(try lines("done").prefix(2), ["Completes \(text("2026-12-25"))", "Next: \(text("2026-12-26T09:00"))"])
        XCTAssertEqual(try lines("done").count, 3)
        XCTAssertEqual(try lines("cancelled").first, "Skips \(text("2026-12-25"))")
        XCTAssertEqual(try lines("doing"), ["Reminds again \(text("2026-12-25T18:00"))"])
        XCTAssertEqual(try lines("none").count, 2)
        XCTAssertEqual(offer.sameDateCount, 2)
        XCTAssertEqual(offer.otherZone(zone, device: try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))), zone)
        XCTAssertNil(offer.otherZone(zone, device: try XCTUnwrap(TimeZone(identifier: "America/Toronto"))))
    }

    func testMarkRequestHasWhatTheServerChecks() throws {
        let offer = try markOffer(occurrence: "2026-12-25T09:00", others: ["2026-12-24"])
        func body(_ name: String) throws -> [String: Any] {
            let choice = try XCTUnwrap(offer.choices.first { $0.id == name })
            let data = try JSONEncoder().encode(offer.request(for: choice))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let doing = try body("doing")
        XCTAssertTrue(doing["nextAt"] is NSNull, "an open state says that the date doesn't notify again")
        XCTAssertNil(doing["day"])
        XCTAssertEqual((doing["to"] as? [String: Any])?["id"] as? String, "_taskStateDoing")
        XCTAssertEqual((doing["otherCards"] as? [[String: Any]])?.first?.keys.sorted(), ["id", "raisedAt"])
        XCTAssertEqual(
            (doing["labels"] as? [[String: Any]])?.first?.keys.sorted(),
            ["attributeId", "isInheritable", "isOwned", "name", "position", "value"]
        )
        let changes = try XCTUnwrap(doing["changes"] as? [[String: Any]])
        XCTAssertTrue(changes.first { $0["name"] as? String == "taskCompletedDate" }?["value"] is NSNull)
        XCTAssertNil(try body("done")["nextAt"], "a state that closes the task leaves it out")
    }
}
