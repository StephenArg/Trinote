import XCTest
@testable import Trinote

/// Uploading queued note bodies (`AppState.flushPendingNoteBodyUploadsIfPossible`): an upload cut off before its reply,
/// a real conflict, a note deleted on the server, a note made offline, and a failed upload (issue #26); and queued
/// bodies and renames for a note the server keeps read-only.
/// Uses the app's shared store under a server id of its own, cleared after each test.
@MainActor
final class PendingNoteBodyFlushTests: XCTestCase {
    private let profileId = "body-flush-test-server"
    /// Older than the mock server's `utcDateModified` (`TestFixtures.noteResponse`), so the server looks changed since.
    private let staleBase = "2024-01-01T00:00:00.000Z"
    private var appState: AppState!
    private var client: MockTriliumClient!
    private var wasConnected = false

    override func setUp() async throws {
        try await super.setUp()
        // `AppState` reads the app's shared store, which the test host creates at launch.
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        let client = MockTriliumClient()
        appState.client = client
        self.appState = appState
        self.client = client
        wasConnected = NetworkMonitor.shared.isConnected
        NetworkMonitor.shared.isConnected = true
    }

    override func tearDown() async throws {
        NetworkMonitor.shared.isConnected = wasConnected
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        appState = nil
        client = nil
        try await super.tearDown()
    }

    private func queue(_ noteId: String, _ body: String, base: String? = nil, writtenOn: String? = nil) throws {
        try PersistenceManager.shared.upsertPendingNoteBodyUpload(
            noteId: noteId,
            body: Data(body.utf8),
            mime: "text/html",
            serverProfileId: profileId,
            baseUtcDateModified: base,
            baseBlobId: writtenOn.map { TriliumBlobId.of(Data($0.utf8)) }
        )
    }

    private func queuedNoteIds() -> [String] {
        ((try? PersistenceManager.shared.fetchPendingNoteBodyUploads(serverProfileId: profileId)) ?? []).map(\.noteId)
    }

    private func uploadedNoteIds() async -> [String] {
        await client.updateNoteContentCalls.map(\.0)
    }

    func testUploadThatLandedBeforeItsReplyIsNotCopied() async throws {
        // The app was killed after the server took the body but before it heard back.
        try queue("landed", "<p>edited</p>", base: staleBase)
        await client.setNoteContentResult("landed", .success(Data("<p>edited</p>".utf8)))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let copies = await client.createNoteCalls
        XCTAssertTrue(copies.isEmpty, "no conflict copy for our own upload")
        let uploaded = await uploadedNoteIds()
        XCTAssertTrue(uploaded.isEmpty, "the server already has it")
        XCTAssertEqual(queuedNoteIds(), [])
    }

    func testRealConflictSavesACopy() async throws {
        try queue("conflict", "<p>edited here</p>", base: staleBase)
        await client.setNoteContentResult("conflict", .success(Data("<p>edited elsewhere</p>".utf8)))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let copies = await client.createNoteCalls
        XCTAssertEqual(copies.count, 1)
        XCTAssertTrue(copies.first?.title?.contains("ios-sync-conflict") == true)
        XCTAssertEqual(copies.first?.content, "<p>edited here</p>")
        XCTAssertEqual(queuedNoteIds(), [])
    }

    // MARK: What counts as another version

    func testARenameWhileEditingIsNoConflict() async throws {
        // Renaming moves the note's date, but its body, and so its blob, is still the one the edit began from.
        try queue("renamed", "<p>edited</p>", base: staleBase, writtenOn: "<p>before</p>")
        await client.setNoteResult("renamed", .success(TestFixtures.noteResponse(
            id: "renamed", blobId: TriliumBlobId.of(Data("<p>before</p>".utf8))
        )))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let copies = await client.createNoteCalls
        XCTAssertTrue(copies.isEmpty)
        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["renamed"])
    }

    /// An editor that stays open saves the same edit again and again: one copy takes them all.
    func testAnEditThatGoesOnAfterAConflictStaysInItsCopy() async throws {
        try queue("conflict", "<p>one</p>", base: staleBase, writtenOn: "<p>before</p>")
        await client.setNoteContentResult("conflict", .success(Data("<p>edited elsewhere</p>".utf8)))
        await client.setCreateNoteResult(.success(CreateNoteResponse(
            note: TestFixtures.noteResponse(id: "theCopy"),
            branch: TestFixtures.branchResponse(noteId: "theCopy", parentNoteId: "root")
        )))
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        try queue("conflict", "<p>one two</p>", base: staleBase, writtenOn: "<p>one</p>")
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        var copies = await client.createNoteCalls
        XCTAssertEqual(copies.count, 1)
        var uploads = await client.updateNoteContentCalls
        XCTAssertEqual(uploads.map(\.0), ["theCopy"])
        XCTAssertEqual(uploads.last.map { String(decoding: $0.1, as: UTF8.self) }, "<p>one two</p>")
        XCTAssertEqual(queuedNoteIds(), [])

        // Someone changed the copy meanwhile (merged it, say): the next version doesn't replace that.
        await client.setNoteResult("theCopy", .success(TestFixtures.noteResponse(id: "theCopy", blobId: "merged")))
        try queue("conflict", "<p>one two three</p>", base: staleBase, writtenOn: "<p>one two</p>")
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)
        copies = await client.createNoteCalls
        XCTAssertEqual(copies.count, 2)
        uploads = await client.updateNoteContentCalls
        XCTAssertEqual(uploads.count, 1)
    }

    func testAnotherEditThatMeetsAConflictGetsACopyOfItsOwn() async throws {
        await client.setNoteContentResult("conflict", .success(Data("<p>edited elsewhere</p>".utf8)))
        try queue("conflict", "<p>one</p>", base: staleBase, writtenOn: "<p>before</p>")
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)
        try queue("conflict", "<p>something else</p>", base: staleBase, writtenOn: "<p>before</p>")
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)
        let copies = await client.createNoteCalls
        XCTAssertEqual(copies.map(\.content), ["<p>one</p>", "<p>something else</p>"])
    }

    func testAfterAConflictTheNoteIsTheServersVersion() async throws {
        let store = PersistenceManager.shared
        try store.cacheNote(from: TestFixtures.noteResponse(id: "conflict", utcDateModified: staleBase), serverProfileId: profileId)
        try store.cacheNoteContent("conflict", content: Data("<p>edited here</p>".utf8), serverProfileId: profileId, utcDateModified: staleBase)
        try queue("conflict", "<p>edited here</p>", writtenOn: "<p>before</p>")
        await client.setNoteContentResult("conflict", .success(Data("<p>edited elsewhere</p>".utf8)))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let cached = try store.fetchCachedNote(id: "conflict", serverProfileId: profileId)
        XCTAssertEqual(cached?.content.map { String(decoding: $0, as: UTF8.self) }, "<p>edited elsewhere</p>")
        XCTAssertEqual(cached?.utcDateModified, "2024-01-15T13:00:00.000Z")
    }

    /// Trilium downloads a pasted web picture after the save and changes the note by itself; the edit goes on meanwhile.
    func testTriliumTidyingTheLastUploadIsNoConflict() async throws {
        try queue("pasted", #"<p>a</p><img src="https://example.com/a.png">"#)
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let tidied = #"<p>a</p><img src="api/attachments/abcDEF123456/image/a.png">"#
        await client.setNoteResult("pasted", .success(TestFixtures.noteResponse(
            id: "pasted", blobId: TriliumBlobId.of(Data(tidied.utf8)), utcDateModified: "2024-01-15T13:00:03.000Z"
        )))
        await client.setNoteContentResult("pasted", .success(Data(tidied.utf8)))
        try queue(
            "pasted", #"<p>ab</p><img src="https://example.com/a.png">"#, base: "2024-01-15T13:00:00.000Z",
            writtenOn: #"<p>a</p><img src="https://example.com/a.png">"#
        )
        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let copies = await client.createNoteCalls
        XCTAssertTrue(copies.isEmpty)
        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["pasted", "pasted"])
    }

    func testNoteDeletedOnServerIsDroppedAndTheRestUpload() async throws {
        try queue("gone", "<p>a</p>")
        try queue("kept", "<p>b</p>")
        await client.setNoteResult("gone", .failure(APIError.notFound("note gone")))
        await client.setUpdateNoteContentError(APIError.notFound("note gone"), forNote: "gone")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["gone", "kept"])
        XCTAssertEqual(queuedNoteIds(), [], "the deleted note's row no longer holds up the queue")
    }

    func testNotFoundFromTheUploadAloneKeepsTheRow() async throws {
        // Only the upload said 404 (a proxy or path problem, say); the note itself is still there.
        try queue("flaky", "<p>a</p>")
        await client.setUpdateNoteContentError(APIError.notFound("upload"), forNote: "flaky")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        XCTAssertEqual(queuedNoteIds(), ["flaky"])
    }

    func testNoteMadeOfflineWaitsWithoutHoldingUpOthers() async throws {
        try queue("ol_offlineNote", "<p>a</p>")
        try queue("kept", "<p>b</p>")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["kept"])
        let looked = await client.getNoteCalls
        XCTAssertFalse(looked.contains("ol_offlineNote"))
        XCTAssertEqual(queuedNoteIds(), ["ol_offlineNote"], "it uploads once its creation reaches the server")
    }

    func testFailedUploadStopsAndKeepsItsRow() async throws {
        try queue("slow", "<p>a</p>")
        try queue("next", "<p>b</p>")
        await client.setUpdateNoteContentError(APIError.timeout, forNote: "slow")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["slow"])
        XCTAssertEqual(Set(queuedNoteIds()), ["slow", "next"])
    }

    // MARK: Refused bodies (issue #48)

    func testRefusedUploadDoesNotHoldUpTheNextNoteAndIsRecorded() async throws {
        try queue("refused", "<p>a</p>")
        try queue("next", "<p>b</p>")
        await client.setUpdateNoteContentError(APIError.serverError(statusCode: 413, message: nil), forNote: "refused")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["refused", "next"], "the next note goes up anyway")
        XCTAssertEqual(queuedNoteIds(), ["refused"], "the refused body stays queued")
        let refusal = try XCTUnwrap(PersistenceManager.shared.pendingBodyRefusal(noteId: "refused", serverProfileId: profileId))
        XCTAssertTrue(refusal.contains("413"))
        XCTAssertNil(PersistenceManager.shared.pendingBodyRefusal(noteId: "next", serverProfileId: profileId))
    }

    func testAProxyAnsweringForADownServerStillStopsTheQueue() async throws {
        try queue("first", "<p>a</p>")
        try queue("second", "<p>b</p>")
        await client.setUpdateNoteContentError(APIError.serverError(statusCode: 502, message: nil), forNote: "first")

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["first"])
        XCTAssertNil(PersistenceManager.shared.pendingBodyRefusal(noteId: "first", serverProfileId: profileId))
    }

    func testSavingAgainClearsTheRefusal() throws {
        try queue("refused", "<p>a</p>")
        try PersistenceManager.shared.recordPendingBodyRefusal(noteId: "refused", serverProfileId: profileId, message: "no")
        XCTAssertEqual(PersistenceManager.shared.pendingBodyRefusal(noteId: "refused", serverProfileId: profileId), "no")

        try queue("refused", "<p>b</p>")

        XCTAssertNil(PersistenceManager.shared.pendingBodyRefusal(noteId: "refused", serverProfileId: profileId))
    }

    func testRefusalClassification() {
        XCTAssertTrue(PendingBodyUploadRefusal.isRefusal(.serverError(statusCode: 413, message: nil)))
        XCTAssertTrue(PendingBodyUploadRefusal.isRefusal(.serverError(statusCode: 500, message: "Note 'x' is not available for change!")))
        XCTAssertTrue(PendingBodyUploadRefusal.isRefusal(.rejected("no")))
        XCTAssertFalse(PendingBodyUploadRefusal.isRefusal(.serverError(statusCode: 503, message: nil)))
        XCTAssertFalse(PendingBodyUploadRefusal.isRefusal(.timeout))
        XCTAssertFalse(PendingBodyUploadRefusal.isRefusal(.networkUnavailable))
        XCTAssertFalse(PendingBodyUploadRefusal.isRefusal(.unauthorized))
        XCTAssertFalse(PendingBodyUploadRefusal.isRefusal(.cancelled))
    }

    // MARK: Handwriting notes (issue #48)

    func testHandwritingBodyGoesUpWithItsPictureInOneSave() async throws {
        let json = #"{"version":2,"objects":[{"id":"a","w":3,"p":[10,10,128,1,1,0,1,1,0]}]}"#
        let picture = NoteDataAttachmentRow.handwritingPicture(svg: "<svg/>")
        try PersistenceManager.shared.upsertPendingNoteBodyUpload(
            noteId: "hw", body: Data(json.utf8), mime: TriliumHandwriting.mime, serverProfileId: profileId,
            attachments: [picture]
        )

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let saves = await client.updateNoteDataCalls
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.first?.noteId, "hw")
        XCTAssertEqual(saves.first?.content, json)
        XCTAssertEqual(saves.first?.attachments, [picture])
        XCTAssertEqual(picture.title, "handwriting-export.svg")
        XCTAssertEqual(picture.role, "image")
        let plain = await uploadedNoteIds()
        XCTAssertTrue(plain.isEmpty, "not sent twice")
        XCTAssertEqual(queuedNoteIds(), [])
    }

    func testRowOfANoteMadeOfflineMovesToItsServerIdWithItsPicture() throws {
        let persistence = PersistenceManager.shared
        let picture = NoteDataAttachmentRow.handwritingPicture(svg: "<svg/>")
        try persistence.upsertPendingNoteBodyUpload(
            noteId: "ol_madeHere", body: Data("{}".utf8), mime: TriliumHandwriting.mime, serverProfileId: profileId,
            attachments: [picture]
        )
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(id: "serverId", type: "code", mime: TriliumHandwriting.mime),
            serverProfileId: profileId
        )

        try persistence.remapLocalNoteIdReferences(from: "ol_madeHere", to: "serverId", serverProfileId: profileId)

        let rows = try persistence.fetchPendingNoteBodyUploads(serverProfileId: profileId)
        XCTAssertEqual(rows.map(\.noteId), ["serverId"])
        XCTAssertEqual(rows.first?.readableAttachmentRows, [picture])
        XCTAssertTrue(persistence.hasPendingNoteBodyUpload(noteId: "serverId", serverProfileId: profileId))
    }

    func testNewHandwritingNoteMadeHereCanBeWrittenOnAtOnce() {
        // It used to stay on "Loading handwriting…": its empty body was never known, so its editor couldn't open.
        let viewModel = NoteDetailViewModel(noteId: "ol_newInk", appState: appState)
        let note = NoteItem(from: TestFixtures.noteResponse(id: "ol_newInk", type: "code", mime: TriliumHandwriting.mime))
        XCTAssertNil(viewModel.contentString)

        viewModel.showEmptyBodyOfNewNoteIfNeeded(note, loadedNoteId: "ol_newInk")

        XCTAssertEqual(viewModel.contentString, "")
        let text = NoteItem(from: TestFixtures.noteResponse(id: "ol_newText"))
        let textModel = NoteDetailViewModel(noteId: "ol_newText", appState: appState)
        textModel.showEmptyBodyOfNewNoteIfNeeded(text, loadedNoteId: "ol_newText")
        XCTAssertNil(textModel.contentString, "only handwriting notes wait for a body this way")
    }

    // MARK: Image and file notes

    private func queueBytes(_ noteId: String, _ body: Data, mime: String) throws {
        try PersistenceManager.shared.upsertPendingNoteBodyUpload(
            noteId: noteId,
            body: body,
            mime: mime,
            serverProfileId: profileId
        )
    }

    func testImageNoteBytesGoUpAsAFileUnderTheirOriginalName() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xFE])
        try queueBytes("img", jpeg, mime: "image/jpeg")
        let label = TestFixtures.attributeResponse(noteId: "img", name: "originalFileName", value: "IMG_0001.jpg")
        await client.setNoteResult("img", .success(
            TestFixtures.noteResponse(id: "img", title: "IMG_0001", type: "image", mime: "image/jpeg", attributes: [label])
        ))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploads = await client.uploadNoteFileContentCalls
        XCTAssertEqual(uploads.map(\.noteId), ["img"])
        XCTAssertEqual(uploads.first?.filename, "IMG_0001.jpg")
        XCTAssertEqual(uploads.first?.contentType, "image/jpeg")
        XCTAssertEqual(uploads.first?.data, jpeg)
        let generic = await uploadedNoteIds()
        XCTAssertTrue(generic.isEmpty)
        XCTAssertEqual(queuedNoteIds(), [])
    }

    func testOfficeDocumentIsNotSentAsText() async throws {
        // A .docx is a zip, but its MIME names "xml", which the generic path took for text (and emptied).
        let docx = Data([0x50, 0x4B, 0x03, 0x04, 0xFF, 0xFE, 0x00, 0x81])
        let mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        try queueBytes("doc", docx, mime: mime)
        await client.setNoteResult("doc", .success(TestFixtures.noteResponse(id: "doc", title: "Report", type: "file", mime: mime)))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploads = await client.uploadNoteFileContentCalls
        XCTAssertEqual(uploads.map(\.noteId), ["doc"])
        XCTAssertEqual(uploads.first?.filename, "Report.docx", "named after the title when it has no original name")
        XCTAssertEqual(uploads.first?.data, docx)
        XCTAssertEqual(queuedNoteIds(), [])
    }

    func testTextFileNoteStillGoesUpAsText() async throws {
        try queueBytes("json", Data("{\"a\":1}".utf8), mime: "application/json")
        await client.setNoteResult("json", .success(TestFixtures.noteResponse(id: "json", title: "data", type: "file", mime: "application/json")))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let generic = await uploadedNoteIds()
        XCTAssertEqual(generic, ["json"])
        let uploads = await client.uploadNoteFileContentCalls
        XCTAssertTrue(uploads.isEmpty)
    }

    // MARK: Notes the server keeps read-only (Trilium 0.107+)

    private func readOnlyHelpNote() -> NoteResponse {
        var help = TestFixtures.noteResponse(id: "_help_x", title: "Feature Highlights", parentNoteIds: ["_help"])
        help.isContentWritable = false
        return help
    }

    func testBodyForANoteTheServerKeepsReadOnlyIsDroppedAndReported() async throws {
        try queue("_help_x", "<p>my edit</p>")
        try queue("kept", "<p>b</p>")
        await client.setNoteResult("_help_x", .success(readOnlyHelpNote()))
        await client.setNoteContentResult("_help_x", .success(Data("<p>the guide</p>".utf8)))

        await appState.flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)

        let uploaded = await uploadedNoteIds()
        XCTAssertEqual(uploaded, ["kept"], "never sent, and the rows after it still go")
        XCTAssertEqual(queuedNoteIds(), [])
        XCTAssertEqual(appState.refusedChangesNoteTitles, ["Feature Highlights"])
    }

    func testRenameTheServerRefusesForAReadOnlyNoteIsDroppedAndReported() async throws {
        try PersistenceManager.shared.upsertPendingNotePatch(noteId: "_help_x", title: "My title", serverProfileId: profileId)
        await client.setNoteResult("_help_x", .success(readOnlyHelpNote()))
        await client.setUpdateNoteResult(.failure(APIError.serverError(
            statusCode: 400, message: "Cannot save note '_help_x': it is a virtual entity (provided by a virtual note provider) and is read-only."
        )))

        await appState.flushPendingNotePatchesIfPossible(assumeSessionIsReady: true)

        let patches = (try? PersistenceManager.shared.fetchPendingNotePatches(serverProfileId: profileId)) ?? []
        XCTAssertTrue(patches.isEmpty)
        XCTAssertEqual(appState.refusedChangesNoteTitles, ["Feature Highlights"])
    }

    func testOtherRefusedRenamesStayQueued() async throws {
        try PersistenceManager.shared.upsertPendingNotePatch(noteId: "n1", title: "My title", serverProfileId: profileId)
        await client.setUpdateNoteResult(.failure(APIError.serverError(statusCode: 400, message: "Something else")))

        await appState.flushPendingNotePatchesIfPossible(assumeSessionIsReady: true)

        let patches = (try? PersistenceManager.shared.fetchPendingNotePatches(serverProfileId: profileId)) ?? []
        XCTAssertEqual(patches.map(\.noteId), ["n1"])
        XCTAssertTrue(appState.refusedChangesNoteTitles.isEmpty)
    }
}
