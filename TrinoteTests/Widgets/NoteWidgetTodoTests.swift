import SwiftData
import XCTest
@testable import Trinote

/// Ticking a note's to-do items from a widget, and scrolling it (issue #49 follow-up).
@MainActor
final class NoteWidgetTodoTests: XCTestCase {
    private let profileId = "widget-todo-tests"

    private static let groceries = """
    <h2>Groceries</h2>
    <ul class="todo-list">
    <li><label class="todo-list__label"><input type="checkbox" checked="checked" disabled="disabled"><span class="todo-list__label__description">Milk</span></label></li>
    <li><label class="todo-list__label"><input type="checkbox" disabled="disabled"><span class="todo-list__label__description">Bread</span></label></li>
    </ul>
    """

    private func lines(_ html: String) -> [NoteWidgetLine] {
        NoteWidgetText.lines(noteType: "text", mime: "text/html", body: Data(html.utf8)) ?? []
    }

    private func toggle(_ line: NoteWidgetLine, to isChecked: Bool, noteId: String = "shop") -> NoteWidgetTodoToggle {
        NoteWidgetTodoToggle(profileId: profileId, noteId: noteId, todoIndex: line.todoIndex ?? -1, text: line.text, isChecked: isChecked)
    }

    // MARK: HTML

    func testTickingAndUntickingTriliumsToDoItems() throws {
        let before = lines(Self.groceries)
        let ticked = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(Self.groceries, toggle: toggle(before[2], to: true)))
        XCTAssertTrue(ticked.contains(#"<input type="checkbox" checked="checked" disabled="disabled"><span class="todo-list__label__description">Bread"#), ticked)
        XCTAssertEqual(lines(ticked).map(\.isChecked), [nil, true, true])

        let unticked = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(ticked, toggle: toggle(before[1], to: false)))
        XCTAssertTrue(unticked.contains(#"<input type="checkbox" disabled="disabled"><span class="todo-list__label__description">Milk"#), unticked)
        XCTAssertEqual(lines(unticked).map(\.isChecked), [nil, false, true])
        XCTAssertEqual(lines(unticked).map(\.text), lines(Self.groceries).map(\.text), "nothing else changes")
    }

    func testEveryItemTheWidgetNumbersIsTheOneThatChanges() throws {
        let html = """
        <!-- <ul class="todo-list"><li>not an item</li></ul> -->
        <ul class="todo-list">
        <li><label><input type="checkbox"><span></span></label></li>
        <li><label><input type="checkbox"><span>Paint</span></label>
          <ul class="todo-list"><li><label><input type="checkbox" checked="checked"><span>Walls</span></label></li></ul>
        </li>
        </ul>
        <ul><li>A plain bullet</li></ul>
        <ul class="todo-list"><li><label><input type="checkbox"><span>Call</span></label><p>about the order</p></li></ul>
        """
        let shown = lines(html).filter { $0.kind == .todo }
        XCTAssertEqual(shown.map(\.text), ["Paint", "Walls", "Call"])
        XCTAssertEqual(shown.map(\.todoIndex), [1, 2, 3], "the empty first item counts too")
        for line in shown {
            let edited = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(html, toggle: toggle(line, to: !(line.isChecked ?? false))))
            let after = lines(edited).filter { $0.kind == .todo }
            for (old, new) in zip(shown, after) {
                let expected: Bool? = old.todoIndex == line.todoIndex ? !(old.isChecked ?? false) : old.isChecked
                XCTAssertEqual(new.isChecked, expected, "\(line.text) → \(old.text)")
            }
        }
    }

    func testACustomStateGivesWayToDone() throws {
        let html = #"<ul class="todo-list"><li data-trilium-task-state="inProgress" title="In progress"><label class="todo-list__label"><input type="checkbox" disabled="disabled"><span>Paint</span></label></li></ul>"#
        let line = try XCTUnwrap(lines(html).first)
        let edited = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(html, toggle: toggle(line, to: true)))
        XCTAssertEqual(edited, #"<ul class="todo-list"><li><label class="todo-list__label"><input type="checkbox" checked="checked" disabled="disabled"><span>Paint</span></label></li></ul>"#)
    }

    func testTheEditorsTaskListFollowsItsDataChecked() throws {
        let html = #"<ul data-type="taskList"><li data-checked="false"><label><input type="checkbox"></label><div><p>Tea</p></div></li></ul>"#
        let line = try XCTUnwrap(lines(html).first)
        let edited = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(html, toggle: toggle(line, to: true)))
        XCTAssertEqual(edited, #"<ul data-type="taskList"><li data-checked="true"><label><input type="checkbox" checked="checked"></label><div><p>Tea</p></div></li></ul>"#)
    }

    func testAChangedNoteIsSearchedByTheItemsText() throws {
        let moved = NoteWidgetTodoToggle(profileId: profileId, noteId: "shop", todoIndex: 0, text: "Bread", isChecked: true)
        let edited = try XCTUnwrap(NoteWidgetTodoEditor.toggledHTML(Self.groceries, toggle: moved))
        XCTAssertEqual(lines(edited).map(\.isChecked), [nil, true, true], "Bread is ticked, where it now is")

        let gone = NoteWidgetTodoToggle(profileId: profileId, noteId: "shop", todoIndex: 1, text: "Eggs", isChecked: true)
        XCTAssertNil(NoteWidgetTodoEditor.toggledHTML(Self.groceries, toggle: gone))

        let already = NoteWidgetTodoToggle(profileId: profileId, noteId: "shop", todoIndex: 0, text: "Milk", isChecked: true)
        XCTAssertEqual(NoteWidgetTodoEditor.toggledHTML(Self.groceries, toggle: already), Self.groceries)
    }

    // MARK: Markdown

    func testMarkdownBoxesTickWhereTheWidgetCountsThem() throws {
        let markdown = "# List\n- [ ] Milk\n```\n- [ ] not a task\n```\n* [x] **Tea**\r\n- [ ]\n  - [ ] Sugar"
        let shown = (NoteWidgetText.lines(noteType: "code", mime: "text/x-markdown", body: Data(markdown.utf8)) ?? []).filter { $0.kind == .todo }
        XCTAssertEqual(shown.map(\.text), ["Milk", "Tea", "Sugar"])

        let milk = try XCTUnwrap(NoteWidgetTodoEditor.toggledMarkdown(markdown, toggle: toggle(shown[0], to: true)))
        XCTAssertEqual(milk, markdown.replacingOccurrences(of: "- [ ] Milk", with: "- [x] Milk"))
        let tea = try XCTUnwrap(NoteWidgetTodoEditor.toggledMarkdown(markdown, toggle: toggle(shown[1], to: false)))
        XCTAssertEqual(tea, markdown.replacingOccurrences(of: "* [x] **Tea**", with: "* [ ] **Tea**"), "the line ending stays")
        let sugar = try XCTUnwrap(NoteWidgetTodoEditor.toggledMarkdown(markdown, toggle: toggle(shown[2], to: true)))
        XCTAssertEqual(sugar, markdown.replacingOccurrences(of: "  - [ ] Sugar", with: "  - [x] Sugar"))
    }

    func testOnlyTextAndMarkdownNotesHaveItemsToTick() {
        XCTAssertEqual(NoteWidgetTodoEditor.Format(noteType: "text", mime: "text/html"), .html)
        XCTAssertEqual(NoteWidgetTodoEditor.Format(noteType: "code", mime: "text/x-markdown"), .markdown)
        XCTAssertNil(NoteWidgetTodoEditor.Format(noteType: "code", mime: "application/javascript"))
        XCTAssertNil(NoteWidgetTodoEditor.Format(noteType: "canvas", mime: "application/json"))
    }

    // MARK: The widget's files

    private func temporaryStore() -> (NoteWidgetStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteWidgetTodoTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (NoteWidgetStore(root: root), root)
    }

    func testAWaitingTickShowsAtOnceAndALaterOneReplacesIt() throws {
        let (store, _) = temporaryStore()
        let shown = lines(Self.groceries)
        try store.writeSnapshot(NoteWidgetSnapshot(
            noteId: "shop", profileId: profileId, title: "Shopping", symbol: "note.text", typeLabel: "Text",
            state: .content, lines: shown, updatedAt: .now
        ))

        store.addPendingToggle(toggle(shown[2], to: true))
        XCTAssertEqual(store.readSnapshot(profileId: profileId, noteId: "shop")?.lines.map(\.isChecked), [nil, true, true])
        // The app writes the note's copy again before the tick is in the note: the tick still shows.
        try store.writeSnapshot(NoteWidgetSnapshot(
            noteId: "shop", profileId: profileId, title: "Shopping", symbol: "note.text", typeLabel: "Text",
            state: .content, lines: shown, updatedAt: .now
        ))
        XCTAssertEqual(store.readSnapshot(profileId: profileId, noteId: "shop")?.lines.map(\.isChecked), [nil, true, true])
        store.addPendingToggle(toggle(shown[2], to: false))
        XCTAssertEqual(store.readPendingToggles().map(\.isChecked), [false], "the item's last tick is the one kept")
        XCTAssertEqual(store.readSnapshot(profileId: profileId, noteId: "shop")?.lines.map(\.isChecked), [nil, true, false])

        // The first tick, written meanwhile, was replaced: the newer one stays until it is written too.
        store.removePendingToggle(toggle(shown[2], to: true))
        XCTAssertEqual(store.readPendingToggles().count, 1)
        store.removePendingToggle(toggle(shown[2], to: false))
        XCTAssertTrue(store.readPendingToggles().isEmpty)
        try store.writeSnapshot(NoteWidgetSnapshot(
            noteId: "shop", profileId: profileId, title: "Shopping", symbol: "note.text", typeLabel: "Text",
            state: .content, lines: shown, updatedAt: .now
        ))
        XCTAssertEqual(store.readSnapshot(profileId: profileId, noteId: "shop")?.lines.map(\.isChecked), [nil, true, false],
                       "once written, the note's own copy is what shows")
    }

    func testScrollingStaysBetweenTheTopAndTheLastPage() {
        let (store, _) = temporaryStore()
        let key = NoteWidgetStore.scrollKey(profileId: profileId, noteId: "shop", family: "large")
        XCTAssertEqual(store.scrollOffset(key: key), 0)
        store.scroll(key: key, by: 4, limit: 6)
        XCTAssertEqual(store.scrollOffset(key: key), 4)
        store.scroll(key: key, by: 4, limit: 6)
        XCTAssertEqual(store.scrollOffset(key: key), 6)
        store.scroll(key: key, by: -20, limit: 6)
        XCTAssertEqual(store.scrollOffset(key: key), 0)
        XCTAssertNotEqual(key, NoteWidgetStore.scrollKey(profileId: profileId, noteId: "shop", family: "small"), "each size scrolls on its own")
    }

    func testCopiesWrittenBeforeTickingStillRead() throws {
        let old = Data(#"{"kind":"todo","text":"Milk","isChecked":true,"level":0}"#.utf8)
        let line = try JSONDecoder().decode(NoteWidgetLine.self, from: old)
        XCTAssertEqual(line.text, "Milk")
        XCTAssertNil(line.todoIndex)
    }

    // MARK: Saving the tick

    private func inMemoryPersistence() throws -> PersistenceManager {
        let schema = Schema([
            ServerProfile.self, CachedNote.self, CachedBranch.self, CachedAttribute.self, RecentNote.self, OpenNoteTab.self,
            FavoriteNote.self, RecentSearch.self, DraftContent.self, PendingNoteCreation.self, PendingNoteBodyUpload.self,
            PendingNotePatch.self, PendingNoteDeletion.self, PendingBranchMove.self, PendingAttachmentImport.self,
            SyncStatus.self, CachedImageData.self, EntityPullCursor.self, CacheExcludedRootNote.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        return PersistenceManager(container: container)
    }

    func testATickIsSavedOnTheServerOverWhatTheServerHolds() async throws {
        let persistence = try inMemoryPersistence()
        let note = TestFixtures.noteResponse(id: "shop", title: "Shopping")
        try persistence.cacheNote(from: note, serverProfileId: profileId)
        try persistence.cacheNoteContent("shop", content: Data("<p>Old copy</p>".utf8), serverProfileId: profileId)
        let client = MockTriliumClient()
        await client.setNoteResult("shop", .success(note))
        await client.setNoteContentResult("shop", .success(Data(Self.groceries.utf8)))
        let session = ShortcutSession(client: client, profileId: profileId, appState: nil)

        let bread = lines(Self.groceries)[2]
        try await NoteWidgetTodoSync.writeOnServer(toggle(bread, to: true), session: session, persistence: persistence)

        let saved = await client.updateNoteContentCalls
        XCTAssertEqual(saved.count, 1)
        let body = String(decoding: try XCTUnwrap(saved.first?.1), as: UTF8.self)
        XCTAssertEqual(lines(body).map(\.isChecked), [nil, true, true])
        let cached = try XCTUnwrap(persistence.fetchCachedNote(id: "shop", serverProfileId: profileId)?.readableContent)
        XCTAssertEqual(String(decoding: cached, as: UTF8.self), body, "the device's copy is what was saved")
        XCTAssertFalse(persistence.hasPendingNoteBodyUpload(noteId: "shop", serverProfileId: profileId))
    }

    func testOfflineTheTickWaitsOnTheDeviceToUpload() throws {
        let persistence = try inMemoryPersistence()
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "shop", title: "Shopping"), serverProfileId: profileId)
        try persistence.cacheNoteContent("shop", content: Data(Self.groceries.utf8), serverProfileId: profileId)

        NoteWidgetTodoSync.writeOnDevice(toggle(lines(Self.groceries)[2], to: true), persistence: persistence)

        XCTAssertTrue(persistence.hasPendingNoteBodyUpload(noteId: "shop", serverProfileId: profileId))
        let queued = try XCTUnwrap(persistence.readablePendingNoteBody(noteId: "shop", serverProfileId: profileId))
        XCTAssertEqual(lines(String(decoding: queued, as: UTF8.self)).map(\.isChecked), [nil, true, true])
    }
}
