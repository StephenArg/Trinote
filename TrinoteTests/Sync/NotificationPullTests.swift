import XCTest
@testable import Trinote

/// Trilium sync 42 pulls rows of four notification tables; Trinote doesn't keep them, they only say the list changed.
final class NotificationPullTests: XCTestCase {

    func testNotificationRowsDontCountAsCacheChanges() throws {
        let json = #"""
        {"entityChanges":[
          {"entityChange":{"id":1,"entityName":"notes","entityId":"n1","isErased":0},"entity":{"noteId":"n1","title":"T","type":"text"}},
          {"entityChange":{"id":2,"entityName":"notifications","entityId":"g1","isErased":0},"entity":{"notificationId":"g1"}},
          {"entityChange":{"id":3,"entityName":"notification_marks","entityId":"m1","isErased":0},"entity":{"markId":"m1"}},
          {"entityChange":{"id":4,"entityName":"notification_private_texts","entityId":"p1","isErased":1},"entity":null},
          {"entityChange":{"id":5,"entityName":"notification_channel_records","entityId":"c1","isErased":0},"entity":{}}
        ],"lastEntityChangeId":5,"outstandingPullCount":0}
        """#
        let pull = try SyncPullResponse.parseFromChanged(jsonData: Data(json.utf8))
        XCTAssertEqual(pull.entityChanges.count, 5)
        XCTAssertTrue(pull.touchesNotifications)
        XCTAssertEqual(pull.cacheChangeCount, 1)
        XCTAssertEqual(pull.notes.count, 1)
    }

    func testABatchWithoutThemDoesntSignal() throws {
        let json = #"""
        {"entityChanges":[{"entityChange":{"id":1,"entityName":"attributes","entityId":"a1","isErased":1},"entity":null}],
         "lastEntityChangeId":1,"outstandingPullCount":0,"reminderHolds":[{"noteId":"x"}]}
        """#
        let pull = try SyncPullResponse.parseFromChanged(jsonData: Data(json.utf8))
        XCTAssertFalse(pull.touchesNotifications)
        XCTAssertEqual(pull.cacheChangeCount, 1)
    }

    /// A reminder label pulled while Trinote is open sets the phone's alarms up again (before, only a read of the
    /// list did, so a reminder added and then the app closed never rang).
    func testReminderLabelsAndDeletedNotesSignalTheAlarms() {
        func touches(_ entityName: String, _ row: [String: Any]?) -> Bool {
            ReminderSyncSignal.touches(entityName: entityName, row: row)
        }
        XCTAssertTrue(touches("attributes", ["name": "reminder", "value": "2026-12-09 22:08 | Standup"]))
        XCTAssertTrue(touches("attributes", ["name": "reminder:notifyBeforeStart", "value": "1d"]))
        XCTAssertTrue(touches("attributes", ["name": "Reminder", "isDeleted": 1]))
        XCTAssertTrue(touches("attributes", ["name": "startTime", "value": "09:00"]))
        XCTAssertTrue(touches("attributes", ["name": "endDate", "value": "2026-12-10"]))
        XCTAssertTrue(touches("attributes", ["name": "notificationGroup", "value": "Work"]))
        XCTAssertTrue(touches("notes", ["noteId": "n1", "isDeleted": 1]))
        for name in ["due", "due:notifyBeforeStart", "dueDate", "dueTime", "taskRecurrence", "taskSeries", "taskState", "recurrence", "recurrenceException", "calendar:startDate"] {
            XCTAssertTrue(touches("attributes", ["name": name, "value": ""]), name)
        }
        XCTAssertFalse(touches("attributes", ["name": "calendar:view", "value": "dayGridMonth"]))
        XCTAssertFalse(touches("attributes", ["name": "reminders"]))
        XCTAssertFalse(touches("attributes", ["name": "iconClass", "value": "bx bx-bell"]))
        XCTAssertFalse(touches("attributes", nil), "an erased row carries no name")
        XCTAssertFalse(touches("notes", ["noteId": "n1", "isDeleted": 0, "title": "Renamed"]))
        XCTAssertFalse(touches("branches", ["branchId": "b1", "isDeleted": 1]))
    }
}
