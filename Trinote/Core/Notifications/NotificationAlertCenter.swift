import Foundation
import UIKit
import UserNotifications

/// What a banner opens when tapped: its note or link, and the generation it marks read.
struct NotificationBannerTarget: Equatable, Sendable {
    let profileId: String
    let noteId: String?
    let link: String?
    let ref: TriliumNotificationRef?
    let isReminderCard: Bool
    /// The notice that a reminder needs answering in Trinote: opens the notification list instead of a note.
    var opensList = false
}

/// iOS banners for Trilium notifications, like the toasts of Trilium's web client: each new pending `medium` or `high`
/// generation once, while it is fresh (10 minutes; 23 hours for `high` ones a background refresh finds), never
/// `low` ones, and nothing while this device is Silent. Also the `UNUserNotificationCenter` delegate for the
/// reminders `ReminderScheduler` sets up.
@MainActor
@Observable
final class NotificationAlertCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationAlertCenter()

    enum Discovery: Sendable {
        /// The app is open (socket news, a refresh on return or sign-in).
        case live
        /// Background App Refresh.
        case background
    }

    /// Whether iOS lets Trinote show banners (Settings shows it).
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    /// A tap that came before the app could open anything (a cold launch from the banner).
    @ObservationIgnored private(set) var pendingOpen: NotificationBannerTarget?

    // Categories and actions.
    nonisolated static let cardCategoryId = "trinote.notification"
    /// A reminder card from the server, and a reminder set up on this device: Snooze and Dismiss in the background.
    nonisolated static let reminderCategoryId = "trinote.reminder"
    /// A reminder that asks for a new date after Dismiss: Dismiss opens Trinote to ask.
    nonisolated static let reminderRescheduleCategoryId = "trinote.reminder.reschedule"
    nonisolated static let snoozeActionId = "trinote.reminder.snooze"
    nonisolated static let dismissActionId = "trinote.reminder.dismiss"

    // userInfo keys.
    enum InfoKey {
        static let kind = "trinote.kind"
        static let profileId = "trinote.profileId"
        static let notificationId = "trinote.notificationId"
        static let cardId = "trinote.cardId"
        static let raisedAt = "trinote.raisedAt"
        static let noteId = "trinote.noteId"
        static let link = "trinote.link"
        static let isReminderCard = "trinote.isReminderCard"
        /// Reminders set up on this device.
        static let definition = "trinote.definition"
        static let occurrence = "trinote.occurrence"
        static let snooze = "trinote.snooze"
        static let asksForReschedule = "trinote.asksForReschedule"
        /// What finds the server's card of a reminder: its candidate keys (comma-separated), its occurrence as tags
        /// write it, and the card's id once known (a snoozed card's).
        static let keys = "trinote.keys"
        static let occurrenceTag = "trinote.occurrenceTag"
        static let boundCardId = "trinote.boundCardId"
        /// The ids the server gave its cards of the reminder (comma-separated), from its list of reminders.
        static let cardIds = "trinote.cardIds"
        /// `low` or `high`; absent for `medium`.
        static let priority = "trinote.priority"
        /// Filled in when a banner is answered, not stored in it.
        static let title = "trinote.title"
        static let body = "trinote.body"
        static let deliveredAt = "trinote.deliveredAt"
    }

    enum Kind {
        static let card = "card"
        static let reminder = "reminder"
        /// "Answer this reminder in Trinote".
        static let answerInApp = "answerInApp"
    }

    nonisolated static let liveWindow: TimeInterval = 10 * 60
    nonisolated static let backgroundHighWindow: TimeInterval = 23 * 60 * 60
    /// A reminder that rang on the device within this of a card's due time is that card.
    nonisolated static let reminderMatchTolerance: TimeInterval = 3 * 60
    private static let announcedLimit = 400
    /// Alarms set up on this device are remembered this long past their time (see `recordAlarm`).
    nonisolated static let alarmKeep: TimeInterval = 24 * 60 * 60
    private static let alarmLimit = 200

    private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    /// At launch, before the app finishes launching, so a tap that launched it reaches the delegate.
    func install() {
        center.delegate = self
        let snooze = UNNotificationAction(
            identifier: Self.snoozeActionId,
            title: String(localized: "Snooze", comment: "Reminder card: snooze button"),
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "zzz")
        )
        let dismiss = UNNotificationAction(
            identifier: Self.dismissActionId,
            title: String(localized: "Dismiss", comment: "Reminder card: dismiss button (Trilium's wording)"),
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "checkmark")
        )
        let dismissAndAsk = UNNotificationAction(
            identifier: Self.dismissActionId,
            title: String(localized: "Dismiss", comment: "Reminder card: dismiss button (Trilium's wording)"),
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "checkmark")
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.cardCategoryId, actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.reminderCategoryId, actions: [snooze, dismiss], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.reminderRescheduleCategoryId, actions: [snooze, dismissAndAsk], intentIdentifiers: []),
        ])
        Task { await refreshAuthorizationStatus() }
    }

    func refreshAuthorizationStatus() async {
        authorizationStatus = await center.notificationSettings().authorizationStatus
    }

    var canShowBanners: Bool {
        [.authorized, .provisional, .ephemeral].contains(authorizationStatus)
    }

    /// Asks iOS once (it answers by itself after the first time). Only while the app is in front.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        await refreshAuthorizationStatus()
        if authorizationStatus == .notDetermined, UIApplication.shared.applicationState == .active {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            await refreshAuthorizationStatus()
        }
        return canShowBanners
    }

    // MARK: - Banners for the server's list

    /// Posts banners for the generations of `items` that are new and fresh, and takes away banners of ones read or
    /// gone since (`isComplete`: `items` is the whole list).
    func announce(
        items: [TriliumNotificationItem],
        isComplete: Bool,
        profileId: String,
        discovery: Discovery,
        isSilent: Bool,
        options: NotificationOptions,
        text: (TriliumNotificationItem) -> NotificationText,
        now: Date = .now
    ) async {
        var announced = announcedIds(profileId: profileId)
        let fresh = items.filter {
            Self.shouldAnnounce($0, discovery: discovery, now: now, disabledCategories: options.disabledCategories)
                && !announced.contains($0.notificationId)
        }
        await removeStaleBanners(items: items, isComplete: isComplete, profileId: profileId)
        guard !fresh.isEmpty else { return }
        // Silent, or banners not allowed: they count as announced, so they don't all come at once later.
        announced.append(contentsOf: fresh.map(\.notificationId))
        saveAnnounced(announced, profileId: profileId)
        guard !isSilent else { return }
        guard await requestAuthorizationIfNeeded() else { return }

        let rungReminders = await localReminders(profileId: profileId)
        for item in fresh.sorted(by: { ($0.raisedDate ?? now) < ($1.raisedDate ?? now) }) {
            if item.isReminderCard, Self.reminderAlreadyRang(item, rung: rungReminders) { continue }
            let content = Self.content(for: item, text: text(item), profileId: profileId, soundEnabled: options.soundEnabled)
            let request = UNNotificationRequest(
                identifier: Self.cardIdentifier(profileId: profileId, notificationId: item.notificationId),
                content: content,
                trigger: nil
            )
            do {
                try await center.add(request)
            } catch {
                Log.sync.warning("Notifications: couldn't post a banner: \(error)")
            }
        }
    }

    /// Trilium's rule for a toast, with the 23-hour window for a `high` one a background refresh finds.
    nonisolated static func shouldAnnounce(
        _ item: TriliumNotificationItem,
        discovery: Discovery,
        now: Date,
        disabledCategories: [String] = []
    ) -> Bool {
        guard item.isPending,
              item.attentionLevel == "medium" || item.attentionLevel == "high",
              !disabledCategories.contains(item.category),
              let raised = item.raisedDate
        else { return false }
        let age = now.timeIntervalSince(raised)
        let window = discovery == .background && item.attentionLevel == "high" ? backgroundHighWindow : liveWindow
        // A minute of clock difference either way.
        return age >= -60 && age <= window
    }

    nonisolated static func cardIdentifier(profileId: String, notificationId: String) -> String {
        "card.\(profileId).\(notificationId)"
    }

    nonisolated static func content(
        for item: TriliumNotificationItem,
        text: NotificationText,
        profileId: String,
        soundEnabled: Bool
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = text.title
        if let description = text.description?.nilIfEmpty {
            content.body = description
        }
        content.sound = soundEnabled ? .default : nil
        content.threadIdentifier = "trinote.\(profileId)"
        content.interruptionLevel = .active
        content.categoryIdentifier = item.isReminderCard ? reminderCategoryId : cardCategoryId
        var info: [String: String] = [
            InfoKey.kind: Kind.card,
            InfoKey.profileId: profileId,
            InfoKey.notificationId: item.notificationId,
            InfoKey.cardId: item.id,
            InfoKey.raisedAt: item.raisedAt,
        ]
        info[InfoKey.noteId] = item.noteId
        info[InfoKey.link] = item.link
        if item.isReminderCard {
            info[InfoKey.isReminderCard] = "true"
            if item.attentionLevel != "medium" { info[InfoKey.priority] = item.attentionLevel }
            if let tag = ReminderIdentity.parseTag(item.tag) {
                info[InfoKey.keys] = tag.key
                info[InfoKey.occurrenceTag] = tag.occurrence
            }
        }
        content.userInfo = info
        return content
    }

    /// A reminder set up on this device (`ReminderScheduler`), or its snooze ring: what it rings for, and when.
    struct LocalReminder: Sendable, Codable, Equatable {
        let noteId: String
        let keys: Set<String>
        let occurrenceTag: String
        let date: Date
        /// The ids of its cards, where the server told them.
        var cardIds: Set<String>?

        init(noteId: String, keys: Set<String>, occurrenceTag: String, date: Date, cardIds: Set<String>? = nil) {
            self.noteId = noteId
            self.keys = keys
            self.occurrenceTag = occurrenceTag
            self.date = date
            self.cardIds = cardIds
        }

        init?(info: [AnyHashable: Any], date: Date) {
            let keys = Self.list(info[InfoKey.keys])
            let cardIds = Self.list(info[InfoKey.boundCardId]).union(Self.list(info[InfoKey.cardIds]))
            guard let noteId = info[InfoKey.noteId] as? String,
                  let occurrenceTag = info[InfoKey.occurrenceTag] as? String,
                  !keys.isEmpty || !cardIds.isEmpty
            else { return nil }
            self.init(noteId: noteId, keys: keys, occurrenceTag: occurrenceTag, date: date, cardIds: cardIds.isEmpty ? nil : cardIds)
        }

        private static func list(_ value: Any?) -> Set<String> {
            Set((value as? String ?? "").split(separator: ",").map(String.init))
        }
    }

    /// A reminder card the device already rang (`ReminderScheduler`): same note, its id or its key among the alarm's, the same
    /// occurrence, at about the same time (a card back from a snooze made elsewhere still gets its banner).
    nonisolated static func reminderAlreadyRang(_ item: TriliumNotificationItem, rung: [LocalReminder]) -> Bool {
        guard let noteId = item.noteId, let raised = item.raisedDate, let tag = ReminderIdentity.parseTag(item.tag) else { return false }
        return rung.contains {
            $0.noteId == noteId && ($0.cardIds?.contains(item.id) == true || $0.keys.contains(tag.key))
                && $0.occurrenceTag == tag.occurrence
                && abs($0.date.timeIntervalSince(raised)) <= reminderMatchTolerance
        }
    }

    /// Reminders of this server that rang on the device, or are about to.
    private func localReminders(profileId: String) async -> [LocalReminder] {
        let prefix = ReminderScheduler.identifierPrefix(profileId: profileId)
        var result: [LocalReminder] = []
        for notification in await center.deliveredNotifications() where notification.request.identifier.hasPrefix(prefix) {
            if let reminder = LocalReminder(info: notification.request.content.userInfo, date: notification.date) {
                result.append(reminder)
            }
        }
        for request in await center.pendingNotificationRequests() where request.identifier.hasPrefix(prefix) {
            let date = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
                ?? (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
            if let date, let reminder = LocalReminder(info: request.content.userInfo, date: date) {
                result.append(reminder)
            }
        }
        return result + setUpAlarms(profileId: profileId).map(\.reminder)
    }

    // MARK: - Alarms set up on this device (per server)

    // What the device rang can't be read back from iOS: a banner leaves the delivered list once it's tapped, answered,
    // swiped away or cleared, and the server's card for that reminder then got a second banner (with its sound) at the
    // next read of the list. So every alarm Trinote sets up is remembered until a day past its time, and forgotten if
    // it's taken away before it rings.

    struct SetUpAlarm: Codable, Equatable, Sendable {
        let identifier: String
        let reminder: LocalReminder
    }

    private static func alarmsKey(profileId: String) -> String { "notifications.alarms.\(profileId)" }

    func setUpAlarms(profileId: String, now: Date = .now) -> [SetUpAlarm] {
        guard let data = defaults.data(forKey: Self.alarmsKey(profileId: profileId)),
              let stored = try? JSONDecoder().decode([SetUpAlarm].self, from: data) else { return [] }
        return Self.keptAlarms(stored, now: now)
    }

    /// An alarm iOS will ring at `reminder.date` (a new one with the same identifier replaces it).
    func recordAlarm(identifier: String, reminder: LocalReminder, profileId: String, now: Date = .now) {
        let others = setUpAlarms(profileId: profileId, now: now).filter { $0.identifier != identifier }
        saveAlarms(others + [SetUpAlarm(identifier: identifier, reminder: reminder)], profileId: profileId, now: now)
    }

    /// Alarms taken away before they rang.
    func forgetAlarms(identifiers: Set<String>, profileId: String, now: Date = .now) {
        guard !identifiers.isEmpty else { return }
        let alarms = setUpAlarms(profileId: profileId, now: now)
        let kept = alarms.filter { !identifiers.contains($0.identifier) }
        if kept.count != alarms.count { saveAlarms(kept, profileId: profileId, now: now) }
    }

    private func saveAlarms(_ alarms: [SetUpAlarm], profileId: String, now: Date) {
        let kept = Self.keptAlarms(alarms, now: now).suffix(Self.alarmLimit)
        if let data = try? JSONEncoder().encode(Array(kept)) {
            defaults.set(data, forKey: Self.alarmsKey(profileId: profileId))
        }
    }

    /// The alarms still to ring and those that rang within `alarmKeep`.
    nonisolated static func keptAlarms(_ alarms: [SetUpAlarm], now: Date) -> [SetUpAlarm] {
        alarms.filter { now.timeIntervalSince($0.reminder.date) < alarmKeep }
    }

    // MARK: - Answering in Trinote

    nonisolated static func answerInAppIdentifier(profileId: String) -> String {
        "ask.\(profileId).\(UUID().uuidString)"
    }

    /// Snooze or Dismiss on a reminder that more than one card of its note fits: the user chooses the card in the
    /// list. A tap opens it.
    func postAnswerInApp(profileId: String, reminderTitle: String?) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Answer this reminder in Trinote", comment: "Notice after Snooze or Dismiss on a reminder banner when Trinote can't tell which reminder of the note it is")
        let title = reminderTitle?.nilIfEmpty ?? NotificationText.categoryTitle("reminder")
        content.body = String(localized: "“\(title)” has more than one reminder at this time. Tap to choose one in the notification list.", comment: "Notice after Snooze or Dismiss on a reminder banner when Trinote can't tell which reminder of the note it is; the placeholder is the banner's title")
        content.threadIdentifier = "trinote.\(profileId)"
        content.interruptionLevel = .active
        content.categoryIdentifier = Self.cardCategoryId
        content.userInfo = [InfoKey.kind: Kind.answerInApp, InfoKey.profileId: profileId]
        try? await center.add(UNNotificationRequest(identifier: Self.answerInAppIdentifier(profileId: profileId), content: content, trigger: nil))
    }

    private func removeStaleBanners(items: [TriliumNotificationItem], isComplete: Bool, profileId: String) async {
        let prefix = "card.\(profileId)."
        let byId = Dictionary(items.map { ($0.notificationId, $0) }, uniquingKeysWith: { first, _ in first })
        var stale: [String] = []
        for notification in await center.deliveredNotifications() where notification.request.identifier.hasPrefix(prefix) {
            let id = String(notification.request.identifier.dropFirst(prefix.count))
            if let item = byId[id] {
                if !item.isUnread { stale.append(notification.request.identifier) }
            } else if isComplete {
                stale.append(notification.request.identifier)
            }
        }
        if !stale.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    // MARK: - Announced generations (per server)

    private static func announcedKey(profileId: String) -> String { "notifications.announced.\(profileId)" }

    private func announcedIds(profileId: String) -> [String] {
        defaults.stringArray(forKey: Self.announcedKey(profileId: profileId)) ?? []
    }

    private func saveAnnounced(_ ids: [String], profileId: String) {
        defaults.set(Array(ids.suffix(Self.announcedLimit)), forKey: Self.announcedKey(profileId: profileId))
    }

    /// Signing out of a server: its banners, its reminders on the device and what was announced go.
    func forget(profileId: String) async {
        defaults.removeObject(forKey: Self.announcedKey(profileId: profileId))
        defaults.removeObject(forKey: Self.alarmsKey(profileId: profileId))
        let prefixes = ["card.\(profileId).", "ask.\(profileId).", ReminderScheduler.identifierPrefix(profileId: profileId)]
        let delivered = await center.deliveredNotifications().map(\.request.identifier)
            .filter { id in prefixes.contains { id.hasPrefix($0) } }
        let pending = await center.pendingNotificationRequests().map(\.identifier)
            .filter { id in prefixes.contains { id.hasPrefix($0) } }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    // MARK: - Taps

    func takePendingOpen() -> NotificationBannerTarget? {
        defer { pendingOpen = nil }
        return pendingOpen
    }

    private func open(_ target: NotificationBannerTarget) {
        if let appState = AppState.current, !appState.isLoading {
            appState.openNotificationTarget(target)
        } else {
            pendingOpen = target
        }
    }

    private func handleResponse(actionId: String, info: [String: String]) async {
        guard let profileId = info[InfoKey.profileId] else { return }
        let ref = Self.ref(from: info)
        switch actionId {
        case Self.snoozeActionId, Self.dismissActionId:
            await ReminderBannerActions.perform(actionId: actionId, info: info)
        case UNNotificationDismissActionIdentifier:
            break
        default:
            open(NotificationBannerTarget(
                profileId: profileId,
                noteId: info[InfoKey.noteId],
                link: info[InfoKey.link],
                ref: ref,
                isReminderCard: info[InfoKey.kind] == Kind.reminder || info[InfoKey.isReminderCard] == "true",
                opensList: info[InfoKey.kind] == Kind.answerInApp
            ))
        }
    }

    nonisolated static func ref(from info: [String: String]) -> TriliumNotificationRef? {
        guard let id = info[InfoKey.cardId], let raisedAt = info[InfoKey.raisedAt] else { return nil }
        return TriliumNotificationRef(id: id, raisedAt: raisedAt)
    }

    nonisolated static func stringInfo(_ info: [AnyHashable: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in info {
            guard let key = key as? String else { continue }
            if let text = value as? String {
                result[key] = text
            } else if let flag = value as? Bool {
                result[key] = flag ? "true" : "false"
            }
        }
        return result
    }

    // MARK: - UNUserNotificationCenterDelegate

    // The completion-handler forms, called back on the main thread: UIKit updates the app's snapshot when it hears
    // back, and the `async` forms answered from a background thread, which stopped Trinote after every banner button.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // In front too, as Trilium's toasts.
        let done = MainThreadCallback { completionHandler([.banner, .list, .sound]) }
        Task { @MainActor in done.call() }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionId = response.actionIdentifier
        let content = response.notification.request.content
        var info = Self.stringInfo(content.userInfo)
        info[InfoKey.title] = content.title
        info[InfoKey.body] = content.body
        info[InfoKey.deliveredAt] = ISO8601DateFormatter().string(from: response.notification.date)
        let done = MainThreadCallback(completionHandler)
        Task { @MainActor in
            await self.handleResponse(actionId: actionId, info: info)
            done.call()
        }
    }
}

/// A UserNotifications completion handler, carried to the main thread and called there.
private struct MainThreadCallback: @unchecked Sendable {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @MainActor func call() { handler() }
}
