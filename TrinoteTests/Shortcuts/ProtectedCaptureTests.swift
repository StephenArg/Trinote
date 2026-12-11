import XCTest
@testable import Trinote

/// Shortcuts text for protected notes while protected notes are locked: no readable day note is made in a protected
/// journal, waiting captures don't hold up other notes, and waiting text is sealed to the document password.

/// A data key that tests can set and clear, as unlocking and locking do.
private final class DataKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var key: Data?

    var value: Data? {
        get { lock.withLock { key } }
        set { lock.withLock { key = newValue } }
    }
}

private func randomKey() -> Data {
    Data((0..<32).map { _ in UInt8.random(in: 0...255) })
}

// MARK: - Day note in a protected journal

final class ProtectedJournalDayNoteTests: XCTestCase {
    private let day = "2026-10-22"

    /// A main journal `cal` with October's month note `m10` and 2026's year note `y26`, and no note for the day yet.
    private func journalWithoutTheDay(protected protectedIds: Set<String>) async -> MockTriliumClient {
        let mock = MockTriliumClient()
        await mock.setSearchNoteIds(["cal"], forQuery: "#calendarRoot")
        await mock.setSearchNoteIds([], forQuery: "#dateNote=\"\(day)\"")
        await mock.setSearchNoteIds(["m10"], forQuery: "#monthNote=\"2026-10\"")
        await mock.setSearchNoteIds(["y26"], forQuery: "#yearNote=\"2026\"")
        for id in ["cal", "m10", "y26"] {
            await mock.setNoteResult(id, .success(TestFixtures.noteResponse(id: id, isProtected: protectedIds.contains(id))))
        }
        await mock.setDayNote(NoteIdTitle(noteId: "d22", title: "22", isProtected: false, type: "text"))
        return mock
    }

    func testLockedCaptureDoesNotMakeAReadableDayNoteUnderAProtectedMonth() async throws {
        let mock = await journalWithoutTheDay(protected: ["m10"])
        do {
            _ = try await JournalCapture.append(ShortcutTestSupport.entry("Secret"), client: mock, protectedSessionActive: false)
            XCTFail("expected journalNoteProtected")
        } catch {
            XCTAssertEqual(error as? ShortcutError, .journalNoteProtected)
        }
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertTrue(dayCalls.isEmpty, "the server must not be asked to make the day note while locked")
        let writes = await mock.updateNoteContentCalls
        XCTAssertTrue(writes.isEmpty)
    }

    func testAProtectedYearOrJournalCountsToo() async throws {
        for protectedId in ["y26", "cal"] {
            let mock = await journalWithoutTheDay(protected: [protectedId])
            let wouldBe = try await JournalCapture.dayNoteWouldBeMadeInProtectedJournal(day: day, calendarRootId: nil, client: mock)
            XCTAssertTrue(wouldBe, "protected: \(protectedId)")
        }
    }

    func testUnprotectedJournalMakesTheDayNoteAsBefore() async throws {
        let mock = await journalWithoutTheDay(protected: [])
        let note = try await JournalCapture.append(ShortcutTestSupport.entry("Hello"), client: mock, protectedSessionActive: false)
        XCTAssertEqual(note.noteId, "d22")
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(dayCalls, [day])
    }

    func testAnExistingDayNoteIsLeftToItsOwnProtection() async throws {
        let mock = await journalWithoutTheDay(protected: ["m10", "y26", "cal"])
        await mock.setSearchNoteIds(["d22"], forQuery: "#dateNote=\"\(day)\"")
        _ = try await JournalCapture.append(ShortcutTestSupport.entry("Hello"), client: mock, protectedSessionActive: false)
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(dayCalls, [day])
        let looked = await mock.getNoteCalls
        XCTAssertTrue(looked.isEmpty, "the month, year and journal aren't looked at once the day note exists")
    }

    func testUnlockedCaptureSkipsTheCheck() async throws {
        let mock = await journalWithoutTheDay(protected: ["m10"])
        _ = try await JournalCapture.append(ShortcutTestSupport.entry("Hello"), client: mock, protectedSessionActive: true)
        let searches = await mock.searchCalls
        XCTAssertTrue(searches.isEmpty)
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(dayCalls, [day])
    }

    func testAWorkspaceJournalIsCheckedByItself() async throws {
        let mock = MockTriliumClient()
        await mock.setNoteResult("wsCal", .success(TestFixtures.noteResponse(id: "wsCal", isProtected: true)))
        let wouldBe = try await JournalCapture.dayNoteWouldBeMadeInProtectedJournal(day: day, calendarRootId: "wsCal", client: mock)
        XCTAssertTrue(wouldBe)
        let searches = await mock.searchCalls
        XCTAssertFalse(searches.contains("#calendarRoot"), "a given journal isn't looked up")
    }

    func testOfflineDuringTheCheckKeepsTheCapture() async throws {
        let mock = await journalWithoutTheDay(protected: [])
        await mock.setNoteResult("m10", .failure(URLError(.notConnectedToInternet)))
        do {
            _ = try await JournalCapture.append(ShortcutTestSupport.entry("Hello"), client: mock, protectedSessionActive: false)
            XCTFail("expected the connection error")
        } catch {
            XCTAssertEqual(ShortcutError.from(error), .offline)
        }
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertTrue(dayCalls.isEmpty)
    }

    func testARefusalDuringTheCheckLeavesItToTheServer() async throws {
        let mock = await journalWithoutTheDay(protected: [])
        await mock.setNoteResult("m10", .failure(APIError.unknown("refused")))
        _ = try await JournalCapture.append(ShortcutTestSupport.entry("Hello"), client: mock, protectedSessionActive: false)
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(dayCalls, [day])
    }

    func testNoJournalYetMakesOneAsBefore() async throws {
        let mock = MockTriliumClient()
        let wouldBe = try await JournalCapture.dayNoteWouldBeMadeInProtectedJournal(day: day, calendarRootId: nil, client: mock)
        XCTAssertFalse(wouldBe)
    }
}

// MARK: - Waiting captures and other notes

final class ProtectedCaptureFlushTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProtectedCaptureFlushTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeQueue(store: CaptureSeal.Store = .inMemory(), key: DataKeyBox = DataKeyBox()) -> JournalCaptureQueue {
        JournalCaptureQueue(fileURL: directory.appendingPathComponent("captures.json"), sealStore: store, dataKey: { key.value })
    }

    private func noteEntry(_ text: String, to noteId: String) -> JournalCapture.Entry {
        JournalCapture.Entry(text: text, addTime: false, profileId: "p1", targetNoteId: noteId, targetTitle: "Note")
    }

    private func setNote(_ mock: MockTriliumClient, _ noteId: String, protected: Bool) async {
        await mock.setNoteResult(noteId, .success(TestFixtures.noteResponse(id: noteId, title: "Note", isProtected: protected)))
        await mock.setNoteContentResult(noteId, .success(Data()))
    }

    func testAProtectedJournalDoesNotHoldUpAnotherNote() async throws {
        let queue = makeQueue()
        let journal = ShortcutTestSupport.entry("Private")
        let groceries = noteEntry("Eggs", to: "n1")
        try await queue.enqueue(journal)
        try await queue.enqueue(groceries)
        let mock = MockTriliumClient()
        await mock.setDayNote(NoteIdTitle(noteId: "d22", title: "22", isProtected: true, type: "text"))
        await setNote(mock, "n1", protected: false)

        let result = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: false)

        XCTAssertEqual(result.waiting[journal.id], .journalNoteProtected)
        XCTAssertEqual(result.written[groceries.id]?.noteId, "n1")
        XCTAssertEqual(result.stoppedBy, .journalNoteProtected)
        let pending = await queue.pending(profileId: "p1")
        XCTAssertEqual(pending.map(\.id), [journal.id])
    }

    func testCapturesForAWaitingJournalKeepTheirOrder() async throws {
        let queue = makeQueue()
        let first = ShortcutTestSupport.entry("Monday", at: ShortcutTestSupport.date(2026, 10, 21))
        let second = ShortcutTestSupport.entry("Tuesday", at: ShortcutTestSupport.date(2026, 10, 22))
        try await queue.enqueue(first)
        try await queue.enqueue(second)
        let mock = MockTriliumClient()
        await mock.setDayNoteResult(.success(NoteIdTitle(noteId: "d21", title: "21", isProtected: true, type: "text")), forDay: "2026-10-21")
        await mock.setDayNoteResult(.success(NoteIdTitle(noteId: "d22", title: "22", isProtected: false, type: "text")), forDay: "2026-10-22")

        let result = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: false)

        XCTAssertEqual(result.waiting[first.id], .journalNoteProtected)
        XCTAssertEqual(result.waiting[second.id], .journalNoteProtected)
        let dayCalls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(dayCalls, ["2026-10-21"], "Tuesday waits behind Monday")
        let writes = await mock.updateNoteContentCalls
        XCTAssertTrue(writes.isEmpty)
    }

    func testOfflineStillStopsEverything() async throws {
        let queue = makeQueue()
        let secret = noteEntry("Secret", to: "p")
        let journal = ShortcutTestSupport.entry("Hello")
        let later = noteEntry("Eggs", to: "n1")
        try await queue.enqueue(secret)
        try await queue.enqueue(journal)
        try await queue.enqueue(later)
        let mock = MockTriliumClient()
        await setNote(mock, "p", protected: true)
        await setNote(mock, "n1", protected: false)
        await mock.setDayNoteResult(.failure(URLError(.notConnectedToInternet)), forDay: journal.isoDay)

        let result = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: false)

        XCTAssertEqual(result.waiting[secret.id], .noteProtected)
        XCTAssertEqual(result.stoppedBy, .offline)
        XCTAssertNil(result.written[later.id], "nothing after the connection failed is tried")
        let count = await queue.count(profileId: "p1")
        XCTAssertEqual(count, 3)
    }

    @MainActor
    func testTheShortcutReportsItsOwnCapturesReason() async throws {
        let queue = makeQueue()
        let journal = ShortcutTestSupport.entry("Private")
        let note = noteEntry("Secret", to: "p")
        try await queue.enqueue(journal)
        try await queue.enqueue(note)
        let mock = MockTriliumClient()
        await mock.setDayNote(NoteIdTitle(noteId: "d22", title: "22", isProtected: true, type: "text"))
        await setNote(mock, "p", protected: true)

        let (outcome, _) = try await JournalShortcut.write(note, client: mock, protectedSessionActive: false, queue: queue)

        XCTAssertEqual(outcome, .savedOnDevice(.noteProtected))
    }

    func testSavedMessageForAProtectedNoteNamesTheUnlock() {
        let message = String(localized: AppendToNoteIntent.savedOnDeviceMessage(.noteProtected, title: "Diary"))
        let offline = String(localized: AppendToNoteIntent.savedOnDeviceMessage(.offline, title: "Diary"))
        XCTAssertNotEqual(message, offline)
        XCTAssertTrue(message.contains("Diary"))
    }
}

// MARK: - Sealing

final class CaptureSealTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CaptureSealTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testSealedTextOpensOnlyWithTheDataKey() throws {
        let store = CaptureSeal.Store.inMemory()
        let key = randomKey()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: key, store: store)
        let text = "Line one\n\nLine two – with “quotes” and 🙂"

        let sealed = try XCTUnwrap(CaptureSeal.seal(text, profileId: "p1", store: store))

        XCTAssertFalse(sealed.contains("Line"))
        XCTAssertEqual(CaptureSeal.open(sealed, dataKey: key), text)
        XCTAssertNil(CaptureSeal.open(sealed, dataKey: nil), "locked")
        XCTAssertNil(CaptureSeal.open(sealed, dataKey: randomKey()), "another document's key")
    }

    func testTextSealedOnOneDeviceOpensOnAnother() throws {
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let oldPhone = CaptureSeal.Store.inMemory()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: key, store: oldPhone)
        let sealed = try XCTUnwrap(CaptureSeal.seal("Moved", profileId: "p1", store: oldPhone))

        // The new phone has never stored anything: unlocking with the same document is enough.
        XCTAssertEqual(CaptureSeal.open(sealed, dataKey: key), "Moved")
        let newPhone = CaptureSeal.Store.inMemory()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: key, store: newPhone)
        XCTAssertEqual(newPhone.load("p1"), oldPhone.load("p1"), "the same key on every device")
    }

    func testEachSealDiffers() throws {
        let store = CaptureSeal.Store.inMemory()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: randomKey(), store: store)
        let first = try XCTUnwrap(CaptureSeal.seal("Same", profileId: "p1", store: store))
        let second = try XCTUnwrap(CaptureSeal.seal("Same", profileId: "p1", store: store))
        XCTAssertNotEqual(first, second)
    }

    func testNoPublicKeyWithoutTheDataKey() {
        let store = CaptureSeal.Store.inMemory()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: nil, store: store)
        XCTAssertNil(store.load("p1"))
        XCTAssertNil(CaptureSeal.seal("Text", profileId: "p1", store: store), "stored as typed, as before")
    }

    func testThePublicKeyFollowsTheDataKey() throws {
        let store = CaptureSeal.Store.inMemory()
        let first = randomKey()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: first, store: store)
        let noted = store.load("p1")
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: first, store: store)
        XCTAssertEqual(store.load("p1"), noted, "the same document keeps its key")

        let second = randomKey()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: second, store: store)
        XCTAssertNotEqual(store.load("p1"), noted)
        let sealed = try XCTUnwrap(CaptureSeal.seal("Now", profileId: "p1", store: store))
        XCTAssertEqual(CaptureSeal.open(sealed, dataKey: second), "Now")
    }

    func testSealedEntriesSurviveTheQueueFile() async throws {
        let store = CaptureSeal.Store.inMemory()
        let key = randomKey()
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: key, store: store)
        var entry = ShortcutTestSupport.entry("")
        entry.sealedText = try XCTUnwrap(CaptureSeal.seal("Secret", profileId: "p1", store: store))
        let file = directory.appendingPathComponent("captures.json")
        try await JournalCaptureQueue(fileURL: file, sealStore: store).enqueue(entry)

        let reloaded = await JournalCaptureQueue(fileURL: file, sealStore: store, dataKey: { key }).pending(profileId: "p1")

        XCTAssertEqual(reloaded, [entry])
        let raw = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(raw.contains("Secret"))
    }

    func testAQueueFileFromBeforeSealingStillReads() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("captures.json")
        let old = """
        [{"id":"\(UUID().uuidString)","text":"Old thought","addTime":false,"capturedAt":0,"isoDay":"2026-10-22","timeZoneIdentifier":"UTC","profileId":"p1","targetNoteId":"n1","targetTitle":"Note"}]
        """
        try Data(old.utf8).write(to: file)
        let pending = await JournalCaptureQueue(fileURL: file, sealStore: .inMemory()).pending(profileId: "p1")
        XCTAssertEqual(pending.first?.text, "Old thought")
        XCTAssertNil(pending.first?.sealedText)
    }
}

final class SealedCaptureFlushTests: XCTestCase {
    private var directory: URL!
    private let store = CaptureSeal.Store.inMemory()
    private let key = randomKey()
    private let unlocked = DataKeyBox()

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SealedCaptureFlushTests-\(UUID().uuidString)")
        CaptureSeal.rememberPublicKey(profileId: "p1", dataKey: key, store: store)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeQueue() -> JournalCaptureQueue {
        JournalCaptureQueue(fileURL: directory.appendingPathComponent("captures.json"), sealStore: store, dataKey: { [unlocked] in unlocked.value })
    }

    private func protectedNote(_ noteId: String = "p") async -> MockTriliumClient {
        let mock = MockTriliumClient()
        await mock.setNoteResult(noteId, .success(TestFixtures.noteResponse(id: noteId, title: "Diary", isProtected: true)))
        await mock.setNoteContentResult(noteId, .success(Data("<p>Before</p>".utf8)))
        return mock
    }

    private func sealedEntry(_ text: String, to noteId: String = "p") throws -> JournalCapture.Entry {
        var entry = JournalCapture.Entry(text: "", addTime: false, profileId: "p1", targetNoteId: noteId, targetTitle: "Diary")
        entry.sealedText = try XCTUnwrap(CaptureSeal.seal(text, profileId: "p1", store: store))
        return entry
    }

    func testSealedTextWaitsWhileLockedAndGoesInOnceUnlocked() async throws {
        let queue = makeQueue()
        let entry = try sealedEntry("Secret")
        try await queue.enqueue(entry)
        let mock = await protectedNote()

        let locked = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: false)
        XCTAssertEqual(locked.waiting[entry.id], .noteProtected)
        let writesWhileLocked = await mock.updateNoteContentCalls
        XCTAssertTrue(writesWhileLocked.isEmpty)
        let hidden = await queue.readableText(of: entry)
        XCTAssertNil(hidden)

        unlocked.value = key
        let opened = await queue.readableText(of: entry)
        XCTAssertEqual(opened, "Secret")
        let result = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: true)
        XCTAssertEqual(result.written[entry.id]?.noteId, "p")
        let writes = await mock.updateNoteContentCalls
        XCTAssertEqual(ShortcutTestSupport.written(writes), ["<p>Before</p><p>Secret</p>"])
    }

    func testTextWaitingForAnUnlockIsSealedByTheFlush() async throws {
        let queue = makeQueue()
        let entry = JournalCapture.Entry(text: "Secret", addTime: false, profileId: "p1", targetNoteId: "p", targetTitle: "Diary")
        try await queue.enqueue(entry)

        _ = await queue.flush(client: await protectedNote(), profileId: "p1", protectedSessionActive: false)

        let stored = await queue.entry(id: entry.id)
        let waiting = try XCTUnwrap(stored)
        XCTAssertTrue(waiting.isSealed)
        XCTAssertEqual(waiting.text, "")
        let raw = try String(contentsOf: directory.appendingPathComponent("captures.json"), encoding: .utf8)
        XCTAssertFalse(raw.contains("Secret"))
    }

    func testTextForAnUnprotectedNoteIsNotSealed() async throws {
        let queue = makeQueue()
        let entry = JournalCapture.Entry(text: "Eggs", addTime: false, profileId: "p1", targetNoteId: "n1", targetTitle: "Groceries")
        try await queue.enqueue(entry)
        let mock = MockTriliumClient()
        await mock.setNoteResult("n1", .failure(URLError(.notConnectedToInternet)))

        _ = await queue.flush(client: mock, profileId: "p1", protectedSessionActive: false)

        let stored = await queue.entry(id: entry.id)
        let waiting = try XCTUnwrap(stored)
        XCTAssertFalse(waiting.isSealed, "offline text for an unprotected note goes in without an unlock")
        XCTAssertEqual(waiting.text, "Eggs")
    }

    func testSealedTextAnotherDocumentsKeyCannotOpenIsMarked() async throws {
        let queue = makeQueue()
        let entry = try sealedEntry("Secret")
        try await queue.enqueue(entry)
        unlocked.value = randomKey()

        let result = await queue.flush(client: await protectedNote(), profileId: "p1", protectedSessionActive: true)

        XCTAssertEqual(result.failed[entry.id], .sealedTextUnreadable)
        let marked = await queue.entry(id: entry.id)
        XCTAssertNotNil(marked?.lastError)
    }
}
