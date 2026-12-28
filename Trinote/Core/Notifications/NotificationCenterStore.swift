import Foundation
import Observation

/// The active server's notification list (Trilium sync 42+), as its web client's bell shows it: pages of
/// `GET /api/notifications`, the counts for the badge, the transient notifications, and the answers made here.
///
/// The list is kept per server as a JSON file, so the panel shows the last one offline; answers made offline are
/// shown at once and wait in `NotificationActionQueue`.
@Observable
@MainActor
final class NotificationCenterStore {
    private(set) var items: [TriliumNotificationItem] = []
    private(set) var counts: TriliumNotificationCounts?
    private(set) var transients: [TriliumTransientNotification] = []
    /// The cursor of the next page; `nil` once every page is here.
    private(set) var nextCursor: String?
    private(set) var isRefreshing = false
    private(set) var isLoadingMore = false
    /// The list on screen is the one kept from the last time the server answered.
    private(set) var isShowingSavedList = false
    /// A list from this server was saved on the device: the bell stays on offer offline, before the server has said
    /// which version it runs.
    private(set) var hasSavedList = false
    private(set) var lastRefreshed: Date?
    private(set) var lastError: String?
    /// Silent on this device: no banners and no sound (Trilium's `notificationsSilent`, kept per device).
    private(set) var isSilent = false
    /// Bumped whenever the list changes, so banners can look for new generations.
    private(set) var revision = 0
    /// Bumped when the server's reminders changed, so a screen that lists them reads them again.
    private(set) var remindersRevision = 0
    @ObservationIgnored let treeIcons = TreeReminderIcons()

    @ObservationIgnored private(set) var profileId: String?
    @ObservationIgnored private var transientSeq: Int?
    @ObservationIgnored private var clientProvider: @MainActor () -> (any TriliumClientProtocol)? = { nil }
    @ObservationIgnored private var isOnlineProvider: @MainActor () -> Bool = { false }
    @ObservationIgnored private let queue: NotificationActionQueue
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var debouncedRefresh: Task<Void, Never>?
    /// Generations seen on screen, sent together every half second.
    @ObservationIgnored private var seenBatch: [TriliumNotificationRef] = []
    @ObservationIgnored private var seenFlushTask: Task<Void, Never>?
    /// Called after each successful read of page one (banners, waiting reminder answers, the reminder schedule).
    @ObservationIgnored var onRefreshed: (@MainActor () async -> Void)?

    init(
        queue: NotificationActionQueue = .shared,
        defaults: UserDefaults = .standard,
        directory: URL = NotificationCenterStore.defaultDirectory
    ) {
        self.queue = queue
        self.defaults = defaults
        self.directory = directory
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Notifications", isDirectory: true)
    }

    func configure(
        client: @escaping @MainActor () -> (any TriliumClientProtocol)?,
        isOnline: @escaping @MainActor () -> Bool
    ) {
        clientProvider = client
        isOnlineProvider = isOnline
    }

    // MARK: - Badge

    /// Pending generations: the badge's number.
    var pendingCount: Int { counts?.pending ?? items.filter(\.isPending).count }
    /// Something not read yet: the badge's dot.
    var hasUnread: Bool { (counts?.unread ?? items.filter(\.isUnread).count) > 0 }

    /// "99+" past 99, as Trilium's bell.
    static func badgeText(pending: Int) -> String? {
        guard pending > 0 else { return nil }
        return pending > 99 ? "99+" : String(pending)
    }

    var badgeText: String? { Self.badgeText(pending: pendingCount) }
    var hasStandardItems: Bool { items.contains(where: \.isStandard) }

    // MARK: - Profile

    /// Switches to `profileId`'s saved list (none: empty).
    func activate(profileId: String?) {
        guard profileId != self.profileId else { return }
        refreshTask?.cancel()
        debouncedRefresh?.cancel()
        seenBatch = []
        self.profileId = profileId
        treeIcons.reset { [weak self] in
            guard let self, self.isOnlineProvider() else { return nil }
            return self.clientProvider()
        }
        transientSeq = nil
        transients = []
        lastError = nil
        lastRefreshed = nil
        if let profileId, let saved = loadSaved(profileId: profileId) {
            items = saved.notifications
            counts = saved.counts
            nextCursor = saved.next
            isShowingSavedList = true
            hasSavedList = true
        } else {
            items = []
            counts = nil
            nextCursor = nil
            isShowingSavedList = false
            hasSavedList = false
        }
        isSilent = profileId.map { defaults.bool(forKey: Self.silentKey(profileId: $0)) } ?? false
        revision += 1
    }

    func setSilent(_ silent: Bool) {
        isSilent = silent
        if let profileId { defaults.set(silent, forKey: Self.silentKey(profileId: profileId)) }
    }

    /// Forgets a server's list, its answers waiting to go and its Silent choice.
    static func forget(profileId: String, directory: URL = defaultDirectory, defaults: UserDefaults = .standard) {
        try? FileManager.default.removeItem(at: savedFileURL(profileId: profileId, directory: directory))
        try? FileManager.default.removeItem(at: RemindersListModel.fileURL(profileId: profileId, directory: directory))
        defaults.removeObject(forKey: silentKey(profileId: profileId))
        Task { await NotificationActionQueue.shared.removeAll(profileId: profileId) }
    }

    // MARK: - Reading the server

    /// Reads page one again (the counts and transients come with it). Later pages are read again by Show More.
    func refresh() async {
        guard let profileId, let client = clientProvider(), isOnlineProvider() else {
            isShowingSavedList = !items.isEmpty || counts != nil
            return
        }
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefresh(client: client, profileId: profileId)
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// A refresh half a second after the last of several signals (WebSocket messages arrive in bursts).
    func scheduleRefresh(after seconds: Double = 0.5) {
        debouncedRefresh?.cancel()
        debouncedRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func performRefresh(client: any TriliumClientProtocol, profileId: String) async {
        isRefreshing = true
        defer { isRefreshing = false }
        // Answers made offline go first, so the list read next already has them.
        await queue.flush(profileId: profileId, client: client)
        do {
            let page = try await client.getNotifications(after: nil)
            guard self.profileId == profileId else { return }
            let waiting = await queue.pending(profileId: profileId)
            var shown = page
            Self.applyQueued(waiting, to: &shown)
            items = shown.notifications
            counts = shown.counts
            nextCursor = shown.next
            transients = shown.transients ?? []
            transientSeq = shown.transientSeq
            isShowingSavedList = false
            lastRefreshed = .now
            treeIcons.retryIfNeeded()
            lastError = nil
            revision += 1
            save(profileId: profileId)
            await onRefreshed?()
        } catch {
            guard self.profileId == profileId else { return }
            let apiError = APIError.from(error)
            if case .cancelled = apiError { return }
            isShowingSavedList = true
            lastError = (error as? TriliumNotificationAPIError)?.localizedDescription ?? apiError.localizedDescription
            Log.sync.warning("Notifications: couldn't read the list: \(error)")
        }
    }

    /// Show More: the next page of 200.
    func loadMore() async {
        guard let profileId, let cursor = nextCursor, !isLoadingMore,
              let client = clientProvider(), isOnlineProvider()
        else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            var page = try await client.getNotifications(after: cursor)
            guard self.profileId == profileId, nextCursor == cursor else { return }
            Self.applyQueued(await queue.pending(profileId: profileId), to: &page)
            let known = Set(items.map(\.notificationId))
            items.append(contentsOf: page.notifications.filter { !known.contains($0.notificationId) })
            nextCursor = page.next
            revision += 1
            save(profileId: profileId)
        } catch {
            lastError = APIError.from(error).localizedDescription
        }
    }

    // MARK: - WebSocket

    /// `transient-notifications {seq, changed, removed}`: applied in order; a gap reads page one again.
    func applyTransientMessage(seq: Int, changed: [TriliumTransientNotification], removed: [String]) {
        guard let current = transientSeq else {
            scheduleRefresh()
            return
        }
        if seq <= current { return }
        guard seq == current + 1 else {
            scheduleRefresh()
            return
        }
        transientSeq = seq
        var list = transients.filter { !removed.contains($0.id) }
        for item in changed {
            if let index = list.firstIndex(where: { $0.id == item.id }) {
                list[index] = item
            } else {
                list.append(item)
            }
        }
        transients = list
    }

    /// The socket opened again: a restarted server counts its transient messages from zero, so page one (with the
    /// transients) is read again before any is applied.
    func connectionRestarted() {
        transientSeq = nil
        scheduleRefresh()
    }

    func handle(_ signal: TriliumNotificationSignal) {
        switch signal {
        case .listChanged, .alert:
            scheduleRefresh()
        case let .transients(seq, changed, removed):
            applyTransientMessage(seq: seq, changed: changed, removed: removed)
        case .remindersChanged, .reminderStatusChanged:
            remindersRevision += 1
            treeIcons.refresh()
        }
    }

    // MARK: - Answers

    /// A card was on screen long enough to count as seen (Trilium: half of it for a second).
    func noteSeen(_ item: TriliumNotificationItem) {
        guard item.isPending, !seenBatch.contains(item.ref) else { return }
        seenBatch.append(item.ref)
        seenFlushTask?.cancel()
        seenFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            let refs = self.seenBatch
            self.seenBatch = []
            await self.setState(refs, state: "seen")
        }
    }

    func markRead(_ items: [TriliumNotificationItem]) async {
        await setState(items.filter(\.isUnread).map(\.ref), state: "read")
    }

    /// A banner tapped: its generation, which may be past the pages read here.
    func markRead(refs: [TriliumNotificationRef]) async {
        await setState(refs, state: "read")
    }

    func markAllRead() async {
        // Read the whole list first, so generations past the pages here are marked too.
        var refs = items.filter(\.isUnread).map(\.ref)
        if nextCursor != nil, let client = clientProvider(), isOnlineProvider() {
            var cursor = nextCursor
            while let after = cursor {
                guard let page = try? await client.getNotifications(after: after) else { break }
                refs += page.notifications.filter(\.isUnread).map(\.ref)
                cursor = page.next
            }
        }
        await setState(refs, state: "read")
    }

    /// Remove (a standard card) or Dismiss Anyway (`force`, a persistent one). Returns how many the server kept.
    @discardableResult
    func dismiss(_ items: [TriliumNotificationItem], force: Bool) async -> Int {
        await dismissRefs(items.map(\.ref), reason: force ? "force" : "user")
    }

    /// Clear All: every standard card (persistent ones stay, as in Trilium).
    func clearAll() async {
        await dismissRefs(items.filter(\.isStandard).map(\.ref), reason: "user")
    }

    // MARK: - Reminder cards (answered on the server only: it refuses a card that changed since)

    /// What Snooze offers first and whether Dismiss will ask for a new date.
    func reminderPrompt(for item: TriliumNotificationItem) async throws -> ReminderPromptInfo {
        try await reminderPrompt(for: item.ref)
    }

    func reminderPrompt(for ref: TriliumNotificationRef) async throws -> ReminderPromptInfo {
        try await onlineClient().getReminderPrompt(cardId: ref.id)
    }

    func snoozeReminder(_ item: TriliumNotificationItem, duration: String) async throws {
        try await snoozeReminder(item.ref, duration: duration)
    }

    func snoozeReminder(_ ref: TriliumNotificationRef, duration: String) async throws {
        try await answer { try await $0.snoozeReminder(ref, duration: duration) }
    }

    /// Dismisses the card, unless its reminder wants a new date first: then nothing is sent, and the request to show
    /// comes back. Its Move sends the Dismiss with the date; closing it leaves the card waiting, as in Trilium.
    func dismissReminder(_ ref: TriliumNotificationRef) async throws -> ReminderRescheduleRequest? {
        let prompt = try await onlineClient().getReminderPrompt(cardId: ref.id)
        if let request = ReminderRescheduleRequest(ref: ref, prompt: prompt) { return request }
        try await answer { try await $0.dismissReminder(ref, start: nil) }
        return nil
    }

    func dismissReminder(_ request: ReminderRescheduleRequest, movingTo start: String) async throws {
        try await answer { try await $0.dismissReminder(request.ref, start: start) }
    }

    // MARK: Mark as… (Trilium v0.109+)

    /// What the card of a task's due date offers now, from the server's own copy of the task; nil once it takes no
    /// state any more.
    func markOffer(for card: ReminderMarkOffer.Card, states: [TaskStateDefinition]) async throws -> ReminderMarkOffer? {
        let client = try onlineClient()
        guard let mark = try await client.getReminderPrompt(cardId: card.ref.id, raisedAt: card.ref.raisedAt).mark else { return nil }
        let task = try await client.getNote(card.noteId)
        let labels = TaskListModel.planLabels(
            own: task.attributes.map(AttributeItem.init), inherited: task.inheritedAttributes.map(AttributeItem.init)
        )
        return ReminderMarkOffer(card: card, mark: mark, title: task.title, labels: labels, states: states)
    }

    /// Returns what `undoMark` takes.
    func mark(_ request: ReminderMarkRequest) async throws -> Data {
        var undo = Data()
        try await answer { undo = try await $0.markReminder(request) }
        return undo
    }

    func undoMark(_ undo: Data) async throws {
        try await answer { try await $0.undoReminderMark(undo) }
    }

    /// Sends an answer and reads the list again, also after a refusal of a card that changed since it was read.
    private func answer(_ send: (any TriliumClientProtocol) async throws -> Void) async throws {
        do {
            try await send(onlineClient())
            scheduleRefresh(after: 0)
        } catch let refusal as TriliumNotificationAPIError {
            if refusal.isStale { scheduleRefresh(after: 0) }
            throw refusal
        }
    }

    private func onlineClient() throws -> any TriliumClientProtocol {
        guard let client = clientProvider(), isOnlineProvider() else { throw APIError.networkUnavailable }
        return client
    }

    private func setState(_ refs: [TriliumNotificationRef], state: String) async {
        guard let profileId, !refs.isEmpty else { return }
        let entry = NotificationActionQueue.Entry(profileId: profileId, kind: .state, value: state, refs: refs)
        apply(entry)
        await send(entry)
    }

    /// The server keeps persistent cards asked with `user`; then the list is read again.
    @discardableResult
    private func dismissRefs(_ refs: [TriliumNotificationRef], reason: String) async -> Int {
        guard let profileId, !refs.isEmpty else { return 0 }
        let entry = NotificationActionQueue.Entry(profileId: profileId, kind: .dismiss, value: reason, refs: refs)
        apply(entry)
        guard let client = clientProvider(), isOnlineProvider() else {
            await queue.enqueue(entry)
            return 0
        }
        var refused = 0
        do {
            for chunk in NotificationActionQueue.chunks(refs, size: TriliumNotificationConstants.refsPerRequest) {
                refused += try await client.dismissNotifications(chunk, reason: reason)
            }
        } catch is TriliumNotificationAPIError {
            scheduleRefresh(after: 0)
        } catch {
            await queue.enqueue(entry)
        }
        if refused > 0 { scheduleRefresh(after: 0) }
        return refused
    }

    private func send(_ entry: NotificationActionQueue.Entry) async {
        guard let client = clientProvider(), isOnlineProvider() else {
            await queue.enqueue(entry)
            return
        }
        do {
            for chunk in NotificationActionQueue.chunks(entry.refs, size: TriliumNotificationConstants.refsPerRequest) {
                try await client.setNotificationState(chunk, state: entry.value)
            }
        } catch is TriliumNotificationAPIError {
            scheduleRefresh(after: 0)
        } catch {
            await queue.enqueue(entry)
        }
    }

    /// Shows an answer at once: marks change the state and the counts; dismissals take the cards away.
    private func apply(_ entry: NotificationActionQueue.Entry) {
        var page = TriliumNotificationPage(notifications: items, next: nextCursor, changeId: nil, counts: counts)
        Self.applyQueued([entry], to: &page)
        items = page.notifications
        counts = page.counts
        revision += 1
        if let profileId { save(profileId: profileId) }
    }

    /// Applies answers not yet on the server to a page read from it.
    static func applyQueued(_ entries: [NotificationActionQueue.Entry], to page: inout TriliumNotificationPage) {
        for entry in entries {
            let refs = Set(entry.refs)
            switch entry.kind {
            case .state:
                let rank = stateRank(entry.value)
                for index in page.notifications.indices where refs.contains(page.notifications[index].ref) {
                    let old = page.notifications[index].state
                    guard stateRank(old) < rank else { continue }
                    page.notifications[index].state = entry.value
                    if var counts = page.counts {
                        if old == "pending" { counts.pending = max(0, counts.pending - 1) }
                        if entry.value == "read" { counts.unread = max(0, counts.unread - 1) }
                        page.counts = counts
                    }
                }
            case .dismiss:
                let removed = page.notifications.filter { refs.contains($0.ref) && (entry.value == "force" || $0.isStandard) }
                guard !removed.isEmpty else { continue }
                let removedIds = Set(removed.map(\.notificationId))
                page.notifications.removeAll { removedIds.contains($0.notificationId) }
                if var counts = page.counts {
                    counts.total = max(0, counts.total - removed.count)
                    counts.pending = max(0, counts.pending - removed.filter(\.isPending).count)
                    counts.unread = max(0, counts.unread - removed.filter(\.isUnread).count)
                    page.counts = counts
                }
            }
        }
    }

    private static func stateRank(_ state: String) -> Int {
        switch state {
        case "read": return 2
        case "seen": return 1
        default: return 0
        }
    }

    // MARK: - Saved list

    private struct Saved: Codable {
        var notifications: [TriliumNotificationItem]
        var next: String?
        var counts: TriliumNotificationCounts?
    }

    private static func savedFileURL(profileId: String, directory: URL) -> URL {
        let safe = profileId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? profileId
        return directory.appendingPathComponent("list-\(safe).json")
    }

    private func loadSaved(profileId: String) -> Saved? {
        guard let data = try? Data(contentsOf: Self.savedFileURL(profileId: profileId, directory: directory)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private func save(profileId: String) {
        let saved = Saved(notifications: items, next: nextCursor, counts: counts)
        let url = Self.savedFileURL(profileId: profileId, directory: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            hasSavedList = true
        } catch {
            Log.sync.error("Couldn't save the notification list: \(error)")
        }
    }

    private static func silentKey(profileId: String) -> String { "notifications.silent.\(profileId)" }
}

// MARK: - Text

/// What a card says, by Trilium's `readNotificationText`: a sensitive notification shows its protected text only
/// inside a protected session, and its public text (or the category's title) with a line saying so outside one.
struct NotificationText: Equatable, Sendable {
    let title: String
    let description: String?
    /// The protected text is hidden: "Enter the protected session to see the details." goes under it.
    let isPrivateTextHidden: Bool

    enum Scope { case panel, banner }

    static func read(
        _ item: TriliumNotificationItem,
        noteTitle: String?,
        isNoteProtected: Bool?,
        isSessionOpen: Bool,
        scope: Scope
    ) -> NotificationText {
        let categoryTitle = categoryTitle(item.category)
        let title = item.title?.nilIfEmpty
        let sensitive = item.sensitive == true
        if scope == .banner {
            // A banner can show on the lock screen: never the protected text, nor a protected note's title.
            if sensitive {
                return NotificationText(title: title ?? categoryTitle, description: item.description, isPrivateTextHidden: true)
            }
            let plainNoteTitle = isNoteProtected == false ? noteTitle?.nilIfEmpty : nil
            return NotificationText(title: title ?? plainNoteTitle ?? categoryTitle, description: item.description, isPrivateTextHidden: false)
        }
        if !sensitive {
            return NotificationText(title: title ?? noteTitle?.nilIfEmpty ?? categoryTitle, description: item.description, isPrivateTextHidden: false)
        }
        if item.protectedTitle != nil || item.protectedDescription != nil {
            return NotificationText(
                title: item.protectedTitle?.nilIfEmpty ?? noteTitle?.nilIfEmpty ?? title ?? categoryTitle,
                description: item.protectedDescription,
                isPrivateTextHidden: false
            )
        }
        if isSessionOpen {
            return NotificationText(title: noteTitle?.nilIfEmpty ?? title ?? categoryTitle, description: item.description, isPrivateTextHidden: false)
        }
        return NotificationText(title: title ?? categoryTitle, description: item.description, isPrivateTextHidden: true)
    }

    /// Trilium's title of a category, for a card without one.
    static func categoryTitle(_ category: String) -> String {
        switch category {
        case "reminder": return String(localized: "Reminder", comment: "Notification category title (Trilium's wording)")
        case "security": return String(localized: "Security notice", comment: "Notification category title (Trilium's wording)")
        case "softwareUpdate": return String(localized: "Software update", comment: "Notification category title (Trilium's wording)")
        default: return String(localized: "Notification", comment: "Notification category title (Trilium's wording)")
        }
    }

    static var protectedSessionHint: String {
        String(localized: "Enter the protected session to see the details.", comment: "Under a sensitive notification outside the protected session (Trilium's wording)")
    }

    /// The text Copy Notification Message copies, as Trilium's `getNotificationCopyText`: the title, a blank line and
    /// the description (never the protected-session hint).
    var copyText: String {
        guard let description = description?.nilIfEmpty else { return title }
        return "\(title)\n\n\(description)"
    }
}
