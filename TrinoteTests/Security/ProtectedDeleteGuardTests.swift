import XCTest
@testable import Trinote

/// Issue #44: Require Unlock to Delete Protected Notes.
@MainActor
final class ProtectedDeleteGuardTests: XCTestCase {
    private let profileId = "protected-delete-test-server"
    private var appState: AppState!
    private var persistence: PersistenceManager { PersistenceManager.shared }
    private lazy var policy = CacheExclusionPolicy()

    override func tearDown() async throws {
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        ProtectedDeleteGuard.setEnabled(false, profileId: profileId)
        appState?.protectedSessionActive = false
        appState = nil
        try await super.tearDown()
    }

    private func makeAppState() async throws -> AppState {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        appState.protectedSessionActive = false
        self.appState = appState
        return appState
    }

    private func cacheNote(_ id: String, under parent: String, protected: Bool = false) throws {
        let response = TestFixtures.noteResponse(id: id, title: id, type: "text", isProtected: protected, parentNoteIds: [parent])
        try persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
        _ = persistence.upsertBranchForFullSync(
            TestFixtures.branchResponse(branchId: "b_\(parent)_\(id)", noteId: id, parentNoteId: parent, notePosition: 10),
            existing: nil, serverProfileId: profileId
        )
    }

    // MARK: - Setting

    func testOffByDefaultAndKeptPerServer() {
        let defaults = UserDefaults(suiteName: "ProtectedDeleteGuardTests-\(UUID().uuidString)")!
        XCTAssertFalse(ProtectedDeleteGuard.isEnabled(profileId: "a", defaults: defaults))
        ProtectedDeleteGuard.setEnabled(true, profileId: "a", defaults: defaults)
        XCTAssertTrue(ProtectedDeleteGuard.isEnabled(profileId: "a", defaults: defaults))
        XCTAssertFalse(ProtectedDeleteGuard.isEnabled(profileId: "b", defaults: defaults))
        ProtectedDeleteGuard.setEnabled(false, profileId: "a", defaults: defaults)
        XCTAssertFalse(ProtectedDeleteGuard.isEnabled(profileId: "a", defaults: defaults))
    }

    // MARK: - When an unlock is needed

    func testSettingOffNeverAsks() async throws {
        let appState = try await makeAppState()
        try cacheNote("secret", under: "root", protected: true)
        XCTAssertFalse(ProtectedDeleteGuard.needsUnlock(noteIds: ["secret"], appState: appState))
    }

    func testUnlockedNeverAsks() async throws {
        let appState = try await makeAppState()
        try cacheNote("secret", under: "root", protected: true)
        ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
        appState.protectedSessionActive = true
        XCTAssertFalse(ProtectedDeleteGuard.needsUnlock(noteIds: ["secret"], appState: appState))
    }

    func testProtectedNoteItselfAsks() async throws {
        let appState = try await makeAppState()
        try cacheNote("secret", under: "root", protected: true)
        try cacheNote("plain", under: "root")
        ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
        XCTAssertTrue(ProtectedDeleteGuard.needsUnlock(noteIds: ["secret"], appState: appState))
        XCTAssertFalse(ProtectedDeleteGuard.needsUnlock(noteIds: ["plain"], appState: appState))
    }

    func testProtectedSubNoteDeepDownAsks() async throws {
        let appState = try await makeAppState()
        try cacheNote("top", under: "root")
        try cacheNote("mid", under: "top")
        try cacheNote("low", under: "mid")
        try cacheNote("secret", under: "low", protected: true)
        try cacheNote("sibling", under: "root")
        ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
        XCTAssertTrue(ProtectedDeleteGuard.needsUnlock(noteIds: ["top"], appState: appState))
        XCTAssertTrue(ProtectedDeleteGuard.needsUnlock(noteIds: ["mid"], appState: appState))
        XCTAssertFalse(ProtectedDeleteGuard.needsUnlock(noteIds: ["sibling"], appState: appState))
        // A selection is blocked when any selected subtree holds a protected note.
        XCTAssertTrue(ProtectedDeleteGuard.needsUnlock(noteIds: ["sibling", "top"], appState: appState))
    }

    func testLongChainIsWalkedQuickly() async throws {
        let appState = try await makeAppState()
        var parent = "root"
        for index in 0..<1_000 {
            let id = "chain\(index)"
            try cacheNote(id, under: parent)
            parent = id
        }
        try cacheNote("deepSecret", under: parent, protected: true)
        try persistence.commitBatch()
        ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
        let start = Date()
        XCTAssertTrue(ProtectedDeleteGuard.needsUnlock(noteIds: ["chain0"], appState: appState))
        XCTAssertFalse(ProtectedDeleteGuard.needsUnlock(noteIds: ["unrelated"], appState: appState))
        // About 0.2 s per walk in a Debug simulator build; generous for slow CI.
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    // MARK: - Safety net

    func testTreeDeleteRefusesWhileLocked() async throws {
        let appState = try await makeAppState()
        try cacheNote("folder", under: "root")
        try cacheNote("secret", under: "folder", protected: true)
        ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
        let vm = TreeViewModel(appState: appState)
        let deleted = await vm.deleteNoteAndSubnotes(noteId: "folder")
        XCTAssertFalse(deleted)
        XCTAssertEqual(vm.error, ProtectedDeleteGuard.Failure.locked.errorDescription)
        XCTAssertNotNil(try persistence.fetchCachedNote(id: "folder", serverProfileId: profileId))
    }
}
