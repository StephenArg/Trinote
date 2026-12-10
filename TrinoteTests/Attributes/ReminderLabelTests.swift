import XCTest
@testable import Trinote

/// Trilium sync 42's reminder labels and unknown note types.
final class ReminderLabelTests: XCTestCase {

    func testReminderServiceLabelsAreReadAsTriliumReadsThem() {
        for name in ["reminder:state", "reminder:activated", "reminder:mark", "Reminder:State", "child:reminder:mark", "child:child:reminder:state", " reminder:state "] {
            XCTAssertTrue(AttributeNames.isReminderServiceLabel(name), name)
        }
        for name in ["reminder", "reminder:snooze", "reminderState", "child:reminder", "state"] {
            XCTAssertFalse(AttributeNames.isReminderServiceLabel(name), name)
        }
    }

    func testTheAttributeSheetHidesServiceLabelsButNotReminders() {
        XCTAssertTrue(AttributeNames.isManagedByTrilium(type: .label, name: "reminder:state"))
        XCTAssertFalse(AttributeNames.isManagedByTrilium(type: .relation, name: "reminder:state"))
        XCTAssertFalse(AttributeNames.isManagedByTrilium(type: .label, name: "reminder"))
        XCTAssertFalse(AttributeNames.isManagedByTrilium(type: .label, name: "reminder:snooze"))
    }

    @MainActor
    func testCopiedNotesBringRemindersTurnedOff() {
        XCTAssertNil(CrossInstanceNoteCopyService.copiedLabelName("reminder:state"))
        XCTAssertNil(CrossInstanceNoteCopyService.copiedLabelName("child:reminder:mark"))
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("reminder"), "disabled:reminder")
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("reminder:snooze"), "disabled:reminder:snooze")
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("notificationGroup"), "disabled:notificationGroup")
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("child:notificationChannel"), "disabled:child:notificationChannel")
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("todo"), "todo")
        XCTAssertEqual(CrossInstanceNoteCopyService.copiedLabelName("reminders"), "reminders")
    }

    func testUnknownNoteTypesAreUnsupportedNotText() {
        XCTAssertEqual(NoteType(serverType: "plugin"), .unsupported)
        XCTAssertEqual(NoteType(serverType: "someFutureType"), .unsupported)
        XCTAssertEqual(NoteType(serverType: "unsupported"), .unsupported)
        XCTAssertEqual(NoteType(serverType: ""), .text)
        XCTAssertEqual(NoteType(serverType: "text"), .text)
        XCTAssertEqual(NoteType(serverType: "code"), .code)
        XCTAssertEqual(NoteType(serverType: "book"), .book)
    }
}
