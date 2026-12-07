import XCTest
@testable import Trinote

/// Issue #12: Previous/Next Note Buttons.
@MainActor
final class SiblingNoteOrderTests: XCTestCase {
    private let profileId = "sibling-order-test-server"
    private var persistence: PersistenceManager { PersistenceManager.shared }
    private lazy var policy = CacheExclusionPolicy()

    override func tearDown() async throws {
        if PersistenceManager.isInitialized {
            try? persistence.clearCache(for: profileId)
        }
        GhostNoteTracker.shared.remove("ghost", serverProfileId: profileId)
        try await super.tearDown()
    }

    // MARK: - Neighbours

    func testMiddleNoteHasBothNeighbours() {
        let n = SiblingNoteOrder.neighbours(of: "b", in: ["a", "b", "c"], wraps: false)
        XCTAssertEqual(n.previous, "a")
        XCTAssertEqual(n.next, "c")
    }

    func testEndsWrapAround() {
        let first = SiblingNoteOrder.neighbours(of: "a", in: ["a", "b", "c"], wraps: true)
        XCTAssertEqual(first.previous, "c")
        XCTAssertEqual(first.next, "b")
        let last = SiblingNoteOrder.neighbours(of: "c", in: ["a", "b", "c"], wraps: true)
        XCTAssertEqual(last.previous, "b")
        XCTAssertEqual(last.next, "a")
    }

    func testEndsStopWithoutWrapAround() {
        let first = SiblingNoteOrder.neighbours(of: "a", in: ["a", "b", "c"], wraps: false)
        XCTAssertNil(first.previous)
        XCTAssertEqual(first.next, "b")
        let last = SiblingNoteOrder.neighbours(of: "c", in: ["a", "b", "c"], wraps: false)
        XCTAssertEqual(last.previous, "b")
        XCTAssertNil(last.next)
    }

    func testTwoNotesWrapToEachOther() {
        let n = SiblingNoteOrder.neighbours(of: "a", in: ["a", "b"], wraps: true)
        XCTAssertEqual(n.previous, "b")
        XCTAssertEqual(n.next, "b")
    }

    func testOnlyNoteOrMissingNoteHasNone() {
        let only = SiblingNoteOrder.neighbours(of: "a", in: ["a"], wraps: true)
        XCTAssertNil(only.previous)
        XCTAssertNil(only.next)
        let missing = SiblingNoteOrder.neighbours(of: "x", in: ["a", "b"], wraps: true)
        XCTAssertNil(missing.previous)
        XCTAssertNil(missing.next)
    }

    // MARK: - Settings

    func testSettingDefaults() {
        XCTAssertFalse(NoteFloatingButtons.siblingArrowsDefault)
        XCTAssertTrue(NoteFloatingButtons.siblingArrowsWrapDefault)
        XCTAssertFalse(NoteFloatingButtons.alwaysVisibleDefault)
    }

    // MARK: - Loading

    func testLoadFollowsTreeOrderWithoutSystemNotesOrGhosts() async throws {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        func cache(_ id: String, position: Int) throws {
            let response = TestFixtures.noteResponse(id: id, title: id, type: "text", parentNoteIds: ["folder"])
            try persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
            _ = persistence.upsertBranchForFullSync(
                TestFixtures.branchResponse(branchId: "b_folder_\(id)", noteId: id, parentNoteId: "folder", notePosition: position),
                existing: nil, serverProfileId: profileId
            )
        }
        try cache("third", position: 30)
        try cache("first", position: 10)
        try cache("_hidden", position: 5)
        try cache("ghost", position: 15)
        try cache("second", position: 20)
        try persistence.commitBatch()
        GhostNoteTracker.shared.add("ghost", serverProfileId: profileId)

        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        let ids = await SiblingNoteOrder.load(parentNoteId: "folder", appState: appState)
        XCTAssertEqual(ids, ["first", "second", "third"])
    }
}
