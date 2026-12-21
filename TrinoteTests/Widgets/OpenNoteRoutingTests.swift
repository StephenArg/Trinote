import XCTest
@testable import Trinote

/// Opening a note from a widget, the control or Open Note (issue #49).
/// Uses the app's shared store under a server id of its own, cleared after each test.
@MainActor
final class OpenNoteRoutingTests: XCTestCase {
    private let profileId = "open-note-routing-test-server"
    private var appState: AppState!

    override func setUp() async throws {
        try await super.setUp()
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        appState.isAuthenticated = true
        appState.isLoading = false
        self.appState = appState
        _ = ExternalOpenInbox.take()
    }

    override func tearDown() async throws {
        _ = ExternalOpenInbox.take()
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        appState = nil
        try await super.tearDown()
    }

    func testWidgetURLOpensACachedNote() async throws {
        try PersistenceManager.shared.cacheNote(
            from: TestFixtures.noteResponse(id: "shopNote", title: "Shopping"), serverProfileId: profileId
        )
        let url = try XCTUnwrap(NoteWidgetURL.url(profileId: profileId, noteId: "shopNote"))

        appState.handleIncomingURL(url)
        for _ in 0..<100 where appState.pendingExternalOpen == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(appState.pendingExternalOpen, .note(NoteNavItem(noteId: "shopNote", title: "Shopping")))
    }

    func testNoteOfAServerNoLongerSignedInSaysSo() async {
        ExternalOpenInbox.post(.note(profileId: "removed-server", noteId: "n1", title: "List"))

        await appState.handleExternalOpenRequests()

        guard case .failed = appState.pendingExternalOpen else {
            return XCTFail("expected a message, got \(String(describing: appState.pendingExternalOpen))")
        }
    }

    func testControlWithoutANoteOnlyOpensTheApp() async {
        ExternalOpenInbox.post(.note(profileId: "", noteId: "", title: "Open Note"))

        await appState.handleExternalOpenRequests()

        XCTAssertNil(appState.pendingExternalOpen)
    }
}
