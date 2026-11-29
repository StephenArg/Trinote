import XCTest
@testable import Trinote

/// Protected notes stored on the phone the way Trilium stores them (encrypted with its data key), readable only while
/// the key is in memory; queued edits, pictures and remembered titles too; and unlocking offline with the password.
@MainActor
final class ProtectedNotesStorageTests: XCTestCase {
    private let profileId = "protected-storage-test-server"
    private var persistence: PersistenceManager { PersistenceManager.shared }
    private lazy var policy = CacheExclusionPolicy()
    private var appState: AppState?

    // Made with Trilium's own algorithm (see TriliumCryptoTests).
    private let password = "correct horse battery staple ✓"
    private let derivedKeySalt = "VN+lgztnaRB9iZ7jH7U4ssiw7N1uU5KE0NA63xcJRzQ="
    private let encryptedDataKey = "zy91FSaG9csgmLQh5/AmYszGE7fUucCUh/xxRzgV71IIM0PzONJ10ceo2VcUZz2PJsrs/azxEksN57eosjcRJw=="
    private let dataKeyHex = "68349e4cbc1223e7792bf1dd6bc2b2dd1070006fa7ee81084fda915486ca1e7b"
    private let encryptedTitle = "vP+o40na+lqka2eW/lxYI1428yizlulvoHtjZdNr51dfMsYipBKd/tycGC8iz5ew"
    private let title = "Secret title ✓"
    private let encryptedBody = "oq8biCwFD34UfIcAGfSa/N5d60VLNJh//eug7zGpE1b9NOgrISi8Z4CjH7qnyDTDlpzMuOccCqhGox9iusWFdw=="
    private let body = "<p>Body of a protected note</p>"

    private var dataKey: Data {
        var bytes = [UInt8]()
        var index = dataKeyHex.startIndex
        while index < dataKeyHex.endIndex {
            let next = dataKeyHex.index(index, offsetBy: 2)
            bytes.append(UInt8(dataKeyHex[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }

    override func tearDown() async throws {
        ProtectedNotesKey.shared.forget()
        ProtectedNotesKeyMaterial.remove(profileId: profileId)
        ProtectedNotesSessionKey.remove(profileId: profileId)
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        appState = nil
        try await super.tearDown()
    }

    private func waitForStore() async throws {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        ProtectedNotesKey.shared.forget()
    }

    private func unlockKey() {
        ProtectedNotesKey.shared.unlock(dataKey: dataKey, password: password, profileId: profileId)
    }

    private func cacheNote(_ id: String, title: String, isProtected: Bool) throws {
        try persistence.cacheNoteIfAllowed(
            from: TestFixtures.noteResponse(id: id, title: title, isProtected: isProtected),
            serverProfileId: profileId,
            policy: policy
        )
    }

    private func cached(_ id: String) throws -> CachedNote {
        try XCTUnwrap(persistence.fetchCachedNote(id: id, serverProfileId: profileId))
    }

    // MARK: - Titles and bodies

    func testProtectedTitleAndBodyAreStoredEncryptedAndReadOnlyWithTheKey() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try persistence.cacheNoteContent("p1", content: Data("<p>secret</p>".utf8), serverProfileId: profileId)

        let note = try cached("p1")
        XCTAssertNotEqual(note.title, "Diary", "the title is stored encrypted")
        XCTAssertFalse(String(decoding: note.content ?? Data(), as: UTF8.self).contains("secret"), "the body is stored encrypted")
        XCTAssertEqual(note.readableTitle, "Diary")
        XCTAssertEqual(note.readableContent, Data("<p>secret</p>".utf8))

        ProtectedNotesKey.shared.forget()
        XCTAssertEqual(note.readableTitle, NoteItem.protectedTitlePlaceholder)
        XCTAssertNil(note.readableContent)
    }

    func testSyncedRowsAreKeptInTriliumsOwnForm() async throws {
        try await waitForStore()
        try cacheNote("p1", title: "", isProtected: true)
        let note = try cached("p1")
        note.title = encryptedTitle
        // As a synced blob row stores it (`CacheStore.storeBody(…, serverStoredForm: true)`).
        CacheStore.storeBody(Data(encryptedBody.utf8), in: note, utcDateModified: nil, contentBlobId: nil, serverStoredForm: true)

        XCTAssertNil(note.readableContent, "locked")
        unlockKey()
        XCTAssertEqual(note.readableTitle, title)
        XCTAssertEqual(note.readableContent, Data(body.utf8))
    }

    func testTheServersLockedPlaceholderKeepsTheStoredTitle() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try cacheNote("p1", title: CachedNote.serverLockedTitle, isProtected: true)
        XCTAssertEqual(try cached("p1").readableTitle, "Diary")
    }

    func testWithoutAKeyAProtectedBodyIsntStored() async throws {
        try await waitForStore()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try persistence.cacheNoteContent("p1", content: Data("<p>secret</p>".utf8), serverProfileId: profileId)
        let note = try cached("p1")
        XCTAssertNil(note.content)
        XCTAssertNil(note.contentFetchedAt, "it counts as not downloaded")
    }

    func testProtectingAndUnprotectingReStoresTheNote() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("n1", title: "Plain", isProtected: false)
        try persistence.cacheNoteContent("n1", content: Data("<p>text</p>".utf8), serverProfileId: profileId)

        try cacheNote("n1", title: "Plain", isProtected: true)
        let note = try cached("n1")
        XCTAssertNotEqual(note.title, "Plain")
        XCTAssertFalse(String(decoding: note.content ?? Data(), as: UTF8.self).contains("text"))
        XCTAssertEqual(note.readableContent, Data("<p>text</p>".utf8))

        try cacheNote("n1", title: "Plain", isProtected: false)
        XCTAssertEqual(note.title, "Plain")
        XCTAssertEqual(note.content, Data("<p>text</p>".utf8))
    }

    // MARK: - Queued edits, drafts, pictures, titles kept elsewhere

    func testQueuedEditsAndDraftsOfProtectedNotesAreEncrypted() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try persistence.upsertPendingNoteBodyUpload(noteId: "p1", body: Data("<p>edit</p>".utf8), mime: "text/html", serverProfileId: profileId)
        try persistence.upsertPendingNotePatch(noteId: "p1", title: "Renamed", serverProfileId: profileId)
        try persistence.saveDraft(noteId: "p1", content: "<p>draft</p>", serverProfileId: profileId)

        let upload = try XCTUnwrap(persistence.fetchPendingNoteBodyUploads(serverProfileId: profileId).first)
        let patch = try XCTUnwrap(persistence.fetchPendingNotePatches(serverProfileId: profileId).first)
        let draft = try XCTUnwrap(persistence.loadDraft(noteId: "p1", serverProfileId: profileId))
        XCTAssertTrue(upload.isEncrypted && patch.isEncrypted && draft.isEncrypted)
        XCTAssertNotEqual(upload.body, Data("<p>edit</p>".utf8))
        XCTAssertEqual(upload.readableBody, Data("<p>edit</p>".utf8))
        XCTAssertEqual(patch.readableTitle, "Renamed")
        XCTAssertEqual(draft.readableContent, "<p>draft</p>")

        ProtectedNotesKey.shared.forget()
        XCTAssertNil(upload.readableBody, "locked, the upload waits")
        XCTAssertNil(patch.readableTitle)
        XCTAssertNil(draft.readableContent)
    }

    func testANoteMadeUnderAProtectedNoteIsQueuedEncrypted() async throws {
        try await waitForStore()
        unlockKey()
        persistence.protectedSessionActive = true
        defer { persistence.protectedSessionActive = false }
        try cacheNote("vault", title: "Vault", isProtected: true)
        let made = try persistence.createOfflineChildNote(
            parentNoteId: "vault", title: "New secret", noteType: "text", mime: "text/html",
            initialContent: "<p>first</p>", serverProfileId: profileId
        )
        let note = try cached(made.noteId)
        XCTAssertNotEqual(note.title, "New secret")
        XCTAssertEqual(note.readableTitle, "New secret")
        let row = try XCTUnwrap(persistence.fetchPendingNoteCreations(serverProfileId: profileId).first { $0.localNoteId == made.noteId })
        XCTAssertTrue(row.isEncrypted)
        XCTAssertEqual(row.readableTitle, "New secret")
        XCTAssertEqual(row.readableInitialContent, "<p>first</p>")
    }

    func testPicturesOfProtectedNotesAreEncrypted() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("img", title: "Photo", isProtected: true)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        try persistence.cacheImage(entityId: "img", entityType: "notes", data: png, mime: "image/png", serverProfileId: profileId)
        let row = try XCTUnwrap(persistence.fetchCachedImage(entityId: "img", entityType: "notes", serverProfileId: profileId))
        XCTAssertTrue(row.isEncrypted)
        XCTAssertNotEqual(row.data, png)
        XCTAssertEqual(try persistence.cachedImageData(entityId: "img", entityType: "notes", serverProfileId: profileId), png)
        ProtectedNotesKey.shared.forget()
        XCTAssertNil(try persistence.cachedImageData(entityId: "img", entityType: "notes", serverProfileId: profileId))
    }

    func testRecentsKeepThePlaceholderAndShowTheTitleWhileUnlocked() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("p1", title: "Diary", isProtected: true)
        XCTAssertEqual(persistence.storableTitle("Diary", noteId: "p1", serverProfileId: profileId), NoteItem.protectedTitlePlaceholder)
        XCTAssertEqual(persistence.displayTitle(storedTitle: NoteItem.protectedTitlePlaceholder, noteId: "p1", serverProfileId: profileId), "Diary")
        ProtectedNotesKey.shared.forget()
        XCTAssertEqual(persistence.displayTitle(storedTitle: NoteItem.protectedTitlePlaceholder, noteId: "p1", serverProfileId: profileId), NoteItem.protectedTitlePlaceholder)
    }

    func testProtectedTitlesAreSearchableOnlyWhileUnlocked() async throws {
        try await waitForStore()
        unlockKey()
        try cacheNote("p1", title: "Holiday plans", isProtected: true)
        let store = CacheStore(context: persistence.container.mainContext)
        XCTAssertTrue(try store.fetchProtectedNoteIds(readableTitleContaining: "holiday", serverProfileId: profileId).contains("p1"))
        XCTAssertTrue(try store.fetchCachedNoteIds(titleContaining: "holiday", serverProfileId: profileId).isEmpty, "the stored title is encrypted")
        ProtectedNotesKey.shared.forget()
        XCTAssertTrue(try store.fetchProtectedNoteIds(readableTitleContaining: "holiday", serverProfileId: profileId).isEmpty)
    }

    // MARK: - First launch after the update

    func testReadableCopiesFromEarlierVersionsAreRemovedOnce() async throws {
        try await waitForStore()
        let defaults = UserDefaults(suiteName: "ProtectedNotesStorageTests-\(UUID().uuidString)")!
        try cacheNote("p1", title: "", isProtected: true)
        let note = try cached("p1")
        note.title = "Readable old title"
        note.content = Data("<p>old readable body</p>".utf8)
        note.contentFetchedAt = .now
        try persistence.recordRecentNote(noteId: "p1", title: "x", noteType: "text", serverProfileId: profileId)

        persistence.removeReadableProtectedCopiesIfNeeded(serverProfileId: profileId, defaults: defaults)
        XCTAssertEqual(note.title, "")
        XCTAssertNil(note.content)
        XCTAssertNil(note.contentFetchedAt)

        note.title = "written later"
        persistence.removeReadableProtectedCopiesIfNeeded(serverProfileId: profileId, defaults: defaults)
        XCTAssertEqual(note.title, "written later", "it runs once per server")
    }

    func testEditsQueuedBeforeEncryptionAreEncryptedAtUnlock() async throws {
        try await waitForStore()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try persistence.saveDraft(noteId: "p1", content: "<p>draft</p>", serverProfileId: profileId)
        XCTAssertNil(try persistence.loadDraft(noteId: "p1", serverProfileId: profileId), "without a key a protected draft isn't kept")
        try persistence.upsertPendingNoteBodyUpload(noteId: "p1", body: Data("<p>edit</p>".utf8), mime: "text/html", serverProfileId: profileId)
        XCTAssertEqual(try persistence.fetchPendingNoteBodyUploads(serverProfileId: profileId).first?.isEncrypted, false)

        unlockKey()
        persistence.encryptQueuedProtectedEdits(serverProfileId: profileId)
        let upload = try XCTUnwrap(persistence.fetchPendingNoteBodyUploads(serverProfileId: profileId).first)
        XCTAssertTrue(upload.isEncrypted)
        XCTAssertEqual(upload.readableBody, Data("<p>edit</p>".utf8))
    }

    // MARK: - Unlocking offline

    func testOfflineUnlockOpensTheKeyWithThePassword() async throws {
        try await waitForStore()
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        self.appState = appState

        do {
            try await appState.unlockProtectedNotes(password: password)
            XCTFail("nothing to open with yet")
        } catch {
            XCTAssertEqual(error as? AppState.ProtectedUnlockFailure, .needsConnectionFirst)
        }

        ProtectedNotesKeyMaterial.save(
            ProtectedNotesKeyMaterial(encryptedDataKey: encryptedDataKey, passwordDerivedKeySalt: derivedKeySalt),
            profileId: profileId
        )
        do {
            try await appState.unlockProtectedNotes(password: "wrong password")
            XCTFail("a wrong password must not unlock")
        } catch {
            XCTAssertEqual(error as? AppState.ProtectedUnlockFailure, .wrongPassword)
        }
        XCTAssertFalse(appState.protectedSessionActive)

        try await appState.unlockProtectedNotes(password: password)
        XCTAssertTrue(appState.protectedSessionActive)
        XCTAssertFalse(appState.serverProtectedSessionOpen, "offline, only the phone is unlocked")
        XCTAssertEqual(ProtectedNotesKey.shared.currentKey, dataKey)
        XCTAssertEqual(ProtectedNotesKey.shared.rememberedPassword(profileId: profileId), password)

        appState.protectedSessionActive = false
        XCTAssertNil(ProtectedNotesKey.shared.currentKey, "locking forgets the key")
        XCTAssertNil(ProtectedNotesKey.shared.rememberedPassword(profileId: profileId))
    }

    func testUnlockingOnlineSendsProtectedEditsThatWaited() async throws {
        try await waitForStore()
        let mock = MockTriliumClient()
        await mock.setNoteResult("p1", .success(TestFixtures.noteResponse(id: "p1", title: "Diary", isProtected: true)))
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        appState.client = mock
        appState.isAuthenticated = true
        self.appState = appState
        for _ in 0..<40 where !appState.isOnline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(appState.isOnline, "sending needs a connection")

        // Edited offline while unlocked, then locked: the edit waits, encrypted.
        unlockKey()
        try cacheNote("p1", title: "Diary", isProtected: true)
        try persistence.upsertPendingNoteBodyUpload(noteId: "p1", body: Data("<p>offline edit</p>".utf8), mime: "text/html", serverProfileId: profileId)
        ProtectedNotesKey.shared.forget()
        ProtectedNotesKeyMaterial.save(
            ProtectedNotesKeyMaterial(encryptedDataKey: encryptedDataKey, passwordDerivedKeySalt: derivedKeySalt),
            profileId: profileId
        )

        try await appState.unlockProtectedNotes(password: password)
        for _ in 0..<60 {
            if await !mock.updateNoteContentCalls.isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let sent = await mock.updateNoteContentCalls
        XCTAssertEqual(sent.first?.0, "p1")
        XCTAssertEqual(sent.first?.1, Data("<p>offline edit</p>".utf8), "the readable edit goes to the server")
    }

    func testSyncedPasswordOptionsAreRead() throws {
        let json = """
        {"entityChanges":[
          {"entityChange":{"entityName":"options","entityId":"encryptedDataKey","id":5},"entity":{"name":"encryptedDataKey","value":"abc","isSynced":1}},
          {"entityChange":{"entityName":"options","entityId":"theme","id":6},"entity":{"name":"theme","value":"dark","isSynced":1}}
        ],"lastEntityChangeId":6,"outstandingPullCount":0}
        """
        let pull = try SyncPullResponse.parseFromChanged(jsonData: Data(json.utf8))
        XCTAssertEqual(pull.options.compactMap { $0["name"] as? String }, ["encryptedDataKey", "theme"])
        XCTAssertTrue(ProtectedNotesKeyMaterial.optionNames.contains("encryptedDataKey"))
        XCTAssertFalse(ProtectedNotesKeyMaterial.optionNames.contains("theme"))
    }
}
