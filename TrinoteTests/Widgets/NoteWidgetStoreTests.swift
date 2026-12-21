import XCTest
@testable import Trinote

/// The widgets' files in the App Group, the open-note URL and the pickers' search (issue #49).
final class NoteWidgetStoreTests: XCTestCase {
    private var root: URL!
    private var store: NoteWidgetStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteWidgetStoreTests-\(UUID().uuidString)")
        store = NoteWidgetStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func snapshot(_ noteId: String, profile: String = "p1", lines: [String] = ["Milk"]) -> NoteWidgetSnapshot {
        NoteWidgetSnapshot(
            noteId: noteId, profileId: profile, title: "List", symbol: "note.text", typeLabel: "Text", state: .content,
            lines: lines.map { NoteWidgetLine(kind: .todo, text: $0, isChecked: false) }, updatedAt: .now
        )
    }

    func testSnapshotIsWrittenOnlyWhenItsContentChanges() throws {
        XCTAssertTrue(try store.writeSnapshot(snapshot("n1")))
        XCTAssertFalse(try store.writeSnapshot(snapshot("n1")), "the same content at a later time isn't a change")
        XCTAssertTrue(try store.writeSnapshot(snapshot("n1", lines: ["Milk", "Bread"])))
        XCTAssertEqual(store.readSnapshot(profileId: "p1", noteId: "n1")?.lines.map(\.text), ["Milk", "Bread"])
    }

    func testRemovingAServerLeavesTheOthers() throws {
        try store.writeSnapshot(snapshot("n1", profile: "p1"))
        try store.writeSnapshot(snapshot("n2", profile: "p2"))
        try store.writeDirectory(NoteWidgetDirectory(entries: [
            NoteWidgetDirectoryEntry(noteId: "n1", profileId: "p1", title: "A", location: nil, symbol: "note.text"),
            NoteWidgetDirectoryEntry(noteId: "n2", profileId: "p2", title: "B", location: nil, symbol: "note.text"),
        ], serverName: nil))

        store.removeAll(profileId: "p1")

        XCTAssertNil(store.readSnapshot(profileId: "p1", noteId: "n1"))
        XCTAssertNotNil(store.readSnapshot(profileId: "p2", noteId: "n2"))
        XCTAssertEqual(store.readDirectory().entries.map(\.noteId), ["n2"])
    }

    func testSnapshotFileNamesKeepOnlySafeCharacters() {
        XCTAssertEqual(NoteWidgetStore.snapshotFileName(profileId: "a/b", noteId: "../x_1"), "ab_x_1.json")
    }

    func testOpenNoteURLRoundTrip() throws {
        let url = try XCTUnwrap(NoteWidgetURL.url(profileId: "server-1", noteId: "abc123"))
        XCTAssertEqual(url.scheme, "trinote")
        let parsed = try XCTUnwrap(NoteWidgetURL.parse(url))
        XCTAssertEqual(parsed.profileId, "server-1")
        XCTAssertEqual(parsed.noteId, "abc123")
        XCTAssertNil(NoteWidgetURL.parse(URL(string: "trinote://share-import")!))
        XCTAssertNil(NoteWidgetURL.parse(URL(string: "trinote://open-note?profile=x")!))
    }

    func testPickerSearchIgnoresCaseAndAccents() {
        let entries = [
            NoteWidgetDirectoryEntry(noteId: "1", profileId: "p", title: "Café list", location: nil, symbol: "note.text"),
            NoteWidgetDirectoryEntry(noteId: "2", profileId: "p", title: "Work", location: nil, symbol: "note.text"),
        ]
        XCTAssertEqual(WidgetNoteQuery.matching("CAFE", in: entries).map(\.noteId), ["1"])
        XCTAssertEqual(WidgetNoteQuery.matching("cafe", in: entries).first?.id, "p/1")
    }
}
