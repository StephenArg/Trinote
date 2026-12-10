import XCTest
@testable import Trinote

/// The notification list kept per server (Trilium sync 42): badge, answers shown at once and sent later, the saved
/// list offline, transients, and the text a card shows.
@MainActor
final class NotificationCenterStoreTests: XCTestCase {

    // MARK: - Fixtures

    static func item(
        _ n: Int,
        state: String = "pending",
        type: String = "standard",
        level: String = "medium",
        category: String = "general",
        title: String? = nil,
        description: String? = nil,
        noteId: String? = nil,
        sensitive: Bool? = nil,
        protectedTitle: String? = nil,
        protectedDescription: String? = nil
    ) -> TriliumNotificationItem {
        TriliumNotificationItem(
            notificationId: "g\(n)", id: "n\(n)", raisedAt: "2026-12-09 12:0\(n):00.000Z",
            category: category, type: type, attentionLevel: level, state: state,
            noteId: noteId, title: title, description: description,
            sensitive: sensitive, protectedTitle: protectedTitle, protectedDescription: protectedDescription
        )
    }

    private func item(_ n: Int, state: String = "pending", type: String = "standard") -> TriliumNotificationItem {
        Self.item(n, state: state, type: type)
    }

    private final class Online: @unchecked Sendable { var value = true }

    private struct Fixture {
        let store: NotificationCenterStore
        let client: MockTriliumClient
        let queue: NotificationActionQueue
        let online: Online
        let directory: URL
        let defaults: UserDefaults
    }

    private func makeFixture(directory: URL? = nil, defaults: UserDefaults? = nil, client: MockTriliumClient? = nil) -> Fixture {
        let directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("NotificationCenterStoreTests-\(UUID().uuidString)", isDirectory: true)
        let defaults = defaults ?? {
            let name = "NotificationCenterStoreTests.\(UUID().uuidString)"
            let suite = UserDefaults(suiteName: name)!
            addTeardownBlock { suite.removePersistentDomain(forName: name) }
            return suite
        }()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let queue = NotificationActionQueue(fileURL: directory.appendingPathComponent("pending-actions.json"))
        let client = client ?? MockTriliumClient(baseURL: URL(string: "https://trilium.test")!)
        let online = Online()
        let store = NotificationCenterStore(queue: queue, defaults: defaults, directory: directory)
        store.configure(client: { client }, isOnline: { online.value })
        return Fixture(store: store, client: client, queue: queue, online: online, directory: directory, defaults: defaults)
    }

    private func page(_ items: [TriliumNotificationItem], next: String? = nil, transientSeq: Int? = nil,
                      transients: [TriliumTransientNotification]? = nil) -> TriliumNotificationPage {
        TriliumNotificationPage(
            notifications: items, next: next, changeId: 1,
            counts: TriliumNotificationCounts(
                total: items.count,
                pending: items.filter(\.isPending).count,
                unread: items.filter(\.isUnread).count
            ),
            transients: transients, transientSeq: transientSeq
        )
    }

    // MARK: - Badge

    func testBadgeCountsLikeTriliumsBell() {
        XCTAssertNil(NotificationCenterStore.badgeText(pending: 0))
        XCTAssertEqual(NotificationCenterStore.badgeText(pending: 5), "5")
        XCTAssertEqual(NotificationCenterStore.badgeText(pending: 99), "99")
        XCTAssertEqual(NotificationCenterStore.badgeText(pending: 100), "99+")
    }

    // MARK: - Answers applied to a page

    func testMarksMoveForwardOnlyAndKeepTheCounts() {
        var shown = page([item(1), item(2, state: "seen"), item(3, state: "read")])
        let all = [item(1), item(2), item(3)].map(\.ref)
        NotificationCenterStore.applyQueued([.init(profileId: "p", kind: .state, value: "seen", refs: all)], to: &shown)
        XCTAssertEqual(shown.notifications.map(\.state), ["seen", "seen", "read"], "read never goes back to seen")
        XCTAssertEqual(shown.counts?.pending, 0)
        XCTAssertEqual(shown.counts?.unread, 2)

        NotificationCenterStore.applyQueued([.init(profileId: "p", kind: .state, value: "read", refs: [item(1).ref])], to: &shown)
        XCTAssertEqual(shown.notifications.map(\.state), ["read", "seen", "read"])
        XCTAssertEqual(shown.counts?.unread, 1)
    }

    func testRemoveLeavesPersistentCardsAndDismissAnywayTakesThem() {
        var shown = page([item(1), item(2, type: "persistent")])
        let refs = [item(1).ref, item(2).ref]
        NotificationCenterStore.applyQueued([.init(profileId: "p", kind: .dismiss, value: "user", refs: refs)], to: &shown)
        XCTAssertEqual(shown.notifications.map(\.notificationId), ["g2"])
        XCTAssertEqual(shown.counts?.total, 1)
        XCTAssertEqual(shown.counts?.pending, 1)

        NotificationCenterStore.applyQueued([.init(profileId: "p", kind: .dismiss, value: "force", refs: [item(2).ref])], to: &shown)
        XCTAssertTrue(shown.notifications.isEmpty)
        XCTAssertEqual(shown.counts, TriliumNotificationCounts(total: 0, pending: 0, unread: 0))
    }

    // MARK: - Store

    func testKeepsTheLastListForOffline() async {
        let first = makeFixture()
        await first.client.setNotificationPage(page([item(1), item(2, state: "read")]))
        first.store.activate(profileId: "p1")
        await first.store.refresh()
        XCTAssertEqual(first.store.items.map(\.notificationId), ["g1", "g2"])
        XCTAssertFalse(first.store.isShowingSavedList)
        XCTAssertEqual(first.store.badgeText, "1")
        XCTAssertTrue(first.store.hasUnread)

        // Next launch, offline.
        let second = makeFixture(directory: first.directory, defaults: first.defaults)
        second.online.value = false
        second.store.activate(profileId: "p1")
        XCTAssertTrue(second.store.hasSavedList)
        XCTAssertTrue(second.store.isShowingSavedList)
        XCTAssertEqual(second.store.items.map(\.notificationId), ["g1", "g2"])
        await second.store.refresh()
        let reads = await second.client.notificationReads
        XCTAssertTrue(reads.isEmpty)

        // Another server has its own list.
        second.store.activate(profileId: "p2")
        XCTAssertTrue(second.store.items.isEmpty)
        XCTAssertFalse(second.store.hasSavedList)
    }

    func testOfflineAnswersShowAtOnceAndGoFirstOnTheNextRead() async {
        let f = makeFixture()
        await f.client.setNotificationPage(page([item(1), item(2)]))
        f.store.activate(profileId: "p1")
        await f.store.refresh()

        f.online.value = false
        await f.store.markRead([f.store.items[0]])
        _ = await f.store.dismiss([f.store.items[1]], force: false)
        XCTAssertEqual(f.store.items.map(\.notificationId), ["g1"])
        XCTAssertEqual(f.store.items.first?.state, "read")
        XCTAssertEqual(f.store.counts?.unread, 0)
        let waiting = await f.queue.pending(profileId: "p1")
        XCTAssertEqual(waiting.map(\.kind), [.state, .dismiss])

        f.online.value = true
        await f.client.setNotificationPage(page([item(1, state: "read")]))
        await f.store.refresh()
        let stateCalls = await f.client.notificationStateCalls
        let dismissCalls = await f.client.notificationDismissCalls
        XCTAssertEqual(stateCalls.map(\.state), ["read"])
        XCTAssertEqual(stateCalls.first?.refs, [item(1).ref])
        XCTAssertEqual(dismissCalls.map(\.reason), ["user"])
        let left = await f.queue.pending(profileId: "p1")
        XCTAssertTrue(left.isEmpty)
    }

    func testAnswersStillWaitingStayAppliedToTheServersList() async {
        let f = makeFixture()
        await f.client.setNotificationPage(page([item(1)]))
        f.store.activate(profileId: "p1")
        f.online.value = false
        await f.store.refresh()
        // Nothing read yet; answer offline anyway (the saved list is empty, the answer still waits).
        await f.queue.enqueue(.init(profileId: "p1", kind: .state, value: "read", refs: [item(1).ref]))

        // The server is reachable for reads, but the answer can't go yet.
        f.online.value = true
        await f.client.setNotificationActionError(APIError.networkUnavailable)
        await f.store.refresh()
        XCTAssertEqual(f.store.items.first?.state, "read")
        XCTAssertEqual(f.store.counts?.pending, 0)
        let waiting = await f.queue.pending(profileId: "p1")
        XCTAssertEqual(waiting.count, 1)
    }

    func testARefusedAnswerIsDroppedNotRetried() async {
        let f = makeFixture()
        await f.queue.enqueue(.init(profileId: "p1", kind: .state, value: "read", refs: [item(1).ref]))
        await f.client.setNotificationActionError(TriliumNotificationAPIError(code: "not-found", statusCode: 404))
        let sent = await f.queue.flush(profileId: "p1", client: f.client)
        XCTAssertEqual(sent, 1)
        let waiting = await f.queue.pending(profileId: "p1")
        XCTAssertTrue(waiting.isEmpty)
    }

    func testClearAllKeepsPersistentCards() async {
        let f = makeFixture()
        await f.client.setNotificationPage(page([item(1), item(2, type: "persistent"), item(3, state: "read")]))
        f.store.activate(profileId: "p1")
        await f.store.refresh()
        await f.store.clearAll()
        XCTAssertEqual(f.store.items.map(\.notificationId), ["g2"])
        let calls = await f.client.notificationDismissCalls
        XCTAssertEqual(calls.first?.refs, [item(1).ref, item(3).ref])
        XCTAssertEqual(calls.first?.reason, "user")
    }

    func testMarkAllAsReadReadsThePagesNotShownYet() async {
        let f = makeFixture()
        await f.client.setNotificationPage(page([item(1)], next: "c2"))
        await f.client.setNotificationPage(page([item(2), item(3, state: "read")]), after: "c2")
        f.store.activate(profileId: "p1")
        await f.store.refresh()
        await f.store.markAllRead()
        let calls = await f.client.notificationStateCalls
        XCTAssertEqual(calls.first?.refs, [item(1).ref, item(2).ref])
        XCTAssertEqual(calls.first?.state, "read")
    }

    func testTransientMessagesApplyInOrder() async {
        let f = makeFixture()
        let t1 = TriliumTransientNotification(id: "t1", title: "Export", progress: 0.1)
        await f.client.setNotificationPage(page([], transientSeq: 4, transients: [t1]))
        f.store.activate(profileId: "p1")
        await f.store.refresh()
        XCTAssertEqual(f.store.transients.map(\.id), ["t1"])

        var t1Later = t1
        t1Later.progress = 0.6
        let t2 = TriliumTransientNotification(id: "t2", title: "Import")
        f.store.applyTransientMessage(seq: 5, changed: [t1Later, t2], removed: [])
        XCTAssertEqual(f.store.transients.map(\.id), ["t1", "t2"])
        XCTAssertEqual(f.store.transients.first?.progress, 0.6)

        f.store.applyTransientMessage(seq: 5, changed: [], removed: ["t1"])
        XCTAssertEqual(f.store.transients.count, 2, "a message already applied is skipped")
        f.store.applyTransientMessage(seq: 6, changed: [], removed: ["t1"])
        XCTAssertEqual(f.store.transients.map(\.id), ["t2"])
        f.store.applyTransientMessage(seq: 8, changed: [], removed: ["t2"])
        XCTAssertEqual(f.store.transients.map(\.id), ["t2"], "after a gap the list is read again instead")
    }

    func testSilentIsKeptPerServer() {
        let f = makeFixture()
        f.store.activate(profileId: "p1")
        f.store.setSilent(true)
        f.store.activate(profileId: "p2")
        XCTAssertFalse(f.store.isSilent)
        f.store.activate(profileId: "p1")
        XCTAssertTrue(f.store.isSilent)
    }

    // MARK: - Text

    private func text(_ item: TriliumNotificationItem, noteTitle: String? = nil, isNoteProtected: Bool? = false,
                      session: Bool = false, scope: NotificationText.Scope = .panel) -> NotificationText {
        NotificationText.read(item, noteTitle: noteTitle, isNoteProtected: isNoteProtected, isSessionOpen: session, scope: scope)
    }

    func testPlainCardsShowTheirTitleThenTheNotesThenTheCategorys() {
        XCTAssertEqual(text(Self.item(1, title: "Backup done", description: "3 files")).title, "Backup done")
        XCTAssertEqual(text(Self.item(1, noteId: "a"), noteTitle: "Groceries").title, "Groceries")
        XCTAssertEqual(text(Self.item(1, category: "reminder")).title, "Reminder")
        XCTAssertEqual(text(Self.item(1, category: "softwareUpdate")).title, "Software update")
        XCTAssertFalse(text(Self.item(1, title: "x")).isPrivateTextHidden)
    }

    func testSensitiveCardsShowProtectedTextOnlyInsideTheSession() {
        let outside = text(Self.item(1, category: "security", title: "Public", description: "Shown", sensitive: true))
        XCTAssertEqual(outside, NotificationText(title: "Public", description: "Shown", isPrivateTextHidden: true))
        XCTAssertEqual(text(Self.item(1, category: "security", sensitive: true)).title, "Security notice")

        let decrypted = text(Self.item(1, title: "Public", sensitive: true, protectedTitle: "Secret", protectedDescription: "Details"),
                             noteTitle: "Note", isNoteProtected: true, session: true)
        XCTAssertEqual(decrypted, NotificationText(title: "Secret", description: "Details", isPrivateTextHidden: false))

        let inside = text(Self.item(1, title: "Public", noteId: "a", sensitive: true), noteTitle: "Diary", isNoteProtected: true, session: true)
        XCTAssertEqual(inside.title, "Diary")
        XCTAssertFalse(inside.isPrivateTextHidden)
    }

    func testBannersNeverShowProtectedText() {
        let sensitive = Self.item(1, title: "Public", description: "Shown", sensitive: true, protectedTitle: "Secret", protectedDescription: "Details")
        XCTAssertEqual(text(sensitive, noteTitle: "Diary", isNoteProtected: true, session: true, scope: .banner),
                       NotificationText(title: "Public", description: "Shown", isPrivateTextHidden: true))
        // Nor a protected note's title, which the lock screen would show.
        let untitled = Self.item(1, category: "reminder", noteId: "a")
        XCTAssertEqual(text(untitled, noteTitle: "Diary", isNoteProtected: true, scope: .banner).title, "Reminder")
        XCTAssertEqual(text(untitled, noteTitle: "Diary", isNoteProtected: nil, scope: .banner).title, "Reminder")
        XCTAssertEqual(text(untitled, noteTitle: "Groceries", isNoteProtected: false, scope: .banner).title, "Groceries")
    }

    func testCopiedTextIsTheTitleAndTheDescription() {
        XCTAssertEqual(NotificationText(title: "T", description: "D", isPrivateTextHidden: true).copyText, "T\n\nD")
        XCTAssertEqual(NotificationText(title: "T", description: "", isPrivateTextHidden: false).copyText, "T")
        XCTAssertEqual(NotificationText(title: "T", description: nil, isPrivateTextHidden: false).copyText, "T")
    }
}
