import XCTest
import SwiftData
@testable import Trinote

/// What the app writes for the widgets (issue #49): the pickers' list and each note's copy.
@MainActor
final class NoteWidgetPublisherTests: XCTestCase {
    private let profileId = "widget-publisher-tests"
    private var persistence: PersistenceManager!
    private var root: URL!
    private var publisher: NoteWidgetPublisher!
    private let noExclusion = CacheExclusionSnapshot(serverProfileId: "widget-publisher-tests", excludedRoots: [], excludedSubtreeNoteIds: [])

    override func setUp() async throws {
        try await super.setUp()
        let schema = Schema([
            ServerProfile.self, CachedNote.self, CachedBranch.self, CachedAttribute.self, RecentNote.self, OpenNoteTab.self,
            FavoriteNote.self, RecentSearch.self, DraftContent.self, PendingNoteCreation.self, PendingNoteBodyUpload.self,
            PendingNotePatch.self, PendingNoteDeletion.self, PendingBranchMove.self, PendingAttachmentImport.self,
            SyncStatus.self, CachedImageData.self, EntityPullCursor.self, CacheExcludedRootNote.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        persistence = PersistenceManager(container: container)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteWidgetPublisherTests-\(UUID().uuidString)")
        publisher = NoteWidgetPublisher(store: NoteWidgetStore(root: root))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func cache(
        _ id: String, title: String, type: String = "text", mime: String = "text/html", parent: String = "root",
        isProtected: Bool = false, body: String? = nil
    ) throws {
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(id: id, title: title, type: type, mime: mime, isProtected: isProtected, parentNoteIds: [parent]),
            serverProfileId: profileId
        )
        if let body {
            try persistence.cacheNoteContent(id, content: Data(body.utf8), serverProfileId: profileId)
        }
    }

    func testPickersListLeavesOutProtectedSystemAndExcludedNotes() throws {
        try cache("root", title: "root", parent: "none")
        try cache("folder", title: "Home")
        try cache("shop", title: "Shopping", parent: "folder")
        try cache("secret", title: "Diary", isProtected: true)
        try cache("_hidden", title: "Hidden")
        try cache("private", title: "Private")
        try cache("inPrivate", title: "Kept out", parent: "private")
        let exclusion = CacheExclusionSnapshot(
            serverProfileId: profileId, excludedRoots: ["private"], excludedSubtreeNoteIds: ["private", "inPrivate"]
        )

        let entries = publisher.directoryEntries(profileId: profileId, persistence: persistence, exclusion: exclusion)

        XCTAssertEqual(Set(entries.map(\.noteId)), ["folder", "shop"])
        XCTAssertEqual(entries.first { $0.noteId == "shop" }?.location, "Home")
        XCTAssertNil(entries.first { $0.noteId == "folder" }?.location, "the root isn't a place to name")
    }

    func testCopyOfATextNoteHasItsLines() throws {
        try cache("shop", title: "Shopping", body: #"<ul class="todo-list"><li><label><input type="checkbox" checked="checked"><span>Milk</span></label></li></ul>"#)

        let copy = publisher.snapshot(noteId: "shop", profileId: profileId, persistence: persistence, exclusion: noExclusion)

        XCTAssertEqual(copy.state, .content)
        XCTAssertEqual(copy.title, "Shopping")
        XCTAssertEqual(copy.lines, [NoteWidgetLine(kind: .todo, text: "Milk", isChecked: true, todoIndex: 0)])
    }

    func testCopyShowsAnEditStillWaitingToUpload() throws {
        try cache("shop", title: "Shopping", body: "<p>Old</p>")
        try persistence.upsertPendingNoteBodyUpload(noteId: "shop", body: Data("<p>New</p>".utf8), mime: "text/html", serverProfileId: profileId)

        let copy = publisher.snapshot(noteId: "shop", profileId: profileId, persistence: persistence, exclusion: noExclusion)

        XCTAssertEqual(copy.lines.map(\.text), ["New"])
    }

    func testNothingOfAProtectedNoteIsCopied() throws {
        try cache("secret", title: "Diary", isProtected: true, body: "<p>Private thoughts</p>")

        let copy = publisher.snapshot(noteId: "secret", profileId: profileId, persistence: persistence, exclusion: noExclusion)

        XCTAssertEqual(copy.state, .protected)
        XCTAssertTrue(copy.lines.isEmpty)
        XCTAssertNotEqual(copy.title, "Diary")
    }

    func testOtherTypesAndMissingNotes() throws {
        try cache("drawing", title: "Sketch", type: "canvas", mime: "application/json", body: "{}")
        try cache("box", title: "Groceries", type: "book", mime: "")

        let drawing = publisher.snapshot(noteId: "drawing", profileId: profileId, persistence: persistence, exclusion: noExclusion)
        XCTAssertEqual(drawing.state, .noText)
        XCTAssertEqual(drawing.typeLabel, NewNoteKind.title(of: .canvas))

        let missing = publisher.snapshot(noteId: "gone", profileId: profileId, persistence: persistence, exclusion: noExclusion)
        XCTAssertEqual(missing.state, .unavailable)
    }
}
