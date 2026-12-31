import XCTest
import SwiftData
@testable import Trinote

@MainActor
final class PersistenceTests: XCTestCase {
    var persistence: PersistenceManager!

    override func setUp() {
        super.setUp()
        let schema = Schema([
            ServerProfile.self,
            CachedNote.self,
            CachedBranch.self,
            CachedAttribute.self,
            RecentNote.self,
            OpenNoteTab.self,
            FavoriteNote.self,
            RecentSearch.self,
            DraftContent.self,
            PendingNoteCreation.self,
                PendingNoteBodyUpload.self,
                PendingBranchMove.self,
                PendingNoteDeletion.self,
                PendingAttachmentImport.self,
                SyncStatus.self,
                CachedImageData.self,
                CacheExcludedRootNote.self,
            ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: schema, configurations: [config])
        persistence = PersistenceManager(container: container)
    }

    // MARK: - Open tabs of deleted notes

    /// root → parent → child → grandchild, with `clone` under both `parent` and `elsewhere`.
    private func cacheDeletionTree(profileId: String) throws {
        let edges: [(String, String)] = [
            ("parent", "root"), ("child", "parent"), ("grandchild", "child"),
            ("clone", "parent"), ("clone", "elsewhere"), ("elsewhere", "root"),
        ]
        for noteId in Set(edges.map(\.0)) {
            let parents = edges.filter { $0.0 == noteId }.map(\.1)
            try persistence.cacheNote(from: TestFixtures.noteResponse(id: noteId, title: noteId, parentNoteIds: parents), serverProfileId: profileId)
        }
        for (noteId, parentId) in edges {
            try persistence.cacheBranch(
                from: TestFixtures.branchResponse(branchId: "\(parentId)_\(noteId)", noteId: noteId, parentNoteId: parentId),
                serverProfileId: profileId
            )
        }
    }

    func testDeletingANoteClosesItsTabsAndItsSubnotesButKeepsClones() throws {
        let profileId = "p1"
        try cacheDeletionTree(profileId: profileId)
        for noteId in ["parent", "grandchild", "clone", "elsewhere"] {
            try persistence.addOpenNoteTab(noteId: noteId, title: noteId, noteType: "text", serverProfileId: profileId)
        }
        let changed = expectation(forNotification: .openNoteTabsChanged, object: nil)

        XCTAssertEqual(persistence.closeOpenNoteTabs(forDeletedNoteId: "parent", serverProfileId: profileId), 2)
        wait(for: [changed], timeout: 1)
        let remaining = try persistence.fetchOpenNoteTabs(serverProfileId: profileId).map(\.noteId)
        XCTAssertEqual(Set(remaining), ["clone", "elsewhere"], "a subnote cloned elsewhere survives, so its tab stays")
    }

    func testRemovingADeletedNoteFromTheCacheTellsTheTabStrip() throws {
        let profileId = "p1"
        try cacheDeletionTree(profileId: profileId)
        try persistence.addOpenNoteTab(noteId: "elsewhere", title: "elsewhere", noteType: "text", serverProfileId: profileId)
        let changed = expectation(forNotification: .openNoteTabsChanged, object: nil)

        try persistence.deleteCachedNotes(noteIds: ["elsewhere"], serverProfileId: profileId)
        wait(for: [changed], timeout: 1)
        XCTAssertTrue(try persistence.fetchOpenNoteTabs(serverProfileId: profileId).isEmpty)
    }

    func testUploadedOfflineNoteKeepsItsTabFavoriteRecentAndDraft() throws {
        let profileId = "p1"
        let localId = "ol_abc"
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: localId, title: "Offline"), serverProfileId: profileId)
        try persistence.cacheBranch(from: TestFixtures.branchResponse(branchId: "ol_branch", noteId: localId), serverProfileId: profileId)
        try persistence.addOpenNoteTab(noteId: localId, title: "Offline", noteType: "text", serverProfileId: profileId)
        try persistence.addFavorite(noteId: localId, title: "Offline", noteType: "text", serverProfileId: profileId)
        try persistence.recordRecentNote(noteId: localId, title: "Offline", noteType: "text", serverProfileId: profileId)
        try persistence.saveDraft(noteId: localId, content: "<p>unsaved</p>", serverProfileId: profileId)

        try persistence.applyOfflineNoteCreationServerResult(
            queueRowId: "queue1",
            localNoteId: localId,
            localBranchId: "ol_branch",
            response: CreateNoteResponse(
                note: TestFixtures.noteResponse(id: "srv123", title: "Offline"),
                branch: TestFixtures.branchResponse(branchId: "srv_branch", noteId: "srv123")
            ),
            serverProfileId: profileId
        )

        XCTAssertEqual(try persistence.fetchOpenNoteTabs(serverProfileId: profileId).map(\.noteId), ["srv123"])
        XCTAssertEqual(try persistence.fetchFavorites(serverProfileId: profileId).map(\.noteId), ["srv123"])
        XCTAssertEqual(try persistence.fetchRecentNotes(serverProfileId: profileId).map(\.noteId), ["srv123"])
        XCTAssertEqual(try persistence.loadDraft(noteId: "srv123", serverProfileId: profileId)?.content, "<p>unsaved</p>")
        XCTAssertNil(try persistence.loadDraft(noteId: localId, serverProfileId: profileId))
    }

    // MARK: - Server Profiles

    func testSaveAndFetchProfile() throws {
        let profile = ServerProfile(name: "Test", baseURL: "https://test.local")
        try persistence.saveProfile(profile)
        let fetched = try persistence.fetchServerProfiles()
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].name, "Test")
    }

    func testSetActiveProfile() throws {
        let p1 = ServerProfile(name: "Server 1", baseURL: "https://s1.local")
        let p2 = ServerProfile(name: "Server 2", baseURL: "https://s2.local")
        try persistence.saveProfile(p1)
        try persistence.saveProfile(p2)

        try persistence.setActiveProfile(p1)
        XCTAssertTrue(p1.isActive)
        XCTAssertFalse(p2.isActive)

        try persistence.setActiveProfile(p2)
        XCTAssertFalse(p1.isActive)
        XCTAssertTrue(p2.isActive)
    }

    func testDeleteProfile() throws {
        let profile = ServerProfile(name: "ToDelete", baseURL: "https://del.local")
        try persistence.saveProfile(profile)
        XCTAssertEqual(try persistence.fetchServerProfiles().count, 1)

        try persistence.deleteProfile(profile)
        XCTAssertEqual(try persistence.fetchServerProfiles().count, 0)
    }

    // MARK: - Cached Notes

    func testCacheNoteCreatesNew() throws {
        let response = TestFixtures.noteResponse(id: "n1", title: "Note 1")
        try persistence.cacheNote(from: response, serverProfileId: "server1")
        try persistence.commitBatch()

        let cached = try persistence.fetchCachedNote(id: "n1", serverProfileId: "server1")
        XCTAssertNotNil(cached)
        XCTAssertEqual(cached?.title, "Note 1")
    }

    func testCacheNoteUpdatesExisting() throws {
        let response1 = TestFixtures.noteResponse(id: "n1", title: "Original")
        try persistence.cacheNote(from: response1, serverProfileId: "server1")
        try persistence.commitBatch()

        let response2 = TestFixtures.noteResponse(id: "n1", title: "Updated")
        try persistence.cacheNote(from: response2, serverProfileId: "server1")
        try persistence.commitBatch()

        let cached = try persistence.fetchCachedNote(id: "n1", serverProfileId: "server1")
        XCTAssertEqual(cached?.title, "Updated")
    }

    func testCacheNoteContent() throws {
        let response = TestFixtures.noteResponse(id: "n1", title: "Note 1")
        try persistence.cacheNote(from: response, serverProfileId: "server1")
        try persistence.commitBatch()

        let content = Data("<p>Hello</p>".utf8)
        try persistence.cacheNoteContent("n1", content: content, serverProfileId: "server1")

        let cached = try persistence.fetchCachedNote(id: "n1", serverProfileId: "server1")
        XCTAssertEqual(cached?.content, content)
        XCTAssertNotNil(cached?.contentFetchedAt)
    }

    func testMultiProfileIsolation() throws {
        // `CachedNote.noteId` is unique in the store (not scoped per profile), so each row needs a distinct id.
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Server1 Note"), serverProfileId: "s1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n2", title: "Server2 Note"), serverProfileId: "s2")
        try persistence.commitBatch()

        let fromS1 = try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1")
        let fromS2 = try persistence.fetchCachedNote(id: "n2", serverProfileId: "s2")
        XCTAssertEqual(fromS1?.title, "Server1 Note")
        XCTAssertEqual(fromS2?.title, "Server2 Note")
        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s2"))
        XCTAssertNil(try persistence.fetchCachedNote(id: "n2", serverProfileId: "s1"))
    }

    // MARK: - Cached Branches

    func testCacheBranch() throws {
        let response = TestFixtures.branchResponse(branchId: "b1", noteId: "n1", parentNoteId: "root")
        try persistence.cacheBranch(from: response, serverProfileId: "server1")

        let children = try persistence.fetchCachedChildren(parentNoteId: "root", serverProfileId: "server1")
        // No note cached yet so result is empty (branch exists but note doesn't)
        XCTAssertEqual(children.count, 0)

        // Cache the note too
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Note"), serverProfileId: "server1")
        try persistence.commitBatch()

        let childrenWithNote = try persistence.fetchCachedChildren(parentNoteId: "root", serverProfileId: "server1")
        XCTAssertEqual(childrenWithNote.count, 1)
        XCTAssertEqual(childrenWithNote[0].0.branchId, "b1")
        XCTAssertEqual(childrenWithNote[0].1.title, "Note")
    }

    /// Trilium v0.106 `note_reordering`: positions arrive as a `{ branchId: notePosition }` map for one parent.
    func testApplyChildBranchPositionsReordersParentChildLists() throws {
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(id: "parent", title: "Parent", childNoteIds: ["a", "b", "c"], childBranchIds: ["ba", "bb", "bc"]),
            serverProfileId: "server1"
        )
        for (branchId, noteId, position) in [("ba", "a", 10), ("bb", "b", 20), ("bc", "c", 30)] {
            try persistence.cacheBranch(
                from: TestFixtures.branchResponse(branchId: branchId, noteId: noteId, parentNoteId: "parent", notePosition: position),
                serverProfileId: "server1"
            )
        }

        try persistence.applyChildBranchPositions(
            ["ba": 30, "bb": 10, "bc": 20, "unknown": 40],
            parentNoteId: "parent",
            serverProfileId: "server1"
        )
        try persistence.commitBatch()

        let parent = try XCTUnwrap(persistence.fetchCachedNote(id: "parent", serverProfileId: "server1"))
        XCTAssertEqual(parent.childNoteIds, ["b", "c", "a"])
        XCTAssertEqual(parent.childBranchIds, ["bb", "bc", "ba"])
    }

    // MARK: - #titleTemplate

    private func cacheLabel(_ name: String, value: String = "", on noteId: String, inheritable: Bool = false, type: String = "label") throws {
        try persistence.cacheAttributeBatch(
            from: AttributeResponse(
                attributeId: "a_\(noteId)_\(name)",
                noteId: noteId,
                type: type,
                name: name,
                value: value,
                position: 0,
                isInheritable: inheritable,
                utcDateModified: nil
            ),
            serverProfileId: "server1"
        )
    }

    func testEffectiveTitleTemplateOwnTemplateAndInheritedLabels() throws {
        // root → books (#titleTemplate(inheritable)) → shelf → (new note)
        for (branch, note, parent) in [("b_books", "books", "root"), ("b_shelf", "shelf", "books"), ("b_plain", "plain", "root")] {
            try persistence.cacheBranch(
                from: TestFixtures.branchResponse(branchId: branch, noteId: note, parentNoteId: parent),
                serverProfileId: "server1"
            )
        }
        XCTAssertFalse(persistence.hasEffectiveTitleTemplate(noteId: "shelf", serverProfileId: "server1"))

        try cacheLabel("titleTemplate", value: "Book", on: "books")
        XCTAssertTrue(persistence.hasEffectiveTitleTemplate(noteId: "books", serverProfileId: "server1"), "own label")
        XCTAssertFalse(persistence.hasEffectiveTitleTemplate(noteId: "shelf", serverProfileId: "server1"), "not inheritable")

        try cacheLabel("titleTemplate", value: "Book", on: "books", inheritable: true)
        try persistence.commitBatch()
        XCTAssertTrue(persistence.hasEffectiveTitleTemplate(noteId: "shelf", serverProfileId: "server1"), "inherited")

        try cacheLabel("titleTemplate", value: "Person", on: "tpl")
        try cacheLabel("template", value: "tpl", on: "plain", type: "relation")
        try persistence.commitBatch()
        XCTAssertTrue(persistence.hasEffectiveTitleTemplate(noteId: "plain", serverProfileId: "server1"), "via ~template")
    }

    func testTemplateTitleIsOwnOrInheritedOnTheTemplate() throws {
        try persistence.cacheBranch(from: TestFixtures.branchResponse(branchId: "b_tpl", noteId: "tpl", parentNoteId: "templates"), serverProfileId: "server1")
        XCTAssertFalse(persistence.templateGivesTitle(templateNoteId: "tpl", serverProfileId: "server1"))

        try cacheLabel("template:titleTemplate", value: "A", on: "templates")
        try persistence.commitBatch()
        XCTAssertFalse(persistence.templateGivesTitle(templateNoteId: "tpl", serverProfileId: "server1"), "not inheritable")

        try cacheLabel("template:titleTemplate", value: "A", on: "templates", inheritable: true)
        try persistence.commitBatch()
        XCTAssertTrue(persistence.templateGivesTitle(templateNoteId: "tpl", serverProfileId: "server1"), "inherited")
    }

    func testOfflineCreateFromATemplateThatNamesTitlesLeavesTitleToServer() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "parent", title: "Parent"), serverProfileId: "server1")
        try cacheLabel("template:titleTemplate", value: "Task", on: "tpl")
        try persistence.commitBatch()
        _ = try persistence.createOfflineChildNote(
            parentNoteId: "parent", title: "Note", noteType: "text", mime: "text/html", initialContent: "",
            serverProfileId: "server1",
            initialAttributes: [NoteCreationAttribute(type: "relation", name: "template", value: "tpl")],
            useParentTitleTemplate: true
        )
        let row = try XCTUnwrap(persistence.fetchPendingNoteCreations(serverProfileId: "server1").first)
        XCTAssertTrue(row.titleFromTemplate)
    }

    func testOfflineCreateLeavesTitleToServerOnlyWhenParentHasTitleTemplate() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "parent", title: "Parent"), serverProfileId: "server1")
        _ = try persistence.createOfflineChildNote(
            parentNoteId: "parent", title: "Note 01-01-2026 00:00:00", noteType: "text", mime: "text/html",
            initialContent: "", serverProfileId: "server1", useParentTitleTemplate: true
        )
        try cacheLabel("titleTemplate", value: "${now.format('YYYY')}", on: "parent")
        try persistence.commitBatch()
        _ = try persistence.createOfflineChildNote(
            parentNoteId: "parent", title: "Note 01-01-2026 00:00:01", noteType: "text", mime: "text/html",
            initialContent: "", serverProfileId: "server1", useParentTitleTemplate: true
        )
        _ = try persistence.createOfflineChildNote(
            parentNoteId: "parent", title: "Named", noteType: "text", mime: "text/html",
            initialContent: "", serverProfileId: "server1", useParentTitleTemplate: false
        )
        let flags = try persistence.fetchPendingNoteCreations(serverProfileId: "server1")
            .sorted { $0.queuedAt < $1.queuedAt }
            .map(\.titleFromTemplate)
        XCTAssertEqual(flags, [false, true, false])
    }

    // MARK: - Attributes

    func testCacheAttributes() throws {
        let attr = TestFixtures.attributeResponse(attributeId: "a1", noteId: "n1", name: "label1", value: "v1")
        try persistence.cacheAttributeBatch(from: attr, serverProfileId: "server1")
        try persistence.commitBatch()

        let fetched = try persistence.fetchCachedAttributes(noteId: "n1", serverProfileId: "server1")
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].name, "label1")
        XCTAssertEqual(fetched[0].value, "v1")
    }

    func testCachedNoteIdsWithLabelValueSkipsOtherDaysAndUncachedNotes() throws {
        for noteId in ["today", "yesterday"] {
            try persistence.cacheNote(from: TestFixtures.noteResponse(id: noteId, title: noteId), serverProfileId: "server1")
        }
        let labels = [("a1", "today", "2026-09-27"), ("a2", "yesterday", "2026-09-26"), ("a3", "gone", "2026-09-27")]
        for (attributeId, noteId, value) in labels {
            try persistence.cacheAttributeBatch(
                from: TestFixtures.attributeResponse(attributeId: attributeId, noteId: noteId, name: "dateNote", value: value),
                serverProfileId: "server1"
            )
        }
        try persistence.commitBatch()

        XCTAssertEqual(persistence.cachedNoteIds(withLabel: "dateNote", value: "2026-09-27", serverProfileId: "server1"), ["today"])
        XCTAssertEqual(persistence.cachedNoteIds(withLabel: "dateNote", value: "2026-09-27", serverProfileId: "server2"), [])
    }

    // MARK: - Drafts

    func testSaveAndLoadDraft() throws {
        try persistence.saveDraft(noteId: "n1", content: "Draft text", serverProfileId: "s1")

        let draft = try persistence.loadDraft(noteId: "n1", serverProfileId: "s1")
        XCTAssertNotNil(draft)
        XCTAssertEqual(draft?.content, "Draft text")
    }

    func testUpdateDraft() throws {
        try persistence.saveDraft(noteId: "n1", content: "V1", serverProfileId: "s1")
        try persistence.saveDraft(noteId: "n1", content: "V2", serverProfileId: "s1")

        let draft = try persistence.loadDraft(noteId: "n1", serverProfileId: "s1")
        XCTAssertEqual(draft?.content, "V2")
    }

    func testADraftThatSaysTheSameIsNotWrittenAgain() throws {
        try persistence.saveDraft(noteId: "n1", content: "V1", serverProfileId: "s1")
        let written = try XCTUnwrap(persistence.loadDraft(noteId: "n1", serverProfileId: "s1")?.savedAt)

        try persistence.saveDraft(noteId: "n1", content: "V1", serverProfileId: "s1")
        XCTAssertEqual(try persistence.loadDraft(noteId: "n1", serverProfileId: "s1")?.savedAt, written)

        try persistence.saveDraft(noteId: "n1", content: "V2", serverProfileId: "s1")
        let changed = try XCTUnwrap(persistence.loadDraft(noteId: "n1", serverProfileId: "s1"))
        XCTAssertEqual(changed.content, "V2")
        XCTAssertGreaterThan(changed.savedAt, written)

        // The note's body arrives while the draft is still open: the draft has to count as the newer one again.
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Note 1"), serverProfileId: "s1")
        let fetchedAt = Date.now
        try XCTUnwrap(persistence.fetchCachedNote(id: "n1", serverProfileId: "s1")).contentFetchedAt = fetchedAt
        try persistence.saveDraft(noteId: "n1", content: "V2", serverProfileId: "s1")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(persistence.loadDraft(noteId: "n1", serverProfileId: "s1")).savedAt, fetchedAt)
    }

    func testDeleteDraft() throws {
        try persistence.saveDraft(noteId: "n1", content: "Draft", serverProfileId: "s1")
        try persistence.deleteDraft(noteId: "n1", serverProfileId: "s1")

        let draft = try persistence.loadDraft(noteId: "n1", serverProfileId: "s1")
        XCTAssertNil(draft)
    }

    func testDraftIsolationBetweenProfiles() throws {
        try persistence.saveDraft(noteId: "n1", content: "Server1 draft", serverProfileId: "s1")
        try persistence.saveDraft(noteId: "n1", content: "Server2 draft", serverProfileId: "s2")

        let d1 = try persistence.loadDraft(noteId: "n1", serverProfileId: "s1")
        let d2 = try persistence.loadDraft(noteId: "n1", serverProfileId: "s2")
        XCTAssertEqual(d1?.content, "Server1 draft")
        XCTAssertEqual(d2?.content, "Server2 draft")
    }

    // MARK: - Sync Status

    func testSyncStatusUpdate() throws {
        try persistence.updateSyncStatus(domain: "tree", serverProfileId: "s1")

        let statuses = try persistence.fetchSyncStatuses(serverProfileId: "s1")
        XCTAssertEqual(statuses.count, 1)
        XCTAssertEqual(statuses[0].domain, "tree")
        XCTAssertNil(statuses[0].lastError)
    }

    func testSyncErrorRecording() throws {
        try persistence.recordSyncError(domain: "tree", error: "Connection failed", serverProfileId: "s1")

        let statuses = try persistence.fetchSyncStatuses(serverProfileId: "s1")
        XCTAssertEqual(statuses[0].lastError, "Connection failed")

        // Successful sync clears error
        try persistence.updateSyncStatus(domain: "tree", serverProfileId: "s1")
        let updated = try persistence.fetchSyncStatuses(serverProfileId: "s1")
        XCTAssertNil(updated[0].lastError)
    }

    // MARK: - Recent Notes

    func testRecordAndFetchRecentNotes() throws {
        try persistence.recordRecentNote(noteId: "n1", title: "Note 1", noteType: "text", serverProfileId: "s1")
        try persistence.recordRecentNote(noteId: "n2", title: "Note 2", noteType: "code", serverProfileId: "s1")

        let recents = try persistence.fetchRecentNotes(serverProfileId: "s1")
        XCTAssertEqual(recents.count, 2)
        XCTAssertEqual(recents[0].noteId, "n2") // Most recent first
    }

    func testRecordRecentNoteUpdatesTimestamp() throws {
        try persistence.recordRecentNote(noteId: "n1", title: "Old Title", noteType: "text", serverProfileId: "s1")
        try persistence.recordRecentNote(noteId: "n1", title: "New Title", noteType: "text", serverProfileId: "s1")

        let recents = try persistence.fetchRecentNotes(serverProfileId: "s1")
        XCTAssertEqual(recents.count, 1)
        XCTAssertEqual(recents[0].title, "New Title")
    }

    // MARK: - Recent Searches

    func testDeleteAndClearRecentSearches() throws {
        try persistence.recordRecentSearch(query: "alpha", serverProfileId: "s1")
        try persistence.recordRecentSearch(query: "beta", serverProfileId: "s1")
        try persistence.recordRecentSearch(query: "gamma", serverProfileId: "s2")

        var s1 = try persistence.fetchRecentSearches(serverProfileId: "s1")
        XCTAssertEqual(Set(s1.map(\.query)), ["alpha", "beta"])

        try persistence.deleteRecentSearch(id: s1.first(where: { $0.query == "alpha" })!.id)
        s1 = try persistence.fetchRecentSearches(serverProfileId: "s1")
        XCTAssertEqual(s1.map(\.query), ["beta"])

        try persistence.clearRecentSearches(serverProfileId: "s1")
        XCTAssertTrue(try persistence.fetchRecentSearches(serverProfileId: "s1").isEmpty)
        XCTAssertEqual(try persistence.fetchRecentSearches(serverProfileId: "s2").map(\.query), ["gamma"])
    }

    // MARK: - Reads through their own context

    func testCachedImageDataReturnsTheStoredBytes() throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        try persistence.cacheImage(entityId: "img1", entityType: "images", data: bytes, mime: "image/png", serverProfileId: "s1")

        XCTAssertEqual(try persistence.cachedImageData(entityId: "img1", entityType: "images", serverProfileId: "s1"), bytes)
        XCTAssertNil(try persistence.cachedImageData(entityId: "img1", entityType: "images", serverProfileId: "s2"))
        XCTAssertNil(try persistence.cachedImageData(entityId: "missing", entityType: "images", serverProfileId: "s1"))
    }

    /// The whole-server reconcile saves from a context of its own; notes the main context already holds must show it.
    func testWholeServerReconcileReachesNotesTheMainContextAlreadyHolds() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "p", title: "Parent"), serverProfileId: "s1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "c", title: "Child", parentNoteIds: ["p"]), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "branch_p_c", noteId: "c", parentNoteId: "p"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()
        let held = try XCTUnwrap(persistence.fetchCachedNote(id: "p", serverProfileId: "s1"))
        XCTAssertEqual(held.childNoteIds, [])

        let changed = try persistence.reconcileCachedNoteBranchesMetadata(serverProfileId: "s1")

        XCTAssertGreaterThan(changed, 0)
        XCTAssertEqual(try persistence.fetchCachedNote(id: "p", serverProfileId: "s1")?.childNoteIds, ["c"])
        XCTAssertEqual(held.childNoteIds, ["c"])
    }

    // MARK: - Cleanup

    func testDeleteCachedNotesPurgesAuxiliaryStores() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Note"), serverProfileId: "s1")
        try persistence.commitBatch()
        try persistence.recordRecentNote(noteId: "n1", title: "Note", noteType: "text", serverProfileId: "s1")
        try persistence.addFavorite(noteId: "n1", title: "Note", noteType: "text", serverProfileId: "s1")
        _ = try persistence.addOpenNoteTab(noteId: "n1", title: "Note", noteType: "text", serverProfileId: "s1")
        try persistence.saveDraft(noteId: "n1", content: "draft", serverProfileId: "s1")
        try persistence.cacheImage(entityId: "n1", entityType: "notes", data: Data("x".utf8), mime: "image/png", serverProfileId: "s1")
        GhostNoteTracker.shared.add("n1", serverProfileId: "s1")

        try persistence.deleteCachedNotes(noteIds: ["n1"], serverProfileId: "s1")

        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
        XCTAssertEqual(try persistence.fetchRecentNotes(serverProfileId: "s1").count, 0)
        XCTAssertEqual(try persistence.fetchFavorites(serverProfileId: "s1").count, 0)
        XCTAssertEqual(try persistence.fetchOpenNoteTabs(serverProfileId: "s1").count, 0)
        XCTAssertNil(try persistence.loadDraft(noteId: "n1", serverProfileId: "s1"))
        XCTAssertNil(try persistence.fetchCachedImage(entityId: "n1", entityType: "notes", serverProfileId: "s1"))
        XCTAssertFalse(GhostNoteTracker.shared.contains("n1", serverProfileId: "s1"))
    }

    func testOfflineQueuedDeletionPreservesGhost() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Note"), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b1", noteId: "n1", parentNoteId: "root"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        try persistence.enqueueOfflineNoteDeletion(noteId: "n1", serverProfileId: "s1")

        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
        XCTAssertTrue(GhostNoteTracker.shared.contains("n1", serverProfileId: "s1"))
        XCTAssertEqual(try persistence.pendingDeletionNoteIds(serverProfileId: "s1"), ["n1"])
        XCTAssertEqual(try persistence.fetchPendingNoteDeletions(serverProfileId: "s1").first?.eraseNotes, false)
    }

    func testOfflineQueuedDeletionCanRequestPermanentErase() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Note"), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b1", noteId: "n1", parentNoteId: "root"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        try persistence.enqueueOfflineNoteDeletion(noteId: "n1", serverProfileId: "s1", eraseNotes: true)

        let pending = try persistence.fetchPendingNoteDeletions(serverProfileId: "s1")
        XCTAssertEqual(pending.map(\.noteId), ["n1"])
        XCTAssertEqual(pending.first?.eraseNotes, true)
    }

    func testPruneStaleBranchesUnderParentRemovesOrphanedNote() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Gone"), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b1", noteId: "n1", parentNoteId: "root"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        let pruned = try persistence.pruneStaleBranchesUnderParent(
            parentNoteId: "root",
            liveBranchIds: [],
            serverProfileId: "s1",
            hiddenNoteIds: []
        )

        XCTAssertEqual(pruned, 2)
        XCTAssertEqual(try persistence.fetchCachedChildren(parentNoteId: "root", serverProfileId: "s1").count, 0)
        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
    }

    func testPruneStaleBranchesUnderParentKeepsNoteWithOtherPlacements() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1", title: "Clone"), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b-root", noteId: "n1", parentNoteId: "root"),
            serverProfileId: "s1"
        )
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b-other", noteId: "n1", parentNoteId: "other"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        let pruned = try persistence.pruneStaleBranchesUnderParent(
            parentNoteId: "root",
            liveBranchIds: [],
            serverProfileId: "s1",
            hiddenNoteIds: []
        )

        XCTAssertEqual(pruned, 1)
        XCTAssertNil(try persistence.fetchCachedBranch(noteId: "n1", parentNoteId: "root", serverProfileId: "s1"))
        XCTAssertNotNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
        XCTAssertNotNil(try persistence.fetchCachedBranch(noteId: "n1", parentNoteId: "other", serverProfileId: "s1"))
    }

    func testDeleteCachedBranchAndReconcilePlacementUpdatesParent() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "parent", title: "Parent", childNoteIds: ["child"], childBranchIds: ["b1"]), serverProfileId: "s1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "child", title: "Child"), serverProfileId: "s1")
        try persistence.cacheBranch(
            from: TestFixtures.branchResponse(branchId: "b1", noteId: "child", parentNoteId: "parent"),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        try persistence.deleteCachedBranchAndReconcilePlacement(
            branchId: "b1",
            noteId: "child",
            parentNoteId: "parent",
            serverProfileId: "s1",
            hiddenNoteIds: []
        )

        let parent = try persistence.fetchCachedNote(id: "parent", serverProfileId: "s1")
        XCTAssertEqual(parent?.childBranchIds, [])
        XCTAssertEqual(parent?.childNoteIds, [])
        XCTAssertNil(try persistence.fetchCachedNote(id: "child", serverProfileId: "s1"))
    }

    func testClearCache() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1"), serverProfileId: "s1")
        try persistence.commitBatch()
        try persistence.cacheBranch(from: TestFixtures.branchResponse(), serverProfileId: "s1")
        try persistence.saveDraft(noteId: "n1", content: "draft", serverProfileId: "s1")

        try persistence.clearCache(for: "s1")

        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
        XCTAssertNil(try persistence.loadDraft(noteId: "n1", serverProfileId: "s1"))
    }

    func testClearCacheDoesNotAffectOtherProfiles() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n1"), serverProfileId: "s1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n2"), serverProfileId: "s2")
        try persistence.commitBatch()

        try persistence.clearCache(for: "s1")

        XCTAssertNil(try persistence.fetchCachedNote(id: "n1", serverProfileId: "s1"))
        XCTAssertNotNil(try persistence.fetchCachedNote(id: "n2", serverProfileId: "s2"))
    }

    // MARK: - Offline note creation

    func testCreateOfflineChildNoteIsImmediatelyFetchable() throws {
        let parent = TestFixtures.noteResponse(id: "parent1", title: "Parent")
        try persistence.cacheNote(from: parent, serverProfileId: "s1")
        try persistence.commitBatch()

        let (noteId, branchId) = try persistence.createOfflineChildNote(
            parentNoteId: "parent1",
            title: "New Child",
            noteType: "text",
            mime: "text/html",
            initialContent: "<p>hello</p>",
            serverProfileId: "s1"
        )

        XCTAssertTrue(noteId.isOfflineLocalNoteId)
        XCTAssertTrue(branchId.hasPrefix("olb_"))

        let cached = try persistence.fetchCachedNote(id: noteId, serverProfileId: "s1")
        XCTAssertNotNil(cached)
        XCTAssertEqual(cached?.title, "New Child")
        XCTAssertEqual(String(data: cached?.content ?? Data(), encoding: .utf8), "<p>hello</p>")

        let pending = try persistence.fetchPendingNoteCreations(serverProfileId: "s1")
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].localNoteId, noteId)
    }

    func testPurgeCachedSubtreeSkipsWhenRootNotCached() throws {
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(id: "child", title: "Child", parentNoteIds: ["rootA"]),
            serverProfileId: "s1"
        )
        try persistence.commitBatch()
        try persistence.purgeCachedSubtreeIfRootCached(rootNoteId: "rootA", serverProfileId: "s1")
        XCTAssertNotNil(try persistence.fetchCachedNote(id: "child", serverProfileId: "s1"))
    }

    func testPurgeCachedSubtreeRemovesDescendantsAndReferencedImages() throws {
        let html = #"<img src="api/attachments/att99/file">"#
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(
                id: "rootA",
                title: "Root",
                parentNoteIds: ["root"],
                childNoteIds: ["child"]
            ),
            serverProfileId: "s1"
        )
        try persistence.cacheNote(
            from: TestFixtures.noteResponse(id: "child", title: "Child", parentNoteIds: ["rootA"]),
            serverProfileId: "s1"
        )
        try persistence.cacheNoteContent("child", content: Data(html.utf8), serverProfileId: "s1")
        try persistence.cacheImage(
            entityId: "att99",
            entityType: "attachments",
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mime: "image/png",
            serverProfileId: "s1"
        )
        try persistence.commitBatch()

        try persistence.purgeCachedSubtreeIfRootCached(rootNoteId: "rootA", serverProfileId: "s1")

        XCTAssertNil(try persistence.fetchCachedNote(id: "rootA", serverProfileId: "s1"))
        XCTAssertNil(try persistence.fetchCachedNote(id: "child", serverProfileId: "s1"))
        XCTAssertNil(try persistence.fetchCachedImage(entityId: "att99", entityType: "attachments", serverProfileId: "s1"))
    }

    func testFetchCachedNotesEditedOnISODay() throws {
        try cacheNoteWithUTC(id: "day", title: "29 - Friday", utc: "2026-08-29T08:00:00.000Z")
        try cacheNoteWithUTC(id: "alpha", title: "Alpha", utc: "2026-08-29T18:00:00.000Z")
        try cacheNoteWithUTC(id: "beta", title: "Beta", utc: "2026-08-29 09:00:00.000Z")
        try cacheNoteWithUTC(id: "next", title: "Next day", utc: "2026-08-30T00:00:00.000Z")
        try cacheNoteWithUTC(id: "blank", title: "   ", utc: "2026-08-29T12:00:00.000Z")
        try cacheNoteWithUTC(id: "other", title: "Other profile", utc: "2026-08-29T12:00:00.000Z", profile: "s2")

        let hits = try persistence.fetchCachedNotesEditedOnISODay(
            dayISO: "2026-08-29",
            excludingNoteId: "day",
            serverProfileId: "server1",
            limit: 10
        )
        XCTAssertEqual(hits.map(\.noteId), ["alpha", "beta"])
        XCTAssertEqual(hits.map(\.title), ["Alpha", "Beta"])
    }

    // MARK: - Body staleness (blob ids)

    func testBodyIsStaleOnlyWhenItsBlobIdDiffersFromTheNotes() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "same", blobId: "b1"), serverProfileId: "server1")
        try persistence.cacheNoteContent("same", content: Data("x".utf8), serverProfileId: "server1", contentBlobId: "b1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "changed", blobId: "b1"), serverProfileId: "server1")
        try persistence.cacheNoteContent("changed", content: Data("x".utf8), serverProfileId: "server1", contentBlobId: "b1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "changed", blobId: "b2"), serverProfileId: "server1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "empty"), serverProfileId: "server1")

        // Dates alone would call "same" stale; its blob id says it isn't.
        let serverDates = ["same": "2030-01-01 00:00:00.000Z", "changed": "", "empty": ""]
        let needing = try persistence.fetchNotesNeedingContent(serverProfileId: "server1", serverModifiedAfter: serverDates)
        XCTAssertEqual(Set(needing), ["changed", "empty"])
    }

    func testBodyCachedBeforeBlobIdsComparesDatesOnceThenAdoptsTheBlobId() throws {
        try cacheNoteWithUTC(id: "legacy", title: "Legacy", utc: "2026-01-01 00:00:00.000Z")
        try cacheNoteWithUTC(id: "legacyStale", title: "Stale", utc: "2026-01-01 00:00:00.000Z")
        XCTAssertNil(try persistence.fetchCachedNote(id: "legacy", serverProfileId: "server1")?.contentBlobId)

        let needing = try persistence.fetchNotesNeedingContent(
            serverProfileId: "server1",
            serverModifiedAfter: ["legacy": "2026-01-01 00:00:00.000Z", "legacyStale": "2026-05-01 00:00:00.000Z"]
        )
        XCTAssertEqual(needing, ["legacyStale"])
        XCTAssertEqual(try persistence.fetchCachedNote(id: "legacy", serverProfileId: "server1")?.contentBlobId, "blob-legacy")
        XCTAssertNil(try persistence.fetchCachedNote(id: "legacyStale", serverProfileId: "server1")?.contentBlobId)
    }

    func testUnprotectedContentCheckSkipsProtectedAndUncachedNotes() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "secret", isProtected: true), serverProfileId: "server1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "plain"), serverProfileId: "server1")
        let candidates = ["secret": "", "plain": "", "unknown": ""]

        XCTAssertEqual(try persistence.fetchNotesNeedingContent(serverProfileId: "server1", serverModifiedAfter: candidates), ["plain"])
        XCTAssertEqual(try persistence.fetchProtectedNotesNeedingContent(serverProfileId: "server1", serverModifiedAfter: candidates), ["secret"])
    }

    func testCacheSizeSumsRecordedSizesAndMeasuresOlderRowsOnce() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "sized"), serverProfileId: "server1")
        try persistence.cacheNoteContent("sized", content: Data(count: 1_000), serverProfileId: "server1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "older"), serverProfileId: "server1")
        try persistence.cacheNoteContent("older", content: Data(count: 300), serverProfileId: "server1")
        let older = try XCTUnwrap(persistence.fetchCachedNote(id: "older", serverProfileId: "server1"))
        older.contentByteCount = nil
        try persistence.cacheImage(entityId: "img", entityType: "attachments", data: Data(count: 50), mime: "image/png", serverProfileId: "server1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "noBody"), serverProfileId: "server1")

        XCTAssertEqual(try persistence.estimateCacheSizeInBytes(for: "server1"), 1_350)
        XCTAssertEqual(older.contentByteCount, 300)
        XCTAssertEqual(try persistence.estimateCacheSizeInBytes(for: "other"), 0)
    }

    func testTitleSearchMatchesInTheStoreUpToTheLimit() throws {
        for (id, title) in [("n1", "Grocery list"), ("n2", "Café notes"), ("n3", "Weekly GROCERY run"), ("n4", "Unrelated")] {
            try persistence.cacheNote(from: TestFixtures.noteResponse(id: id, title: title), serverProfileId: "server1")
        }
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "n5", title: "grocery elsewhere"), serverProfileId: "server2")

        XCTAssertEqual(Set(try persistence.fetchCachedNotes(titleContaining: "grocery", serverProfileId: "server1", limit: 30).map(\.noteId)), ["n1", "n3"])
        XCTAssertEqual(try persistence.fetchCachedNotes(titleContaining: "cafe", serverProfileId: "server1", limit: 30).map(\.noteId), ["n2"])
        XCTAssertEqual(try persistence.fetchCachedNotes(titleContaining: "grocery", serverProfileId: "server1", limit: 1).count, 1)
    }

    func testRememberedIconIsDroppedWhenTheStoreSaves() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "folder", parentNoteIds: ["root"], childNoteIds: ["leaf"]), serverProfileId: "server1")
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "leaf", parentNoteIds: ["folder"]), serverProfileId: "server1")
        try persistence.cacheBranch(from: TestFixtures.branchResponse(branchId: "branch_folder_leaf", noteId: "leaf", parentNoteId: "folder"), serverProfileId: "server1")
        try persistence.cacheAttributeBatch(
            from: AttributeResponse(attributeId: "icon", noteId: "folder", type: "label", name: "iconClass", value: "bx bx-star", position: 10, isInheritable: true, utcDateModified: nil),
            serverProfileId: "server1"
        )
        try persistence.commitBatch()
        XCTAssertEqual(persistence.cachedEffectiveNoteIconClass(noteId: "leaf", serverProfileId: "server1"), "bx bx-star")
        XCTAssertEqual(persistence.cachedEffectiveNoteIconClass(noteId: "folder", serverProfileId: "server1"), "bx bx-star")

        try persistence.setCachedIconClass("bx bx-moon", noteId: "folder", serverProfileId: "server1")
        XCTAssertEqual(persistence.cachedEffectiveNoteIconClass(noteId: "folder", serverProfileId: "server1"), "bx bx-moon")
    }

    /// A clipping whose globe `#iconClass` Trilium v0.107 deleted shows its `#clipType` icon, unless it inherits one.
    func testClippingWithoutIconClassShowsItsClipType() throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: "clip", parentNoteIds: ["root"]), serverProfileId: "server1")
        try persistence.cacheAttributeBatch(
            from: AttributeResponse(attributeId: "ct", noteId: "clip", type: "label", name: "clipType", value: "clippings", position: 10, isInheritable: false, utcDateModified: nil),
            serverProfileId: "server1"
        )
        try persistence.commitBatch()
        XCTAssertEqual(persistence.cachedEffectiveNoteIconClass(noteId: "clip", serverProfileId: "server1"), "bx bx-paperclip")

        try persistence.setCachedIconClass("bx bx-star", noteId: "clip", serverProfileId: "server1")
        XCTAssertEqual(persistence.cachedEffectiveNoteIconClass(noteId: "clip", serverProfileId: "server1"), "bx bx-star", "its own icon wins")
    }

    func testEachServerKeepsItsOwnRowsForTheSameIds() throws {
        // Every Trilium server has `root` and system notes like `_hidden`, with the same branch ids under them.
        for (profile, title) in [("serverA", "Root A"), ("serverB", "Root B")] {
            try persistence.cacheNote(from: TestFixtures.noteResponse(id: "root", title: title, parentNoteIds: []), serverProfileId: profile)
            try persistence.cacheNote(from: TestFixtures.noteResponse(id: "_hidden", title: "Hidden \(profile)"), serverProfileId: profile)
            try persistence.cacheBranchBatch(
                from: TestFixtures.branchResponse(branchId: "root__hidden", noteId: "_hidden", parentNoteId: "root"),
                serverProfileId: profile
            )
            try persistence.cacheAttributeBatch(
                from: TestFixtures.attributeResponse(attributeId: "_hiddenIcon", noteId: "_hidden", name: "iconClass", value: "bx bx-\(profile)"),
                serverProfileId: profile
            )
        }
        try persistence.commitBatch()

        XCTAssertEqual(try persistence.fetchCachedNote(id: "root", serverProfileId: "serverA")?.title, "Root A")
        XCTAssertEqual(try persistence.fetchCachedNote(id: "root", serverProfileId: "serverB")?.title, "Root B")
        XCTAssertNotNil(try persistence.fetchCachedBranch(branchId: "root__hidden", serverProfileId: "serverA"))
        XCTAssertNotNil(try persistence.fetchCachedBranch(branchId: "root__hidden", serverProfileId: "serverB"))
        XCTAssertEqual(try persistence.fetchCachedAttributes(noteId: "_hidden", serverProfileId: "serverA").map(\.value), ["bx bx-serverA"])

        try persistence.clearCache(for: "serverA")
        XCTAssertNil(try persistence.fetchCachedNote(id: "root", serverProfileId: "serverA"))
        XCTAssertEqual(try persistence.fetchCachedNote(id: "root", serverProfileId: "serverB")?.title, "Root B")
        XCTAssertNotNil(try persistence.fetchCachedBranch(branchId: "root__hidden", serverProfileId: "serverB"))
    }

    private func cacheNoteWithUTC(id: String, title: String, utc: String, profile: String = "server1") throws {
        try persistence.cacheNote(from: TestFixtures.noteResponse(id: id, title: title), serverProfileId: profile)
        try persistence.cacheNoteContent(id, content: Data("<p></p>".utf8), serverProfileId: profile, utcDateModified: utc)
    }

    // MARK: - Values screens keep

    /// Screens keep values, not models: when a note is deleted (sync does it from its own context), its tab, favorite
    /// and recent rows go, and the values fetched before still read fine. Favorites and Recents are told to reload.
    func testFetchedTabsFavoritesAndRecentsOutliveTheirDeletedRows() throws {
        let profileId = "s1"
        try persistence.addOpenNoteTab(noteId: "n1", title: "Tab", noteType: "text", serverProfileId: profileId)
        try persistence.addFavorite(noteId: "n1", title: "Fav", noteType: "text", serverProfileId: profileId)
        try persistence.recordRecentNote(noteId: "n1", title: "Recent", noteType: "code", serverProfileId: profileId)
        let tabs = try persistence.fetchOpenNoteTabs(serverProfileId: profileId)
        let tab = try XCTUnwrap(persistence.fetchOpenNoteTab(id: try XCTUnwrap(tabs.first?.id), serverProfileId: profileId))
        let favorites = try persistence.fetchFavorites(serverProfileId: profileId)
        let recent = try XCTUnwrap(persistence.fetchRecentNote(noteId: "n1", serverProfileId: profileId))
        let favoritesChanged = expectation(forNotification: .favoritesChanged, object: nil)
        let recentsChanged = expectation(forNotification: .recentsChanged, object: nil)

        try persistence.deleteCachedNotes(noteIds: ["n1"], serverProfileId: profileId)

        wait(for: [favoritesChanged, recentsChanged], timeout: 2)
        XCTAssertTrue(try persistence.fetchOpenNoteTabs(serverProfileId: profileId).isEmpty)
        XCTAssertTrue(try persistence.fetchFavorites(serverProfileId: profileId).isEmpty)
        XCTAssertNil(try persistence.fetchRecentNote(noteId: "n1", serverProfileId: profileId))
        XCTAssertEqual(tabs.map(\.title), ["Tab"])
        XCTAssertEqual(tab.noteId, "n1")
        XCTAssertEqual(favorites.map(\.title), ["Fav"])
        XCTAssertEqual(recent.noteType, "code")
    }
}
