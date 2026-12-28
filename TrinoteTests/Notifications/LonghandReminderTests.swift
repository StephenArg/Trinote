import XCTest
@testable import Trinote

/// The labels a task's due date or a calendar event's reminder is read from and written to, as Trilium's
/// `reminder_model.spec.ts` has them.
final class LonghandReminderTests: XCTestCase {
    private func label(_ name: String, _ value: String = "", own: Bool = true, inheritable: Bool = false) -> LonghandReminder.Label {
        .init(attributeId: "\(own ? "" : "up_")\(name)", name: name, value: value, isInheritable: inheritable, isOwned: own)
    }

    private func due(_ labels: LonghandReminder.Label...) -> LonghandReminder {
        LonghandReminder(.due, labels: [label("dueDate", "2026-12-28")] + labels)
    }

    private func event(_ labels: LonghandReminder.Label...) -> LonghandReminder {
        LonghandReminder(.reminder, labels: [label("startDate", "2026-12-28"), label("startTime", "9:00"), label("endTime", "10:00")] + labels)
    }

    /// The edits as text: `+name=value`, `name=value` for a change, `-name`.
    private func text(_ edits: [OwnedAttributeEdit]) -> [String] {
        edits.map {
            switch $0 {
            case .add(let draft): "+\(draft.name)=\(draft.value)"
            case .update(_, let draft): "\(draft.name)=\(draft.value)"
            case .delete(let id): "-\(id)"
            default: "?"
            }
        }
    }

    private func edits(_ reminder: LonghandReminder, _ change: (inout ReminderShorthand) -> Void) throws -> [String] {
        var wanted = try XCTUnwrap(reminder.reminder)
        change(&wanted)
        return text(reminder.edits(to: wanted))
    }

    func testReadsADueDateSwitchedOnByItsTaskList() throws {
        let task = due(label("due", own: false, inheritable: true), label("due:notifyBeforeStart", "1d", own: false, inheritable: true), label("due:priority", "HIGH"))
        XCTAssertTrue(task.isOn)
        XCTAssertTrue(task.isListed)
        XCTAssertEqual(task.startEdge.lock, .inherited)
        let reminder = try XCTUnwrap(task.reminder)
        XCTAssertEqual(reminder.startDate, "2026-12-28")
        XCTAssertEqual(reminder.notifyBeforeStart, .lead(ReminderDuration(days: 1, minutes: 0)))
        XCTAssertEqual(reminder.priority, .high)
        XCTAssertEqual(try edits(task) { _ in }, [])
    }

    func testSwitchesOnWithTheFlagLast() throws {
        XCTAssertEqual(
            try edits(due()) { $0.notifyBeforeStart = .lead(ReminderDuration(days: 0, minutes: 90)); $0.priority = .low },
            ["+due:notifyBeforeStart=1h30m", "+due:priority=low", "+due="]
        )
        XCTAssertEqual(try edits(due()) { $0.notifyBeforeStart = .atEdge }, ["+due="])
        // An `off` of the task's own covers the flag of its list.
        XCTAssertEqual(try edits(due(label("due", "off"), label("due", own: false))) { $0.notifyBeforeStart = .atEdge }, ["-due"])
    }

    func testKeepsAReminderWithBothNotificationsOff() throws {
        XCTAssertEqual(try edits(due(label("due"))) { $0.notifyBeforeStart = .off }, ["+due:notifyBeforeStart=off"])
        XCTAssertEqual(try edits(due(label("due"), label("due:notifyBeforeStart", "off"))) { _ in }, [])
        XCTAssertEqual(try edits(due(label("due"), label("due:notifyBeforeStart", "off"))) { $0.notifyBeforeStart = .atEdge }, ["-due:notifyBeforeStart"])
        // Nothing but the date changes while it is off.
        XCTAssertEqual(try edits(due()) { $0.startDate = "2026-12-30"; $0.priority = .high }, ["dueDate=2026-12-30"])
    }

    func testMovesAnEventUnderItsOwnNames() throws {
        let renamed = LonghandReminder(.reminder, labels: [
            label("meeting", "2026-12-28"), label("endDate", "2026-12-29"),
            label("calendar:startDate", "meeting", own: false), label("startTime", "09:00", own: false), label("reminder"),
        ])
        XCTAssertEqual(
            try edits(renamed) { $0.startDate = "2027-01-02"; $0.startTime = nil; $0.endDate = nil },
            // An inherited time is covered, the note's own end goes.
            ["meeting=2027-01-02", "-endDate", "+startTime="]
        )
    }

    func testWritesTheEndOfAnEvent() throws {
        let hour = ReminderDuration(days: 0, minutes: 60)
        XCTAssertEqual(try edits(event(label("reminder"))) { $0.notifyBeforeEnd = .lead(hour) }, ["+reminder:notifyBeforeEnd=1h"])
        XCTAssertEqual(try edits(event(label("reminder"))) { $0.notifyBeforeEnd = .atEdge }, ["+reminder:notifyBeforeEnd=on"])
        XCTAssertEqual(try edits(event(label("reminder"), label("reminder:notifyBeforeEnd", "on"))) { $0.notifyBeforeEnd = .off }, ["-reminder:notifyBeforeEnd"])
        // The old name of the lead time is read, and replaced.
        XCTAssertEqual(
            try edits(event(label("reminder"), label("reminder:notifyInAdvance", "10m"))) { $0.notifyBeforeStart = .lead(hour) },
            ["-reminder:notifyInAdvance", "+reminder:notifyBeforeStart=1h"]
        )
    }

    func testKeepsSeveralLeadTimes() throws {
        let two = event(label("reminder"), label("reminder:notifyBeforeStart", "1d"), label("reminder:notifyBeforeStart", "1h"))
        XCTAssertEqual(two.startEdge.lock, .several)
        XCTAssertEqual(try edits(two) { $0.notifyBeforeStart = .off }, ["+reminder:notifyBeforeStart=off"])
    }

    func testRemovesTheNotificationsAndKeepsTheDates() {
        XCTAssertEqual(text(due(label("due:priority", "high"), label("due")).removalEdits), ["-due", "-due:priority"])
        // The flag of the task list stays, so the task gets an `off`.
        XCTAssertEqual(text(due(label("due", own: false, inheritable: true)).removalEdits), ["+due=off"])
    }

    func testAValueTheNoteInheritsNeedsNoLabel() throws {
        let task = due(label("due"), label("due:priority", "low"), label("due:priority", "high", own: false))
        XCTAssertEqual(try edits(task) { $0.priority = .high }, ["-due:priority"])
        XCTAssertEqual(try edits(task) { $0.priority = .medium }, ["due:priority=medium"])
        XCTAssertEqual(try edits(task) { $0.asksForReschedule = true; $0.snooze = ReminderDuration(days: 1, minutes: 0) }, ["+due:askForReschedule=", "+due:snooze=1d"])
    }

    // MARK: - What the form opens

    func testTheFormOpensDueShorthandsWithoutAnEnd() {
        func attribute(_ name: String, _ value: String) -> AttributeItem {
            AttributeItem(attributeId: "a", noteId: "n", type: .label, name: name, value: value, position: 0, isInheritable: false)
        }
        XCTAssertTrue(ReminderForm.opens(attribute("due", "2026-12-28 | Pay"), isV0109: true))
        XCTAssertFalse(ReminderForm.opens(attribute("due", "2026-12-28 | Pay"), isV0109: false))
        XCTAssertFalse(ReminderForm.opens(attribute("due", "2026-12-28 -> 2026-12-29"), isV0109: true))
        XCTAssertFalse(ReminderForm.opens(attribute("due", ""), isV0109: true))
        XCTAssertTrue(ReminderForm.opens(attribute("reminder", "2026-12-28 -> 2026-12-29"), isV0109: false))
    }

    func testANewDueDateIsTomorrow() {
        let now = (ReminderIdentity.parseExistingDate("2026-12-31") ?? 0) * 1440 + 600
        var reminder = ReminderShorthand(startDate: "")
        ReminderForm.DateFields.new(.due, now: now).apply(to: &reminder)
        XCTAssertEqual(reminder.value, "2027-01-01")
    }
}
