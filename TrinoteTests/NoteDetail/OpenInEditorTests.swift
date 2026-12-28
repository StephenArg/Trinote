import XCTest
@testable import Trinote

/// Settings → Opening Notes → Open Notes in the Editor.
@MainActor
final class OpenInEditorTests: XCTestCase {
    private func opens(enabled: Bool = true, allNotes: Bool, choice: Bool? = nil, reads: Bool = false) -> Bool {
        OpenInEditor.opensInEditor(enabled: enabled, allNotes: allNotes, choice: choice, readsByDefault: reads)
    }

    func testNotesFollowAllNotesUnlessTheyHaveASettingOfTheirOwn() {
        XCTAssertTrue(opens(allNotes: true))
        XCTAssertFalse(opens(allNotes: false))
        XCTAssertFalse(opens(allNotes: true, choice: false))
        XCTAssertTrue(opens(allNotes: false, choice: true))
    }

    func testNothingOpensInTheEditorWhileTheSettingIsOff() {
        XCTAssertFalse(opens(enabled: false, allNotes: true))
        XCTAssertFalse(opens(enabled: false, allNotes: true, choice: true))
        XCTAssertFalse(OpenInEditor.enabledDefault)
    }

    func testAReadOnlyNoteOpensForReadingUntilItIsTurnedOn() {
        XCTAssertFalse(opens(allNotes: true, reads: true))
        XCTAssertTrue(opens(allNotes: true, choice: true, reads: true))

        func note(_ value: String?) -> NoteItem {
            let label = value.map { TestFixtures.attributeResponse(attributeId: "a", noteId: "n", name: "readOnly", value: $0) }
            return NoteItem(from: TestFixtures.noteResponse(id: "n", attributes: label.map { [$0] } ?? []))
        }
        XCTAssertFalse(OpenInEditor.readsByDefault(note(nil)))
        XCTAssertTrue(OpenInEditor.readsByDefault(note("")))
        XCTAssertFalse(OpenInEditor.readsByDefault(note("false")))
    }

    func testChoicesArePerServerAndKept() throws {
        let suite = "open-in-editor-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let choices = OpenInEditorChoices(defaults: defaults)
        XCTAssertNil(choices.choice(noteId: "n", profileId: "server"))
        choices.setChoice(true, noteId: "n", profileId: "server")
        choices.setChoice(false, noteId: "m", profileId: "server")
        XCTAssertNil(choices.choice(noteId: "n", profileId: "other"))
        XCTAssertNil(choices.choice(noteId: "n", profileId: nil))
        XCTAssertEqual(OpenInEditorChoices(defaults: defaults).choices(profileId: "server"), ["n": true, "m": false])

        choices.remapOfflineId(from: "m", to: "fromServer", profileId: "server")
        XCTAssertEqual(choices.choices(profileId: "server"), ["n": true, "fromServer": false])

        choices.setChoice(nil, noteId: "n", profileId: "server")
        choices.setChoice(nil, noteId: "fromServer", profileId: "server")
        XCTAssertNil(defaults.object(forKey: OpenInEditorChoices.storageKey), "nothing left to keep")

        choices.setChoice(true, noteId: "n", profileId: "server")
        choices.forget(profileId: "server")
        XCTAssertEqual(OpenInEditorChoices(defaults: defaults).choices(profileId: "server"), [:])
    }
}
