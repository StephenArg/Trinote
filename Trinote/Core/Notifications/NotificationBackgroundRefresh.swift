import BackgroundTasks
import Foundation
import UIKit

/// Background App Refresh for notifications and note widgets (at iOS's discretion, asked for every 30 minutes or so):
/// reads the list, posts banners for new `high` generations, sends answers that waited and sets the coming reminders
/// up again; reads the notes the widgets show again (issue #49).
enum NotificationBackgroundRefresh {
    static let taskIdentifier = "com.trinote.notifications.refresh"
    static let interval: TimeInterval = 30 * 60

    /// At launch, before the app finishes launching (BGTaskScheduler wants every handler by then).
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(UncheckedTask(task: refreshTask))
        }
    }

    /// Asks for the next run (replacing one already asked for).
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Log.sync.info("Notifications: background refresh not scheduled: \(error)")
        }
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    /// BGAppRefreshTask isn't Sendable; it is only touched to finish it and to set its expiration handler.
    private struct UncheckedTask: @unchecked Sendable {
        let task: BGAppRefreshTask
    }

    private static func handle(_ box: UncheckedTask) {
        schedule()
        let work = Task { @MainActor in
            let success = await run()
            box.task.setTaskCompleted(success: success)
        }
        box.task.expirationHandler = { work.cancel() }
    }

    @MainActor
    private static func run() async -> Bool {
        if let appState = AppState.current, !appState.isLoading {
            await appState.refreshNotificationsInBackground()
            if NoteWidgetPublisher.hasConfiguredWidgets, appState.isAuthenticated, appState.isOnline,
               let client = appState.client, let profile = appState.activeProfile {
                await NoteWidgetBackgroundRefresh.refresh(
                    client: client, profileId: profile.id, serverName: NoteWidgetPublisher.serverName(for: profile)
                )
            }
            return true
        }
        // iOS started Trinote for this alone: no window, no app state. The session comes from the stored login.
        do {
            let profileId = try await ShortcutSession.activeProfileId()
            let client = try await ShortcutSession.acquire(profileId: profileId).client
            // Note widgets first: they work with every Trilium version (issue #49).
            if NoteWidgetPublisher.hasConfiguredWidgets {
                let profile = (try? PersistenceManager.shared.fetchServerProfiles())?.first { $0.id == profileId }
                await NoteWidgetBackgroundRefresh.refresh(
                    client: client, profileId: profileId, serverName: profile.flatMap(NoteWidgetPublisher.serverName(for:))
                )
            }
            if let triliumClient = client as? TriliumClient,
               let info = await triliumClient.lastFetchedAppInfo,
               !TriliumServerCompatibility.usesSyncV42(info) {
                return true
            }
            let store = NotificationCenterStore()
            store.configure(client: { client }, isOnline: { true })
            store.activate(profileId: profileId)
            await store.refresh()
            guard store.lastRefreshed != nil, !Task.isCancelled else { return false }
            let options = NotificationOptions.cached(profileId: profileId)
            let noteInfo = NotificationNoteLookup.cached(profileId: profileId)
            await ReminderBannerActions.flushQueued(profileId: profileId, items: store.items, client: client)
            await NotificationAlertCenter.shared.announce(
                items: store.items,
                isComplete: store.nextCursor == nil,
                profileId: profileId,
                discovery: .background,
                isSilent: store.isSilent,
                options: options,
                text: { item in
                    let info = item.noteId.flatMap(noteInfo)
                    return NotificationText.read(item, noteTitle: info?.title, isNoteProtected: info?.isProtected, isSessionOpen: false, scope: .banner)
                }
            )
            await ReminderScheduler.shared.reschedule(client: client, profileId: profileId, options: options, noteInfo: noteInfo)
            return true
        } catch {
            Log.sync.info("Notifications: background refresh skipped: \(error)")
            return false
        }
    }
}

/// Titles of cached notes for banners and reminders.
@MainActor
enum NotificationNoteLookup {
    static func cached(profileId: String) -> (String) -> NotificationNoteInfo? {
        { noteId in
            guard let note = try? PersistenceManager.shared.fetchCachedNote(id: noteId, serverProfileId: profileId) else { return nil }
            return NotificationNoteInfo(title: note.title, isProtected: note.isProtected)
        }
    }
}
