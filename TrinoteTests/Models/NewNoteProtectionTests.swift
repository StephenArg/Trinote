import XCTest
@testable import Trinote

/// New notes follow Trilium's rule: protected under a protected note while protected notes are unlocked, unprotected
/// otherwise. And Protect/Unprotect Subtree's shared rules.
@MainActor
final class NewNoteProtectionTests: XCTestCase {
    private let profileId = "new-note-protection-test-server"
    private var appState: AppState!
    private var persistence: PersistenceManager { PersistenceManager.shared }
    private lazy var policy = CacheExclusionPolicy()

    override func tearDown() async throws {
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
            PersistenceManager.shared.protectedSessionActive = false
        }
        appState = nil
        try await super.tearDown()
    }

    private func makeAppState(client: MockTriliumClient? = nil) async throws -> AppState {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        appState.client = client
        self.appState = appState
        for _ in 0..<40 where !appState.isOnline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return appState
    }

    private func cacheParent(_ id: String, isProtected: Bool) throws {
        let response = TestFixtures.noteResponse(id: id, title: id, isProtected: isProtected)
        try persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
    }

    private func createChild(under parentId: String) throws -> String {
        try persistence.createOfflineChildNote(
            parentNoteId: parentId,
            title: "New",
            noteType: "text",
            mime: "text/html",
            initialContent: "",
            serverProfileId: profileId
        ).noteId
    }

    private func pendingRow(for noteId: String) throws -> PendingNoteCreation? {
        try persistence.fetchPendingNoteCreations(serverProfileId: profileId).first { $0.localNoteId == noteId }
    }

    // MARK: - The rule

    func testUnlockedUnderAProtectedNoteIsProtected() async throws {
        let appState = try await makeAppState()
        try cacheParent("vault", isProtected: true)
        appState.protectedSessionActive = true

        let noteId = try createChild(under: "vault")
        XCTAssertEqual(try persistence.fetchCachedNote(id: noteId, serverProfileId: profileId)?.isProtected, true)
        XCTAssertEqual(try pendingRow(for: noteId)?.isProtected, true)
    }

    func testLockedOrUnderAnUnprotectedNoteIsNot() async throws {
        let appState = try await makeAppState()
        try cacheParent("vault", isProtected: true)
        try cacheParent("open", isProtected: false)

        let locked = try createChild(under: "vault")
        XCTAssertEqual(try persistence.fetchCachedNote(id: locked, serverProfileId: profileId)?.isProtected, false)
        XCTAssertEqual(try pendingRow(for: locked)?.isProtected, false)

        appState.protectedSessionActive = true
        let plain = try createChild(under: "open")
        XCTAssertEqual(try pendingRow(for: plain)?.isProtected, false)
        XCTAssertFalse(persistence.isNewNoteProtected(parentNoteId: TriliumTreeConstants.rootNoteId, serverProfileId: profileId))
        XCTAssertFalse(persistence.isNewNoteProtected(parentNoteId: "notCached", serverProfileId: profileId))
    }

    // MARK: - Upload

    func testUploadAsksForProtectionOnlyWhileUnlocked() async throws {
        let mock = MockTriliumClient()
        let appState = try await makeAppState(client: mock)
        try XCTSkipUnless(appState.isOnline, "the upload needs a connection")
        try cacheParent("vault", isProtected: true)
        appState.protectedSessionActive = true

        _ = try createChild(under: "vault")
        await appState.flushPendingNoteCreationsIfPossible(assumeSessionIsReady: true)
        var calls = await mock.createNoteCalls
        XCTAssertEqual(calls.last?.parentNoteId, "vault")
        XCTAssertEqual(calls.last?.isProtected, true)

        // Made while unlocked, uploaded after locking: unprotected, as Trilium makes notes while locked.
        _ = try createChild(under: "vault")
        appState.protectedSessionActive = false
        await appState.flushPendingNoteCreationsIfPossible(assumeSessionIsReady: true)
        calls = await mock.createNoteCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertNil(calls.last?.isProtected)
    }

    // MARK: - Protect/Unprotect Subtree

    func testSubtreeProtectionLeavesTheRootSystemNotesAndUnuploadedNotesAlone() {
        XCTAssertFalse(SubtreeProtection.canChange(noteId: TriliumTreeConstants.rootNoteId))
        XCTAssertFalse(SubtreeProtection.canChange(noteId: "_hidden"))
        XCTAssertFalse(SubtreeProtection.canChange(noteId: "ol_abc123"))
        XCTAssertTrue(SubtreeProtection.canChange(noteId: "abc123"))
    }

    func testSubtreeProtectionNeedsThePasswordWhileLocked() async throws {
        let mock = MockTriliumClient()
        let appState = try await makeAppState(client: mock)
        try XCTSkipUnless(appState.isOnline, "protecting needs a connection")

        do {
            try await SubtreeProtection.apply(noteId: "n1", protect: true, documentPassword: "  ", appState: appState)
            XCTFail("a blank password must not reach the server")
        } catch {
            XCTAssertEqual(error as? SubtreeProtection.Failure, .passwordMissing)
        }
        let none = await mock.setNoteProtectionCalls
        XCTAssertTrue(none.isEmpty)

        try await SubtreeProtection.apply(noteId: "n1", protect: true, documentPassword: "secret", appState: appState)
        XCTAssertTrue(appState.protectedSessionActive)
        let calls = await mock.setNoteProtectionCalls
        XCTAssertEqual(calls.first?.noteId, "n1")
        XCTAssertEqual(calls.first?.includingSubtree, true)
    }
}
