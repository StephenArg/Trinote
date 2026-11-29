import XCTest
@testable import Trinote

/// When Duplicate Note asks about sub-notes before copying.
final class DuplicateNoteRequestTests: XCTestCase {
    private func info(_ version: String, syncVersion: Int) -> AppInfoResponse {
        AppInfoResponse(
            appVersion: version, dbVersion: 240, syncVersion: syncVersion, buildDate: "", buildRevision: "",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )
    }

    private func note(children: [String]) -> NoteItem {
        NoteItem(from: TestFixtures.noteResponse(id: "n1", childNoteIds: children))
    }

    func testAsksForNoteWithSubNotesOnV0107Server() {
        XCTAssertTrue(DuplicateNoteRequest.asksAboutSubNotes(note(children: ["c1"]), serverAppInfo: info("0.107.0", syncVersion: 41)))
    }

    func testDoesNotAskForNoteWithoutSubNotes() {
        XCTAssertFalse(DuplicateNoteRequest.asksAboutSubNotes(note(children: []), serverAppInfo: info("0.107.0", syncVersion: 41)))
    }

    /// Older servers always copy sub-notes, so there's nothing to choose.
    func testDoesNotAskOnServerThatCannotSkipSubNotes() {
        XCTAssertFalse(DuplicateNoteRequest.asksAboutSubNotes(note(children: ["c1"]), serverAppInfo: info("0.106.1", syncVersion: 40)))
        XCTAssertFalse(DuplicateNoteRequest.asksAboutSubNotes(note(children: ["c1"]), serverAppInfo: nil))
    }
}
