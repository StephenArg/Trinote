import XCTest
@testable import Trinote

/// Shortcuts: Append to Note, Add to Today's Journal in a workspace, and the note picker.
final class AppendToNoteTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppendToNoteTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeQueue() -> JournalCaptureQueue {
        JournalCaptureQueue(fileURL: directory.appendingPathComponent("captures.json"))
    }

    private func noteEntry(_ text: String, to noteId: String) -> JournalCapture.Entry {
        JournalCapture.Entry(text: text, addTime: false, profileId: "p1", targetNoteId: noteId, targetTitle: "Groceries")
    }

    private func mock(note noteId: String, type: String = "text", protected: Bool = false, body: String = "<p>Milk</p>") async -> MockTriliumClient {
        let mock = MockTriliumClient()
        await mock.setNoteResult(noteId, .success(TestFixtures.noteResponse(id: noteId, title: "Groceries", type: type, isProtected: protected)))
        await mock.setNoteContentResult(noteId, .success(Data(body.utf8)))
        return mock
    }

    // MARK: - Queue file

    func testQueueFileFromBeforeTargetsStillReads() async throws {
        let file = directory.appendingPathComponent("captures.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = """
        [{"id":"\(UUID().uuidString)","text":"Old thought","addTime":false,"capturedAt":0,"isoDay":"2026-10-22","timeZoneIdentifier":"UTC","profileId":"p1"}]
        """
        try Data(old.utf8).write(to: file)
        let pending = await JournalCaptureQueue(fileURL: file).pending(profileId: "p1")
        XCTAssertEqual(pending.count, 1)
        XCTAssertNil(pending.first?.targetNoteId)
        XCTAssertNil(pending.first?.workspaceNoteId)
    }

    // MARK: - Append to Note

    func testAppendsToTheEndOfTheNote() async throws {
        let queue = makeQueue()
        let entry = noteEntry("Eggs", to: "n1")
        try await queue.enqueue(entry)
        let client = await mock(note: "n1")
        let result = await queue.flush(client: client, profileId: "p1", protectedSessionActive: false)
        XCTAssertEqual(result.written[entry.id]?.noteId, "n1")
        let written = ShortcutTestSupport.written(await client.updateNoteContentCalls)
        XCTAssertEqual(written, ["<p>Milk</p><p>Eggs</p>"])
        let pending = await queue.count(profileId: "p1")
        XCTAssertEqual(pending, 0)
        let remembered = await queue.writtenNote(for: entry.id)
        XCTAssertEqual(remembered?.noteId, "n1")
    }

    func testNonTextNoteIsRefused() async throws {
        let queue = makeQueue()
        let entry = noteEntry("Eggs", to: "n1")
        try await queue.enqueue(entry)
        let result = await queue.flush(client: await mock(note: "n1", type: "code"), profileId: "p1", protectedSessionActive: false)
        XCTAssertEqual(result.failed[entry.id], .noteNotText)
    }

    func testMissingNoteIsRefused() async throws {
        let queue = makeQueue()
        let entry = noteEntry("Eggs", to: "gone")
        try await queue.enqueue(entry)
        let client = MockTriliumClient()
        await client.setNoteResult("gone", .failure(APIError.notFound("gone")))
        let result = await queue.flush(client: client, profileId: "p1", protectedSessionActive: false)
        XCTAssertEqual(result.failed[entry.id], .noteNotFound)
    }

    func testProtectedNoteWaitsForUnlock() async throws {
        let queue = makeQueue()
        let entry = noteEntry("Secret", to: "n1")
        try await queue.enqueue(entry)
        let client = await mock(note: "n1", protected: true)
        let locked = await queue.flush(client: client, profileId: "p1", protectedSessionActive: false)
        XCTAssertEqual(locked.stoppedBy, .noteProtected)
        XCTAssertTrue(ShortcutError.noteProtected.keepsJournalCapture)
        let waiting = await queue.count(profileId: "p1")
        XCTAssertEqual(waiting, 1)
        let updatesWhileLocked = await client.updateNoteContentCalls
        XCTAssertTrue(updatesWhileLocked.isEmpty)

        let unlocked = await queue.flush(client: client, profileId: "p1", protectedSessionActive: true)
        XCTAssertEqual(unlocked.written[entry.id]?.noteId, "n1")
    }

    // MARK: - Workspace journal

    @MainActor
    private func requirePersistence() async throws {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
    }

    func testWorkspaceJournalUsesItsOwnCalendar() async throws {
        try await requirePersistence()
        let client = MockTriliumClient()
        await client.setSearchNoteIdsValue(["wsJournal"])
        let entry = JournalCapture.Entry(text: "Standup", addTime: false, profileId: "append-ws-test", workspaceNoteId: "ws1")
        _ = try await JournalCapture.append(entry, client: client, protectedSessionActive: false)
        let roots = await client.getOrCreateDayNoteCalendarRoots
        XCTAssertEqual(roots, ["wsJournal"])
    }

    func testWorkspaceWithoutJournalUsesTheMainOne() async throws {
        try await requirePersistence()
        let client = MockTriliumClient()
        let entry = JournalCapture.Entry(text: "Standup", addTime: false, profileId: "append-ws-test", workspaceNoteId: "ws1")
        _ = try await JournalCapture.append(entry, client: client, protectedSessionActive: false)
        let roots = await client.getOrCreateDayNoteCalendarRoots
        XCTAssertEqual(roots, [nil])
    }
}

/// The Note picker of Append to Note.
@MainActor
final class ShortcutNotePickerTests: XCTestCase {
    private let profileId = "note-picker-test-server"
    private var persistence: PersistenceManager { PersistenceManager.shared }
    private lazy var policy = CacheExclusionPolicy()

    override func tearDown() async throws {
        if PersistenceManager.isInitialized {
            try? persistence.clearCache(for: profileId)
        }
        try await super.tearDown()
    }

    private func cache(_ id: String, title: String, type: String = "text", under parent: String) throws {
        let response = TestFixtures.noteResponse(id: id, title: title, type: type, parentNoteIds: [parent])
        try persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
        _ = persistence.upsertBranchForFullSync(
            TestFixtures.branchResponse(branchId: "b_\(parent)_\(id)", noteId: id, parentNoteId: parent, notePosition: 10),
            existing: nil, serverProfileId: profileId
        )
    }

    func testMatchesTextNotesInTheWorkspaceAndExactIds() async throws {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        try cache("home", title: "Home", under: "root")
        try cache("work", title: "Work", under: "root")
        try cache("homeList", title: "Shopping list", under: "home")
        try cache("homeCode", title: "Shopping script", type: "code", under: "home")
        try cache("workList", title: "Shopping budget", under: "work")
        try persistence.commitBatch()

        let all = ShortcutNotePicker.notes(matching: "Shopping", workspaceNoteId: nil, profileId: profileId).map(\.id)
        XCTAssertEqual(Set(all), ["homeList", "workList"], "code notes are left out")

        let home = ShortcutNotePicker.notes(matching: "Shopping", workspaceNoteId: "home", profileId: profileId)
        XCTAssertEqual(home.map(\.id), ["homeList"])
        XCTAssertEqual(home.first?.location, "Home")

        let byId = ShortcutNotePicker.notes(matching: "workList", workspaceNoteId: nil, profileId: profileId)
        XCTAssertEqual(byId.map(\.id), ["workList"])
    }
}
