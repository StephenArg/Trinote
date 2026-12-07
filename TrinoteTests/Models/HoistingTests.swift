import XCTest
@testable import Trinote

/// Hoisting: the remembered hoist, the cache's subtree walk, and the journal, inbox, templates and workspaces that
/// follow a hoisted note.
@MainActor
final class HoistingTests: XCTestCase {
    private let profileId = "hoisting-test-server"
    private var appState: AppState!
    private var persistence: PersistenceManager { PersistenceManager.shared }
    /// Made on first use, inside a test: building it reads the shared store, which the test host may not have opened yet.
    private lazy var policy = CacheExclusionPolicy()

    override func tearDown() async throws {
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        HoistedNoteStore.remove(profileId: profileId)
        appState = nil
        try await super.tearDown()
    }

    private func waitForStore() async throws {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        try? persistence.clearCache(for: profileId)
        HoistedNoteStore.remove(profileId: profileId)
    }

    /// An app state for the test server with no client, so everything comes from the cache.
    private func makeAppState() async throws -> AppState {
        try await waitForStore()
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        self.appState = appState
        return appState
    }

    private func label(_ name: String, _ value: String = "", on noteId: String) -> AttributeResponse {
        AttributeResponse(
            attributeId: "a_\(noteId)_\(name)", noteId: noteId, type: "label", name: name, value: value,
            position: 0, isInheritable: false, utcDateModified: nil
        )
    }

    private func cacheNote(_ id: String, under parent: String, position: Int = 10, labels: [String] = [], dateNote: String? = nil) throws {
        var attributes = labels.map { label($0, on: id) }
        if let dateNote { attributes.append(label("dateNote", dateNote, on: id)) }
        let response = TestFixtures.noteResponse(id: id, title: id.capitalized, type: "text", parentNoteIds: [parent], attributes: attributes)
        try persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
        for attribute in attributes {
            try persistence.cacheAttributeBatchIfAllowed(from: attribute, parentNoteIds: response.parentNoteIds, serverProfileId: profileId, policy: policy)
        }
        _ = persistence.upsertBranchForFullSync(
            TestFixtures.branchResponse(branchId: "b_\(parent)_\(id)", noteId: id, parentNoteId: parent, notePosition: position),
            existing: nil, serverProfileId: profileId
        )
    }

    // MARK: - Remembered hoist

    func testStoreKeepsOneHoistPerServerAndFollowsAnUploadedNote() {
        let defaults = UserDefaults(suiteName: "HoistingTests-\(UUID().uuidString)")!
        HoistedNoteStore.save(NoteReference(noteId: "ol_1", title: "Private"), profileId: "a", defaults: defaults)
        XCTAssertNil(HoistedNoteStore.load(profileId: "b", defaults: defaults))

        HoistedNoteStore.remapOfflineId(from: "ol_1", to: "real1", profileId: "a", defaults: defaults)
        XCTAssertEqual(HoistedNoteStore.load(profileId: "a", defaults: defaults), NoteReference(noteId: "real1", title: "Private"))

        HoistedNoteStore.remove(profileId: "a", defaults: defaults)
        XCTAssertNil(HoistedNoteStore.load(profileId: "a", defaults: defaults))
    }

    func testHoistSurvivesANewAppState() async throws {
        let first = try await makeAppState()
        first.hoist(noteId: "ws", title: "Private")
        XCTAssertEqual(first.hoistedNoteId, "ws")

        let relaunched = AppState()
        relaunched.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        XCTAssertEqual(relaunched.hoistedNote, NoteReference(noteId: "ws", title: "Private"))

        relaunched.unhoist()
        XCTAssertNil(HoistedNoteStore.load(profileId: profileId))
    }

    func testDeletingAnAncestorUnhoists() async throws {
        let appState = try await makeAppState()
        try cacheNote("ws", under: "root")
        try cacheNote("diary", under: "ws")
        appState.hoist(noteId: "diary", title: "Diary")

        appState.unhoistIfDeleting(["other"])
        XCTAssertEqual(appState.hoistedNoteId, "diary")
        appState.unhoistIfDeleting(["ws"])
        XCTAssertNil(appState.hoistedNoteId)
    }

    // MARK: - Subtree

    func testSubtreeListsNearestNotesFirst() async throws {
        _ = try await makeAppState()
        try cacheNote("ws", under: "root")
        try cacheNote("a", under: "ws", labels: ["inbox"])
        try cacheNote("b", under: "a", labels: ["inbox"])
        try cacheNote("outside", under: "root", labels: ["inbox"])

        XCTAssertEqual(persistence.cachedSubtreeNoteIdsInOrder(rootNoteId: "ws", serverProfileId: profileId), ["ws", "a", "b"])
        XCTAssertEqual(persistence.firstCachedNoteId(withLabel: "inbox", inSubtreeOf: "ws", serverProfileId: profileId), "a")
        XCTAssertNil(persistence.firstCachedNoteId(withLabel: "workspaceInbox", inSubtreeOf: "ws", serverProfileId: profileId))
    }

    // MARK: - Journal

    func testHoistedJournalPrefersTheWorkspaceCalendar() async throws {
        _ = try await makeAppState()
        try cacheNote("main", under: "root", labels: ["calendarRoot"])
        try cacheNote("ws", under: "root")
        try cacheNote("plain", under: "ws", labels: ["calendarRoot"])
        try cacheNote("wsCal", under: "ws", position: 20, labels: ["workspaceCalendarRoot"])

        XCTAssertEqual(JournalScope.cachedScopedRootId(hoistedNoteId: "ws", profileId: profileId), "wsCal")
        XCTAssertNil(JournalScope.cachedScopedRootId(hoistedNoteId: nil, profileId: profileId))
        XCTAssertEqual(JournalScope.cachedCalendarRootId(hoistedNoteId: nil, profileId: profileId), "main")
    }

    func testHoistedNoteWithoutAJournalUsesTheMainOne() async throws {
        _ = try await makeAppState()
        try cacheNote("main", under: "root", labels: ["calendarRoot"])
        try cacheNote("ws", under: "root")
        try cacheNote("plain", under: "ws", labels: ["calendarRoot"])
        try cacheNote("bare", under: "root")

        XCTAssertEqual(JournalScope.cachedScopedRootId(hoistedNoteId: "ws", profileId: profileId), "plain")
        XCTAssertNil(JournalScope.cachedScopedRootId(hoistedNoteId: "bare", profileId: profileId))
        XCTAssertEqual(JournalScope.cachedCalendarRootId(hoistedNoteId: "bare", profileId: profileId), "main")
    }

    func testTodaysCachedNoteComesFromTheJournalInUse() async throws {
        _ = try await makeAppState()
        try cacheNote("main", under: "root", labels: ["calendarRoot"])
        try cacheNote("mainDay", under: "main", dateNote: "2026-11-28")
        try cacheNote("wsCal", under: "root", labels: ["workspaceCalendarRoot"])
        try cacheNote("wsDay", under: "wsCal", dateNote: "2026-11-28")

        XCTAssertEqual(JournalScope.cachedDayNoteId(day: "2026-11-28", scopedRootId: "wsCal", profileId: profileId), "wsDay")
        // The main journal never picks a workspace's own day note.
        XCTAssertEqual(JournalScope.cachedDayNoteId(day: "2026-11-28", scopedRootId: nil, profileId: profileId), "mainDay")
        XCTAssertNil(JournalScope.cachedDayNoteId(day: "2026-11-29", scopedRootId: "wsCal", profileId: profileId))
    }

    // MARK: - Inbox

    func testHoistedInboxStaysInsideTheHoistedNote() async throws {
        let appState = try await makeAppState()
        try cacheNote("globalInbox", under: "root", labels: ["inbox"])
        try cacheNote("ws", under: "root")
        try cacheNote("wsInbox", under: "ws", labels: ["inbox"])
        try cacheNote("wsWorkspaceInbox", under: "ws", position: 20, labels: ["workspaceInbox"])
        let hoisted = NoteReference(noteId: "ws", title: "Ws")

        var destination = await InboxDestination.hoistedDestination(hoisted, profileId: profileId, appState: appState)
        XCTAssertEqual(destination, .inbox(noteId: "wsWorkspaceInbox", title: "Wsworkspaceinbox"))

        try persistence.deleteCachedNotes(noteIds: ["wsWorkspaceInbox"], serverProfileId: profileId)
        destination = await InboxDestination.hoistedDestination(hoisted, profileId: profileId, appState: appState)
        XCTAssertEqual(destination, .inbox(noteId: "wsInbox", title: "Wsinbox"))
    }

    /// The reported bug: a hoisted note with its own calendar put Add Note's capture under today's day note. As in
    /// Trilium, the hoisted note itself takes it; a day note is only the fallback when nothing is hoisted.
    func testHoistedInboxFallsBackToItselfEvenWithItsOwnJournal() async throws {
        let appState = try await makeAppState()
        try cacheNote("globalInbox", under: "root", labels: ["inbox"])
        try cacheNote("ws", under: "root")
        let hoisted = NoteReference(noteId: "ws", title: "Ws")

        var destination = await InboxDestination.hoistedDestination(hoisted, profileId: profileId, appState: appState)
        XCTAssertEqual(destination, .inbox(noteId: "ws", title: "Ws"))

        try cacheNote("wsCal", under: "ws", labels: ["workspaceCalendarRoot"])
        appState.hoist(noteId: "ws", title: "Ws")
        destination = await InboxDestination.hoistedDestination(hoisted, profileId: profileId, appState: appState)
        XCTAssertEqual(destination, .inbox(noteId: "ws", title: "Ws"))
    }

    func testServerWorkspaceRootTakesTheCapture() {
        XCTAssertEqual(
            InboxDestination(InboxTargetResponse(kind: "workspaceRoot", noteId: "ws", title: "Private")),
            .inbox(noteId: "ws", title: "Private")
        )
        XCTAssertEqual(InboxDestination(InboxTargetResponse(kind: "root", noteId: "root", title: "root")), .topLevel)
    }

    // MARK: - Add Note

    func testAddNoteDefaultIsSkippedWhileHoistedOnlyWhenAskedTo() {
        let inbox = AddNoteDefault.inbox
        XCTAssertEqual(AddNoteDefault.effective(inbox, isHoisted: true, respectsHoistedNote: true), inbox)
        XCTAssertNil(AddNoteDefault.effective(inbox, isHoisted: true, respectsHoistedNote: false))
        XCTAssertEqual(AddNoteDefault.effective(inbox, isHoisted: false, respectsHoistedNote: false), inbox)
        XCTAssertNil(AddNoteDefault.effective(nil, isHoisted: false, respectsHoistedNote: true))
    }

    // MARK: - Templates

    func testHoistedTemplatesAreTheOnesInsideIt() async throws {
        _ = try await makeAppState()
        try cacheNote("globalTemplate", under: "root", labels: ["template"])
        try cacheNote("ws", under: "root")
        try cacheNote("wsTemplate", under: "ws", labels: ["template"])
        try cacheNote("wsOnly", under: "ws", position: 20, labels: ["workspaceTemplate"])

        let hoisted = Set(NoteTemplates.cachedTemplates(profileId: profileId, hoistedNoteId: "ws").map(\.noteId))
        let everywhere = Set(NoteTemplates.cachedTemplates(profileId: profileId, hoistedNoteId: nil).map(\.noteId))
        XCTAssertEqual(hoisted, ["wsTemplate", "wsOnly"])
        XCTAssertEqual(everywhere, ["globalTemplate", "wsTemplate"])
        XCTAssertEqual(NoteTemplates.templateQuery(hoisted: true), "#template OR #workspaceTemplate")
        XCTAssertEqual(NoteTemplates.templateQuery(hoisted: false), "#template")
    }

    // MARK: - Workspaces

    func testWorkspacesLeaveOutTemplatesAndSortByTitle() async throws {
        _ = try await makeAppState()
        try cacheNote("zeta", under: "root", labels: ["workspace"])
        try cacheNote("alpha", under: "root", labels: ["workspace"])
        try cacheNote("blueprint", under: "root", labels: ["workspace", "template"])

        let workspaces = HoistWorkspaces.cached(profileId: profileId, protectedSessionActive: false)
        XCTAssertEqual(workspaces.map(\.noteId), ["alpha", "zeta"])
    }

    func testOfflineWorkspacesIncludeNotesMadeFromAWorkspaceTemplate() async throws {
        _ = try await makeAppState()
        try cacheNote("wsTemplate", under: "root", labels: ["workspace", "template"])
        try cacheNote("fromTemplate", under: "root")
        try persistence.cacheAttributeBatchIfAllowed(
            from: AttributeResponse(
                attributeId: "rel_fromTemplate", noteId: "fromTemplate", type: "relation", name: "template",
                value: "wsTemplate", position: 0, isInheritable: false, utcDateModified: nil
            ),
            parentNoteIds: ["root"],
            serverProfileId: profileId,
            policy: policy
        )

        let ids = HoistWorkspaces.cached(profileId: profileId, protectedSessionActive: false).map(\.noteId)
        XCTAssertEqual(ids, ["fromTemplate"], "the template's notes are workspaces; the template itself isn't")
    }

    // MARK: - Tree

    func testHoistedTreeListsTheHoistedNotesChildrenUnderItsTopRow() async throws {
        let appState = try await makeAppState()
        try cacheNote("ws", under: "root")
        try cacheNote("diary", under: "ws")
        try cacheNote("health", under: "ws", position: 20)
        try cacheNote("elsewhere", under: "root")

        let vm = TreeViewModel(appState: appState, parentNoteId: "ws", showsParentAsTopRow: true)
        await vm.loadTree()
        XCTAssertEqual(vm.rootChildren.map(\.note.noteId), ["diary", "health"])
        XCTAssertEqual(vm.treeParentNote?.noteId, "ws")
        XCTAssertEqual(vm.inlineDepthLimit, TriliumTreeConstants.maxInlineDepth - 1)
        XCTAssertEqual(TreeViewModel(appState: appState).inlineDepthLimit, TriliumTreeConstants.maxInlineDepth)
    }

    func testCollapseAllFoldsTheHoistedRowAndRevealingOpensIt() async throws {
        let appState = try await makeAppState()
        try cacheNote("ws", under: "root")
        try cacheNote("diary", under: "ws")

        let vm = TreeViewModel(appState: appState, parentNoteId: "ws", showsParentAsTopRow: true)
        await vm.loadTree()
        XCTAssertTrue(vm.canCollapseAll, "an open hoisted row can be collapsed")

        vm.collapseEverything()
        XCTAssertTrue(vm.isTreeParentCollapsed)
        XCTAssertFalse(vm.canCollapseAll)

        _ = await vm.expandAncestorsTowardNote("diary")
        XCTAssertFalse(vm.isTreeParentCollapsed, "revealing a note under the hoisted row opens it")

        let unhoisted = TreeViewModel(appState: appState)
        unhoisted.collapseEverything()
        XCTAssertFalse(unhoisted.isTreeParentCollapsed)
    }
}
