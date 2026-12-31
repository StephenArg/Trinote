import Foundation
import SwiftUI
import UIKit
import Observation

@Observable
@MainActor
final class AppState {
    /// The app's state once its window has started, for Shortcuts that run in the same process (`ShortcutSession`):
    /// they use its signed-in client instead of building a second one. Set by `TrinoteApp`; tests leave it nil.
    static weak var current: AppState?

    var activeProfile: ServerProfile? {
        didSet {
            if activeProfile?.id != oldValue?.id {
                taskStates.activate(profileId: activeProfile?.id)
                observeIconPacksIfNeeded()
                iconPacks.activate(profileId: activeProfile?.id)
                CodeDisplaySettings.options.activate(profileId: activeProfile?.id)
                HandwritingOptions.cache.activate(profileId: activeProfile?.id)
                PluginNotes.kinds.activate(profileId: activeProfile?.id)
                // Readable copies of protected notes kept by earlier versions go (once); they come back encrypted.
                if let profileId = activeProfile?.id {
                    persistence.removeReadableProtectedCopiesIfNeeded(serverProfileId: profileId)
                }
                hoistedNote = activeProfile.flatMap { HoistedNoteStore.load(profileId: $0.id) }
                pendingSyncConnection = nil
                refreshSyncSecretState()
                setUpNotificationCenterIfNeeded()
                notificationCenter.activate(profileId: activeProfile?.id)
            }
        }
    }
    /// The note the tree is hoisted to on this server (`HoistedNote.swift`); nil shows All Notes.
    var hoistedNote: NoteReference?
    var client: (any TriliumClientProtocol)?
    var isAuthenticated = false {
        didSet {
            // Builds the offline search index for a cache synced before it existed, and catches it up on sign-in and
            // server switches (sync keeps it current after that).
            if isAuthenticated, let profileId = activeProfile?.id {
                OfflineSearchIndex.shared.scheduleRefresh(profileId: profileId, minimumInterval: 60)
                Task { await self.refreshAIConfig() }
                Task { await self.refreshTaskStates() }
                Task { await self.refreshPlugins() }
                Task { await self.refreshIconPacks(maxAge: Self.iconPackRefreshAge) }
                Task { await self.refreshNotifications() }
            }
        }
    }
    var isLoading = true
    var connectionError: String?
    /// Titles of notes whose offline changes the server refused for good (Trilium 0.107+ keeps its help pages
    /// read-only); those changes left the upload queue. Shown once, then cleared.
    var refusedChangesNoteTitles: [String] = []
    var lastRefreshed: Date?
    /// Cached from the latest successful `restoreSession()` (`/api/app-info`). Used for server capability gates (e.g. spreadsheet note type).
    private(set) var serverAppInfo: AppInfoResponse?

    /// `true` when the server runs Trilium v0.109 or newer: as it says, or as it last said while it can't be asked.
    var serverIsV0109: Bool {
        if let serverAppInfo { return TriliumServerCompatibility.usesV0109(serverAppInfo) }
        guard let profileId = activeProfile?.id, let version = ServerVersionMemory.version(profileId: profileId) else { return false }
        return TriliumServerCompatibility.isAppVersion(version, atLeast: TriliumServerCompatibility.v0109MinAppVersion)
    }

    /// The titles of notes kept on this device, by id, for links that only carry an id. A protected note's is the
    /// placeholder while protected notes are locked.
    func cachedNoteTitles(_ noteIds: Set<String>) -> [String: String] {
        guard !noteIds.isEmpty, let profileId = activeProfile?.id,
              let notes = try? persistence.fetchCachedNotes(ids: noteIds, serverProfileId: profileId) else { return [:] }
        return notes.mapValues(\.readableTitle)
    }

    /// Keeps the active server's version for a start without a connection.
    private func rememberServerVersion() {
        guard let profileId = activeProfile?.id, let version = serverAppInfo?.appVersion else { return }
        ServerVersionMemory.remember(version, profileId: profileId)
    }
    /// Trilium's AI options for the active profile (`GET /api/options`), kept in memory only; see `TriliumAIConfig`.
    private(set) var aiConfig: TriliumAIConfig?
    /// Trilium's "auto link previews" option (`textNoteAutoLinkPreviewsEnabled`), read with the server's other options.
    /// On until the server says otherwise; it only decides whether pasted or typed URLs become link previews.
    private(set) var serverAutoLinkPreviewsEnabled = true
    /// The server's to-do task states and Trinote's tap choice, for the active profile.
    let taskStates = TaskStateStore()
    /// The active server's icon packs, kept on the device.
    let iconPacks = IconPackStore.shared
    @ObservationIgnored private var iconPacksChangedObserver: NSObjectProtocol?
    @ObservationIgnored private var iconPacksTouchedObserver: NSObjectProtocol?
    /// The active server's notifications (Trilium sync 42+), kept for offline use.
    let notificationCenter = NotificationCenterStore()
    @ObservationIgnored private var notificationCenterConfigured = false
    @ObservationIgnored private var notificationsChangedObserver: NSObjectProtocol?
    @ObservationIgnored private var remindersChangedObserver: NSObjectProtocol?
    /// Waits a moment after a pull changed reminders, so a burst of pulls searches once.
    @ObservationIgnored private var reminderRescheduleTask: Task<Void, Never>?
    @ObservationIgnored private var taskStatesChangedObserver: NSObjectProtocol?
    /// In-memory: whether the user has unlocked protected notes. The session ends when Trinote leaves the foreground
    /// or, with Lock Protected Notes set to After Server Timeout, once the server's timeout passes without a protected
    /// note being opened or saved (`ProtectedSessionLockPolicy`). It also ends after restoring the main login (see
    /// `endServerProtectedSessionAndPersistCookies()`) and when the server ends it.
    var protectedSessionActive = false {
        didSet {
            // New notes under protected notes follow it (`PersistenceManager.isNewNoteProtected`).
            persistence.protectedSessionActive = protectedSessionActive
            if !protectedSessionActive {
                // Locked: the data key and the password leave memory (and the Keychain copy kept for a relaunch), so
                // nothing protected on the phone reads.
                ProtectedNotesKey.shared.forget()
                serverProtectedSessionOpen = false
                if let profileId = protectedSessionProfileId ?? activeProfile?.id {
                    ProtectedNotesSessionKey.remove(profileId: profileId)
                }
            }
            guard protectedSessionActive != oldValue else { return }
            if protectedSessionActive {
                protectedSessionDidStart()
            } else {
                protectedSessionExpiryTask?.cancel()
                protectedSessionExpiryTask = nil
                lastProtectedSessionActivity = nil
                // Ended on purpose (lock, timeout, sign-out, server switch): a relaunch must not reopen it.
                if let profileId = protectedSessionProfileId ?? activeProfile?.id {
                    ProtectedSessionTimeout.forgetLastActivity(profileId: profileId)
                }
                protectedSessionProfileId = nil
            }
        }
    }

    /// Whether the server's protected session is open too. Unlocked offline, protected notes read from the phone while
    /// the server's session stays closed until `reopenServerProtectedSessionIfNeeded` opens it.
    var serverProtectedSessionOpen = false

    /// The server the protected session was opened on (it is per server).
    @ObservationIgnored private var protectedSessionProfileId: String?
    /// Set while a relaunch reopens a session, so it keeps its last activity instead of starting the clock again.
    @ObservationIgnored private var resumedProtectedSessionLastActivity: Date?
    @ObservationIgnored private var protectedNotesSyncedObserver: NSObjectProtocol?
    /// Notes changed (a sync, a save, an upload): the widgets' copies follow (`observeNotesForWidgets`).
    @ObservationIgnored var noteWidgetObservers: [NSObjectProtocol] = []
    /// The server's `protectedSessionTimeout` in seconds by server profile id, as read this run (`GET /api/options`).
    private var serverProtectedSessionTimeouts: [String: TimeInterval] = [:]
    /// When Trinote last unlocked, opened, or saved a protected note; nil while no session is active.
    @ObservationIgnored private var lastProtectedSessionActivity: Date?
    /// When this run last told the server about protected-note activity (`login/protected/touch`).
    @ObservationIgnored private var lastServerProtectedSessionTouch: Date?
    /// After Server Timeout: sleeps until protected notes are due to lock, then `enforceProtectedSessionTimeoutIfNeeded`.
    @ObservationIgnored private var protectedSessionExpiryTask: Task<Void, Never>?

    /// Bumped **before** `activeProfile` changes to another instance so `MainTabView` can recreate `NavigationStack`s while the outgoing profile is still current (avoids stale `NoteDetailView` briefly adopting the new profile).
    private(set) var tabNavigationResetGeneration: Int = 0

    let networkMonitor = NetworkMonitor.shared
    let syncManager = SyncManager()
    let imageCachePrefetcher = ImageCachePrefetcher()
    let localTransfer = LocalNoteTransferService()
    let shareImport = ShareImportCoordinator()
    /// A note the Open Today's Journal Shortcut asked for, for the notes tree to open (`handleExternalOpenRequests`).
    var pendingExternalOpen: ExternalOpenResult?
    /// The query of a `trilium://search` link, which the search screen takes when it shows.
    var pendingSearchQuery: String?
    /// A reminder dismissed from its banner that asks for a new date (RootView asks).
    var pendingReminderReschedule: ReminderRescheduleRequest?
    /// The notification list asked for (the notice that a reminder needs answering in Trinote), until the screen that
    /// shows it takes the request: the Notifications tab, the notes tree's bell, or the iPad launcher rail's. It waits,
    /// since a tap that launched Trinote arrives before those screens exist.
    var pendingNotificationListOpen = false
    /// A Shortcut handed over text for a protected note: `RootView` asks for the document password.
    var shortcutUnlockRequest: ShortcutUnlockRequest?
    /// Unlocked for a Shortcut, but the text couldn't be added yet (offline, or the note refused it).
    var shortcutUnlockNotice: String?
    /// The server ended this session (Trilium v0.107 does when its password changes). `RootView` offers to sign in;
    /// until then the app keeps working from its cache.
    var sessionEndedByServer = false
    /// Where a tapped link wants its note to land once it has opened.
    @ObservationIgnored var pendingNoteJump: PendingNoteJump?
    private let persistence = PersistenceManager.shared
    private let cacheExclusion = CacheExclusionPolicy()
    private let keychain = KeychainManager.shared

    private var realtime: TriliumWebSocketConnection?
    /// Progress handlers for the server tasks this app started, by task id (see `trackServerTask`).
    @ObservationIgnored private var serverTaskProgressHandlers: [String: @MainActor (ServerTaskProgress) -> Void] = [:]

    /// Ensures only one offline queue flush runs at a time. Concurrent callers await the same run (then return without duplicating work).
    private var offlineFlushInFlight = false
    private var offlineFlushWaiters: [CheckedContinuation<Void, Never>] = []

    /// Tracks server timestamps resulting from our own successful uploads, keyed by noteId.
    /// Used to distinguish "server changed because we uploaded" from "another client changed the note"
    /// when the post-upload getNote call fails on a flaky connection.
    private var lastOwnUploadTimestamps: [String: String] = [:]
    /// The text note uploaded last, as it was sent. Trilium may change it by itself moments later (it downloads
    /// pictures from the web), and an edit that goes on meanwhile isn't a conflict with that.
    @ObservationIgnored private var lastOwnTextUpload: (noteId: String, body: Data)?
    /// The copy made of an edit that met another version on the server, by the note's id, with the body the copy got.
    /// An editor that stays open keeps saving that edit; it goes into the same copy instead of a new one each time.
    @ObservationIgnored private var conflictCopies: [String: (copyNoteId: String, body: String, blobId: String?)] = [:]

    /// Background time for uploading local changes, above all notes Autosave saves as the app leaves the foreground.
    /// Without it iOS can suspend the app mid-request (issue #26).
    @ObservationIgnored private var uploadBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var uploadBackgroundTaskUsers = 0
    /// How long leaving the app waits for queued uploads before ending the protected session (which protected notes'
    /// uploads need). Uploads still running then carry on in the background time left.
    static let backgroundUploadWaitSeconds: Double = 10

    /// The phone has a network (Wi-Fi, cellular, …). Says nothing about the server.
    var hasNetwork: Bool { networkMonitor.isConnected }

    /// Whether the active server answered when last checked. False while the phone has a network but the server
    /// can't be reached (a VPN that is off, a server that is down): the app then works from its cache, as it does
    /// with no network. Set by the session checks (`checkServerAndCatchUp`, launch, `refreshTriliumSession`).
    private(set) var serverReachable = true

    /// The phone has a network and the server is answering.
    var isOnline: Bool { hasNetwork && serverReachable }

    /// Signed in with the login stored on this device, and no session check has gone through yet: a launch shows the
    /// cached notes first and asks the server after. Until a check goes through, the client has no CSRF token and
    /// Trilium refuses its POSTs (403), so what `isAuthenticated` reads from the server waits for that check
    /// (`markServerReachable`).
    @ObservationIgnored private(set) var awaitsFirstSessionCheck = false

    /// Whether the reads that follow a sign-in (AI options, task states, plugins, icon packs) can go out.
    private var canReadServerSettings: Bool { isOnline && isAuthenticated && !awaitsFirstSessionCheck }

    /// How long a session check waits for the server before calling it unreachable.
    static let serverCheckSeconds: TimeInterval = 12
    /// Seconds before each re-check while the server can't be reached and the app is open; the last one repeats.
    static var serverRetryDelays: [TimeInterval] = [5, 10, 20, 40, 60]

    @ObservationIgnored private var isCheckingServer = false
    /// A return to the app asked for a catch-up while another check ran: that check catches up (again) at its end.
    @ObservationIgnored private var catchUpRequested = false
    /// Bumped to end the running retry loop (a loop only carries on while it holds the current value).
    @ObservationIgnored private var serverRetryGeneration = 0
    @ObservationIgnored private var serverRetryLoopRunning = false
    @ObservationIgnored private(set) var isInBackground = false
    /// iOS started Trinote in the background (for a widget's tick or a background refresh) and nobody has opened it
    /// since. It builds the app's screen there too, so launch runs without the app ever entering the background.
    @ObservationIgnored private var startedInBackground = false
    @ObservationIgnored private var pathCheckDebounce: Task<Void, Never>?

    /// Reads the Wi-Fi name and VPN state for servers that have an Internal URL (issue #6); never asked otherwise.
    /// A stand-in in tests.
    @ObservationIgnored var networkInfo: CurrentNetworkReading = CurrentNetworkInfo.shared
    /// The network on which the Internal URL last failed to answer while the External URL did: the External URL is
    /// used there until the network changes or the app returns to the foreground.
    @ObservationIgnored private var internalAddressFailedOn: ServerAddressChooser.NetworkKey?

    /// Which of the active server's addresses the app is using. `.external` for a server without an Internal URL.
    var serverAddressKind: ServerAddressKind {
        guard let tc = client as? TriliumClient, tc.baseURL != tc.externalBaseURL else { return .external }
        return .internal
    }

    /// The network may have changed: try the Internal URL again where it applies.
    func forgetInternalAddressFailure() {
        internalAddressFailedOn = nil
    }

    /// The server answered (even with an error): leave cache-only mode. `sessionConfirmed` is `false` when its answer
    /// was that the session is over.
    func markServerReachable(sessionConfirmed: Bool = true) {
        stopServerRetryLoop()
        if let profileId = activeProfile?.id {
            ServerReachabilityMemory.remember(unreachable: false, profileId: profileId)
        }
        let isFirstSessionCheck = sessionConfirmed && awaitsFirstSessionCheck
        guard !serverReachable || isFirstSessionCheck else { return }
        if !serverReachable {
            serverReachable = true
            Log.auth.info("Server is answering again")
        }
        if isFirstSessionCheck { awaitsFirstSessionCheck = false }
        // Skipped while the server can't be reached and before a launch's session check, so they are read now.
        if isAuthenticated {
            Task { await self.refreshAIConfig() }
            Task { await self.refreshTaskStates() }
            Task { await self.refreshPlugins() }
            Task { await self.refreshIconPacks(maxAge: Self.iconPackRefreshAge) }
        }
    }

    /// A session check couldn't connect: work from the cache until a later check gets an answer.
    func markServerUnreachable() {
        if let profileId = activeProfile?.id {
            ServerReachabilityMemory.remember(unreachable: true, profileId: profileId)
        }
        if serverReachable {
            serverReachable = false
            Log.auth.info("Server can't be reached; working from the cache")
        }
        startServerRetryLoopIfNeeded()
    }

    /// Starts from what the last check of this server found (see `ServerReachabilityMemory`).
    private func resetServerReachability(profileId: String) {
        stopServerRetryLoop()
        serverReachable = !ServerReachabilityMemory.wasUnreachable(profileId: profileId)
    }

    /// Records a failed session check: Trilium refusing the session means it can be reached; anything else but a
    /// cancelled check or a session missing on the device means no working Trilium answered
    /// (`APIError.isServerOutOfReach`).
    private func noteServerCheckFailed(_ apiError: APIError) {
        if apiError.isServerOutOfReach {
            markServerUnreachable()
        } else if case .unauthorized = apiError {
            markServerReachable(sessionConfirmed: false)
        }
    }

    private func stopServerRetryLoop() {
        serverRetryGeneration &+= 1
        serverRetryLoopRunning = false
    }

    /// While the server can't be reached and the app is open, asks again after `serverRetryDelays`.
    private func startServerRetryLoopIfNeeded() {
        guard !serverRetryLoopRunning, !isInBackground, !startedInBackground, !serverReachable else { return }
        serverRetryLoopRunning = true
        serverRetryGeneration &+= 1
        let generation = serverRetryGeneration
        // Not cancelled to stop it: a check that succeeds stops the loop from inside it, and cancelling would also
        // cancel the uploads and sync that check goes on to run.
        Task { @MainActor [weak self] in
            var attempt = 0
            while true {
                let delays = Self.serverRetryDelays
                let delay = delays.isEmpty ? 60 : delays[min(attempt, delays.count - 1)]
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard let self, generation == self.serverRetryGeneration, !self.serverReachable else { return }
                await self.checkServerAndCatchUp()
            }
        }
    }

    /// Asks the server whether the session still stands (`serverCheckSeconds` at most) and records whether it
    /// answered. An answer after it couldn't be reached, or any answer with `alwaysCatchUp`, is followed by what a
    /// return to the foreground does: queued changes go up, a quick sync runs and live updates reconnect.
    /// One check at a time; a call during another returns what is known so far.
    @discardableResult
    func checkServerAndCatchUp(alwaysCatchUp: Bool = false) async -> Bool {
        guard isAuthenticated, let client, let profile = activeProfile else { return false }
        guard hasNetwork else { return false }
        guard !isCheckingServer else {
            if alwaysCatchUp { catchUpRequested = true }
            return serverReachable
        }
        isCheckingServer = true
        defer { isCheckingServer = false }
        let wasReachable = serverReachable
        do {
            var addressChanged = false
            var checkedClient: TriliumClient?
            if let tc = client as? TriliumClient {
                let used = try await restoreSessionOnBestAddress(
                    profile: profile,
                    client: tc,
                    seconds: Self.serverCheckSeconds,
                    installsClient: true
                )
                addressChanged = used !== tc
                checkedClient = used
            } else {
                try await TriliumSessionFactory.restoreSession(of: client, timeout: Self.serverCheckSeconds)
            }
            guard activeProfile?.id == profile.id else { return serverReachable }
            markServerReachable()
            connectionError = nil
            lastRefreshed = .now
            if let checkedClient {
                await saveSessionCookies(of: checkedClient, profileId: profile.id, reason: "server check")
            }
            if alwaysCatchUp || !wasReachable || catchUpRequested {
                repeat {
                    catchUpRequested = false
                    await flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
                    await runIncrementalSync(maxWaitSeconds: 15)
                    startRealtimeIfPossible()
                    await refreshNotifications()
                } while catchUpRequested && isOnline && activeProfile?.id == profile.id
            } else if addressChanged {
                // Live updates were connected to the other address.
                startRealtimeIfPossible()
            } else {
                realtime?.reconnectNowIfWaiting()
            }
            return true
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError { return serverReachable }
            guard activeProfile?.id == profile.id else { return serverReachable }
            // Still unreachable: the message from when that was found stays.
            if wasReachable || connectionError == nil || !apiError.isNetworkError {
                connectionError = apiError.localizedDescription
            }
            if apiError.isAuthError { sessionEndedByServer = true }
            noteServerCheckFailed(apiError)
            return false
        }
    }

    /// A request to the server just failed. When that looks like the server having gone away, check now instead of
    /// waiting for the next launch, return to the foreground or network change.
    func serverRequestFailed(_ error: Error) {
        guard APIError.from(error).isNetworkError else { return }
        checkServerAfterFailure()
    }

    private func checkServerAfterFailure() {
        guard serverReachable, hasNetwork, isAuthenticated, !isCheckingServer else { return }
        Task { @MainActor in await self.checkServerAndCatchUp() }
    }

    /// The network changed while staying connected (a VPN turned on or off, Wi-Fi to cellular): the server may have
    /// come into reach or gone out of it. Waits a moment for the network to settle, then checks.
    func networkPathChanged() {
        forgetInternalAddressFailure()
        guard isAuthenticated else { return }
        pathCheckDebounce?.cancel()
        pathCheckDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            // Its own task: a later network change cancels only the wait above, not a check and catch-up under way.
            Task { @MainActor in await self.checkServerAndCatchUp() }
        }
    }

    /// A server search that timed out or couldn't connect: until `until`, search looks on this device first so each
    /// keystroke doesn't wait out another timeout (issue #29).
    struct ServerSearchBackoff {
        let until: Date
        let message: String
    }

    /// Per server profile; shared by the Search tab and the note picker. Retry clears it.
    @ObservationIgnored private var serverSearchBackoffs: [String: ServerSearchBackoff] = [:]

    static let serverSearchBackoffDuration: TimeInterval = 60

    /// The active server's back-off, while it lasts.
    var activeServerSearchBackoff: ServerSearchBackoff? {
        guard let profileId = activeProfile?.id,
              let backoff = serverSearchBackoffs[profileId], backoff.until > .now else { return nil }
        return backoff
    }

    func beginServerSearchBackoff(message: String) {
        guard let profileId = activeProfile?.id else { return }
        serverSearchBackoffs[profileId] = ServerSearchBackoff(
            until: .now.addingTimeInterval(Self.serverSearchBackoffDuration),
            message: message
        )
        // The search couldn't connect: find out whether the server is gone for everything else too.
        checkServerAfterFailure()
    }

    func clearServerSearchBackoff() {
        guard let profileId = activeProfile?.id else { return }
        serverSearchBackoffs[profileId] = nil
    }

    /// Ends the Trilium protected-note session on the server and persists cookies. Call after restoring the main session and when the app goes to the background so the document password is required again.
    func endServerProtectedSessionAndPersistCookies() async {
        protectedSessionActive = false
        // Signed out (the login screen keeps the profile's client), there is no session to end or cookie to keep.
        guard isAuthenticated, let client, activeProfile != nil else { return }
        try? await client.exitProtectedSession()
        await persistSessionCookies(reason: "end protected session")
    }

    /// Saves the active profile's session cookies to the Keychain (what the next launch restores from).
    private func persistSessionCookies(reason: String) async {
        guard isAuthenticated, let tc = client as? TriliumClient, let profile = activeProfile else { return }
        await saveSessionCookies(of: tc, profileId: profile.id, reason: reason)
    }

    /// Stores `client`'s cookies as the profile's login, but only while they carry the session the server confirmed
    /// as signed in. Otherwise the stored login is left alone: replacing it with a jar that lost its `trilium.sid`, or
    /// holds an anonymous one, is what sent a relaunch to the server login page.
    private func saveSessionCookies(of client: TriliumClient, profileId: String, reason: String) async {
        await TriliumSessionFactory.saveSessionCookies(of: client, profileId: profileId, reason: reason, keychain: keychain)
    }

    /// Called at launch when iOS started Trinote in the background: opening it, maybe hours later, is a return that
    /// syncs, and live updates wait for that.
    func launchedInBackground() {
        startedInBackground = true
    }

    /// Called when the app enters background.
    /// Starts a short background execution window if a sync is running, and persists cookies.
    func onBackground() async {
        // No re-checking a server that can't be reached while in the background; the return to the foreground checks.
        isInBackground = true
        stopServerRetryLoop()
        // Live updates have nothing to show now, and a connection left open would reconnect whenever iOS wakes Trinote
        // for its widgets or notifications. The return to the foreground syncs, then opens a new one.
        realtime?.invalidate()
        realtime = nil
        // Note widgets refresh in the background too (issue #49).
        if supportsNotifications || NoteWidgetPublisher.hasConfiguredWidgets { NotificationBackgroundRefresh.schedule() }
        localTransfer.onBackground()
        syncManager.beginBackgroundTimeExtensionIfNeeded()
        imageCachePrefetcher.beginBackgroundTimeExtensionIfNeeded()
        // Notes saved as the app left go up before the protected session ends: a protected note can't be saved without it.
        if isAuthenticated, isOnline, let pid = activeProfile?.id, hasPendingLocalChanges(serverProfileId: pid) {
            beginUploadBackgroundTime()
            await flushPendingLocalChanges(waitingAtMost: Self.backgroundUploadWaitSeconds)
            endUploadBackgroundTime()
        }
        // What the app leaves with, edits made offline included, is what the widgets show.
        await NoteWidgetPublisher.shared.publish(appState: self)
        if protectedSessionActive, ProtectedSessionLockPolicy.current == .serverTimeout {
            // After Server Timeout: the session runs on in the background; `onForegroundResume` catches up on a
            // timeout that passed meanwhile.
            await persistSessionCookies(reason: "background")
        } else {
            await endServerProtectedSessionAndPersistCookies()
        }
    }

    // MARK: - Protected session timeout (Settings → Security → Lock Protected Notes)

    /// The server is told about protected-note activity at most this often (desktop touches on every protected
    /// note it shows; the server's own expiry check runs every 30 s).
    static let serverProtectedSessionTouchInterval: TimeInterval = 30

    /// The active server's protected session timeout: the value read this run, else the one remembered from an
    /// earlier run, else nil (never read).
    var serverProtectedSessionTimeout: TimeInterval? {
        guard let profileId = activeProfile?.id else { return nil }
        return serverProtectedSessionTimeouts[profileId] ?? ProtectedSessionTimeout.rememberedServerValue(profileId: profileId)
    }

    /// The timeout After Server Timeout locks with: the server's, or Trilium's default until it has been read.
    private var effectiveProtectedSessionTimeout: TimeInterval {
        serverProtectedSessionTimeout ?? ProtectedSessionTimeout.triliumDefaultSeconds
    }

    /// Trilium's options that change how notes look here, kept for offline too.
    private func rememberDisplayOptions(_ values: [String: String], profileId: String) {
        CodeDisplaySettings.options.save(CodeBlockOptions(values: values), profileId: profileId)
        HandwritingOptions.cache.save(HandwritingOptions(values: values), profileId: profileId)
    }

    /// Whether the colours and the writing hand can be changed now: Trilium has them since v0.109.
    var canChangeHandwritingOptions: Bool { serverIsV0109 && isOnline && isAuthenticated && client != nil }

    /// Saves the colours and the writing hand on the server, for every device.
    func saveHandwritingOptions(_ options: HandwritingOptions) async throws {
        guard let client, let profile = activeProfile else { throw APIError.networkUnavailable }
        try await client.updateOptions(options.optionValues)
        HandwritingOptions.cache.save(options, profileId: profile.id)
    }

    /// Reads `protectedSessionTimeout` from the server (`GET /api/options`) and remembers it for the profile.
    @discardableResult
    func refreshServerProtectedSessionTimeout() async -> TimeInterval? {
        guard isOnline, isAuthenticated, let client, let profile = activeProfile else {
            return serverProtectedSessionTimeout
        }
        do {
            let options = try await client.getOptions()
            guard activeProfile?.id == profile.id else { return serverProtectedSessionTimeout }
            serverAutoLinkPreviewsEnabled = options.autoLinkPreviewsEnabled
            rememberDisplayOptions(options.values, profileId: profile.id)
            if let seconds = options.protectedSessionTimeoutSeconds {
                serverProtectedSessionTimeouts[profile.id] = seconds
                ProtectedSessionTimeout.rememberServerValue(seconds, profileId: profile.id)
            } else {
                Log.api.warning("The server sent no usable protectedSessionTimeout option")
            }
        } catch {
            Log.api.warning("Could not read the server's protected session timeout: \(error)")
        }
        return serverProtectedSessionTimeout
    }

    /// Settings calls this when Lock Protected Notes changes, so an active session follows the new choice at once.
    func protectedSessionLockPolicyDidChange() {
        guard protectedSessionActive else { return }
        switch ProtectedSessionLockPolicy.current {
        case .whenLeavingApp:
            protectedSessionExpiryTask?.cancel()
            protectedSessionExpiryTask = nil
        case .serverTimeout:
            if lastProtectedSessionActivity == nil { lastProtectedSessionActivity = .now }
            scheduleProtectedSessionExpiry()
            Task { @MainActor in
                await refreshServerProtectedSessionTimeout()
                scheduleProtectedSessionExpiry()
            }
        }
    }

    /// Trinote opened or saved a protected note: the countdown to locking starts over, and the server hears about
    /// it (throttled) so its own timeout keeps pace, as it does for Trilium desktop.
    func recordProtectedNoteActivity() {
        guard protectedSessionActive else { return }
        lastProtectedSessionActivity = .now
        rememberProtectedSessionActivity()
        if ProtectedSessionLockPolicy.current == .serverTimeout {
            scheduleProtectedSessionExpiry()
        }
        if let last = lastServerProtectedSessionTouch,
           Date.now.timeIntervalSince(last) < Self.serverProtectedSessionTouchInterval {
            return
        }
        Task { @MainActor in await touchServerProtectedSession() }
    }

    /// Ends the protected session once the server's timeout has passed since the last protected-note activity
    /// (After Server Timeout). Runs when the expiry task wakes and on return to the foreground, which catches up on
    /// a sleep that ran out while Trinote was suspended.
    func enforceProtectedSessionTimeoutIfNeeded() async {
        guard protectedSessionActive, ProtectedSessionLockPolicy.current == .serverTimeout,
              let lastActivity = lastProtectedSessionActivity
        else { return }
        if ProtectedSessionTimeout.hasExpired(lastActivity: lastActivity, timeout: effectiveProtectedSessionTimeout) {
            Log.auth.info("Protected notes locked: the server's timeout passed without protected-note activity")
            await endServerProtectedSessionAndPersistCookies()
        } else {
            scheduleProtectedSessionExpiry()
        }
    }

    private func protectedSessionDidStart() {
        let resumedActivity = resumedProtectedSessionLastActivity
        resumedProtectedSessionLastActivity = nil
        protectedSessionProfileId = activeProfile?.id
        lastProtectedSessionActivity = resumedActivity ?? .now
        lastServerProtectedSessionTouch = .now
        rememberProtectedSessionActivity()
        observeProtectedNotesSyncedIfNeeded()
        Task { @MainActor in
            // Like desktop's enableProtectedSession(): a touch right away, so a last-operation date the server kept
            // from a session that expired long ago can't make its 30 s check end this one at once. A reopened session
            // keeps the server's clock as it was, so it ends when the timeout counted from the last activity says.
            if resumedActivity == nil {
                await touchServerProtectedSession()
            }
            // The session is the server's, not one note's: every protected note becomes readable, so fetch all of
            // their titles, not only those on the page the password was entered from.
            await refreshProtectedNoteTitles()
            // Captures that waited for a protected journal can go in now.
            await flushShortcutJournalCaptures()
            guard ProtectedSessionLockPolicy.current == .serverTimeout else { return }
            scheduleProtectedSessionExpiry()
            await refreshServerProtectedSessionTimeout()
            scheduleProtectedSessionExpiry()
        }
    }

    private func scheduleProtectedSessionExpiry() {
        protectedSessionExpiryTask?.cancel()
        protectedSessionExpiryTask = nil
        guard protectedSessionActive, ProtectedSessionLockPolicy.current == .serverTimeout,
              let lastActivity = lastProtectedSessionActivity
        else { return }
        let lockDate = ProtectedSessionTimeout.lockDate(lastActivity: lastActivity, timeout: effectiveProtectedSessionTimeout)
        protectedSessionExpiryTask = Task { @MainActor [weak self] in
            let wait = max(0, lockDate.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(wait), clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.enforceProtectedSessionTimeoutIfNeeded()
        }
    }

    /// Keeps the last protected-note activity on the device while the session is open, for a relaunch to reopen it.
    private func rememberProtectedSessionActivity() {
        guard protectedSessionActive, let profileId = protectedSessionProfileId ?? activeProfile?.id,
              let lastActivity = lastProtectedSessionActivity else { return }
        ProtectedSessionTimeout.rememberLastActivity(lastActivity, profileId: profileId)
    }

    /// After a cold launch: with After Server Timeout, a session that was open when Trinote closed reopens without
    /// the password while its timeout hasn't passed and the server still has it (another device or the server's own
    /// timeout may have ended it). Otherwise it ends, as it always did.
    private func resumeOrEndProtectedSessionAfterLaunch(profileId: String) async {
        let lastActivity = ProtectedSessionTimeout.rememberedLastActivity(profileId: profileId)
        if lastActivity != nil, ProtectedSessionLockPolicy.current == .serverTimeout {
            await refreshServerProtectedSessionTimeout()
        }
        if ProtectedSessionTimeout.canResume(
            lastActivity: lastActivity,
            timeout: effectiveProtectedSessionTimeout,
            policy: ProtectedSessionLockPolicy.current
        ), await serverHasProtectedSession() == true, activeProfile?.id == profileId {
            resumedProtectedSessionLastActivity = lastActivity
            serverProtectedSessionOpen = true
            // The data key kept for this window reads the protected notes on the phone again.
            if let key = ProtectedNotesSessionKey.load(profileId: profileId) {
                ProtectedNotesKey.shared.unlock(dataKey: key, password: nil, profileId: profileId)
            } else {
                ProtectedNotesKey.shared.markUnlockedThroughServer(profileId: profileId)
            }
            protectedSessionActive = true
            await persistSessionCookies(reason: "protected session resumed")
            Log.auth.info("Protected notes stay unlocked after relaunch: the server's timeout hasn't passed")
            return
        }
        await endServerProtectedSessionAndPersistCookies()
    }

    /// Whether the server's protected session is open, read from a cached protected note's title: `tree/load` gives
    /// it readable while the session is open and `[protected]` while it isn't. nil when nothing can tell.
    private func serverHasProtectedSession() async -> Bool? {
        guard let client, let profileId = activeProfile?.id,
              let probeId = (try? persistence.cachedProtectedNoteIds(serverProfileId: profileId))?.first,
              let tree = try? await client.batchTreeLoad(noteIds: [probeId]),
              let row = tree.notes.first(where: { $0.noteId == probeId }), row.isProtected
        else { return nil }
        return row.title != Self.lockedProtectedTitle
    }

    /// What Trilium sends as a protected note's title while the protected session is closed (`getTitleOrProtected`).
    static let lockedProtectedTitle = "[protected]"

    /// Fetches readable titles of protected notes (all cached ones, or `noteIds`) while the session is open, in
    /// batched `tree/load` requests, writes them to the cache and redraws the tree. Sync stores these titles
    /// encrypted, and unlocking used to refresh only the notes around the one the password was entered for.
    func refreshProtectedNoteTitles(noteIds: [String]? = nil) async {
        guard protectedSessionActive, isOnline, let client, let profileId = activeProfile?.id else { return }
        let ids = noteIds ?? ((try? persistence.cachedProtectedNoteIds(serverProfileId: profileId)) ?? [])
        guard !ids.isEmpty else { return }
        var titles: [String: String] = [:]
        for chunk in ids.chunked(into: 100) {
            guard protectedSessionActive, activeProfile?.id == profileId else { return }
            do {
                let tree = try await client.batchTreeLoad(noteIds: chunk)
                // `tree/load` also returns ancestors; their readable titles are as good.
                for row in tree.notes where row.isProtected && row.title != Self.lockedProtectedTitle {
                    titles[row.noteId] = row.title
                }
            } catch {
                Log.api.warning("Protected titles: tree/load failed for \(chunk.count) notes: \(error)")
            }
        }
        guard protectedSessionActive, activeProfile?.id == profileId else { return }
        let changed = (try? persistence.updateCachedNoteTitles(titles, serverProfileId: profileId)) ?? 0
        if changed > 0 {
            Log.api.info("Protected titles: \(changed) of \(ids.count) updated")
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
    }

    /// While the session is open, notes a sync wrote get their readable titles (sync rows carry them encrypted).
    private func observeProtectedNotesSyncedIfNeeded() {
        guard protectedNotesSyncedObserver == nil else { return }
        protectedNotesSyncedObserver = NotificationCenter.default.addObserver(
            forName: .trinoteProtectedNotesSynced, object: nil, queue: .main
        ) { [weak self] notification in
            let ids = notification.userInfo?["noteIds"] as? [String] ?? []
            let profileId = notification.userInfo?["profileId"] as? String
            Task { @MainActor in
                guard let self, self.protectedSessionActive, profileId == self.activeProfile?.id else { return }
                await self.refreshProtectedNoteTitles(noteIds: ids)
            }
        }
    }

    /// `POST /api/login/protected/touch`: keeps the server's protected session timeout from running out.
    private func touchServerProtectedSession() async {
        guard protectedSessionActive, let client else { return }
        lastServerProtectedSessionTouch = .now
        try? await client.touchProtectedSession()
    }

    /// Runs entity-pull incremental sync (or full sync if none completed yet) when session + instance id exist.
    /// Waits until the sync task finishes or `maxWaitSeconds` elapses so callers (e.g. tree reload) see fresh data.
    /// - Parameter downloadChangedBodies: Pass `false` for pull-to-refresh / tree toolbar: metadata updates only; bodies load on note open.
    func runIncrementalSync(maxWaitSeconds: TimeInterval = 180, downloadChangedBodies: Bool = true) async {
        guard isOnline else { return }
        guard let client, let profile = activeProfile else { return }
        guard let iid = try? await keychain.loadTriliumInstanceId(forServer: profile.id) else { return }
        self.syncManager.incrementalSync(
            client: client,
            profileId: profile.id,
            triliumInstanceId: iid,
            downloadChangedBodies: downloadChangedBodies
        )
        await waitWhileSyncing(atMost: maxWaitSeconds)
    }

    /// Vault-wide tree walk + body download (same as Settings → Full Sync). Used on cold launch.
    func runFullSync(maxWaitSeconds: TimeInterval = 0) async {
        guard isOnline else { return }
        guard let client, let profile = activeProfile else { return }
        let instanceId = try? await keychain.loadTriliumInstanceId(forServer: profile.id)
        imageCachePrefetcher.cancel()
        syncManager.fullSync(client: client, profileId: profile.id, triliumInstanceId: instanceId)
        await waitWhileSyncing(atMost: maxWaitSeconds)
    }

    /// Re-validates cookies (`/api/app-info`) and refreshes CSRF. Use after the network returns so the next API calls don’t use a stale session from when the device was offline.
    @discardableResult
    func refreshTriliumSession(timeoutSeconds: TimeInterval = 18) async -> Bool {
        guard networkMonitor.isConnected,
              let client,
              activeProfile != nil,
              isAuthenticated
        else { return false }
        do {
            if let tc = client as? TriliumClient, let profile = activeProfile {
                let used = try await restoreSessionOnBestAddress(
                    profile: profile,
                    client: tc,
                    seconds: timeoutSeconds,
                    installsClient: true
                )
                guard activeProfile?.id == profile.id else { return false }
                markServerReachable()
                connectionError = nil
                lastRefreshed = .now
                await saveSessionCookies(of: used, profileId: profile.id, reason: "session refresh")
                if used !== tc {
                    // Live updates were connected to the other address.
                    startRealtimeIfPossible()
                } else {
                    realtime?.reconnectNowIfWaiting()
                }
                return true
            }
            try await client.restoreSession()
            markServerReachable()
            connectionError = nil
            lastRefreshed = .now
            return true
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError { return false }
            connectionError = apiError.localizedDescription
            noteServerCheckFailed(apiError)
            Log.auth.warning("Trilium session refresh failed: \(error)")
            return false
        }
    }

    /// Refreshes the server session, pushes offline queues, incremental sync, then WebSocket. Prefer this for the tree toolbar / manual quick sync right after reconnect.
    func refreshSessionThenIncrementalSync(maxWaitSeconds: TimeInterval = 180, downloadChangedBodies: Bool = true) async {
        guard networkMonitor.isConnected,
              client != nil,
              activeProfile != nil,
              isAuthenticated
        else { return }
        connectionError = nil
        let ok = await refreshTriliumSession()
        guard ok else { return }
        await flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
        await runIncrementalSync(maxWaitSeconds: maxWaitSeconds, downloadChangedBodies: downloadChangedBodies)
        startRealtimeIfPossible()
    }

    private func waitWhileSyncing(atMost seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        let deadline = Date().addingTimeInterval(seconds)
        while syncManager.isSyncing, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Creates notes queued while offline (`PendingNoteCreation`), then pushes pending body uploads. Order matters for nested offline children.
    /// - Parameter assumeSessionIsReady: Set `true` when this is called immediately after `restoreSession` / login so we don’t repeat a network round-trip for the creation phase.
    /// Server ids given this session to notes created offline (`ol_…`), for work that needs the note on the server.
    @ObservationIgnored private var offlineNoteIdReplacements: [String: String] = [:]

    /// The server id of a note created offline once it has been uploaded; any other id is returned as it is.
    func serverNoteId(for noteId: String) -> String {
        offlineNoteIdReplacements[noteId] ?? noteId
    }

    func flushPendingLocalChangesIfPossible(assumeSessionIsReady: Bool = false) async {
        if offlineFlushInFlight {
            await withCheckedContinuation { offlineFlushWaiters.append($0) }
            return
        }
        offlineFlushInFlight = true
        defer {
            offlineFlushInFlight = false
            let waiters = offlineFlushWaiters
            offlineFlushWaiters.removeAll()
            for w in waiters { w.resume() }
        }
        // Protected changes need the server's protected session: reopen it after an offline unlock.
        await reopenServerProtectedSessionIfNeeded()
        await flushPendingNoteCreationsIfPossible(assumeSessionIsReady: assumeSessionIsReady)
        await flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: true)
        await flushPendingAttachmentImportsIfPossible(assumeSessionIsReady: true)
        await flushPendingNotePatchesIfPossible(assumeSessionIsReady: true)
        await flushPendingNoteDeletionsIfPossible(assumeSessionIsReady: true)
        await flushPendingBranchMovesIfPossible(assumeSessionIsReady: true)
        // Journal captures Shortcuts saved on the device go once the session is known to work.
        if assumeSessionIsReady {
            // Ticks a widget couldn't hand to the app at once.
            NoteWidgetTodoSync.applyPending()
            await flushShortcutJournalCaptures()
            // Notification answers made offline (Mark as Read, Remove, …).
            if let client, let profileId = activeProfile?.id, TriliumServerCompatibility.usesSyncV42(serverAppInfo) {
                await NotificationActionQueue.shared.flush(profileId: profileId, client: client)
            }
        }
    }

    /// Fire-and-forget: tries to push all pending local changes to the server in the background.
    /// Safe to call at any time; returns immediately. The flush serializes itself, respects
    /// network availability, and leaves pending rows in SwiftData on failure for later retry.
    /// Re-runs automatically if new changes arrived while a flush was in flight.
    func backgroundSyncPendingChanges() {
        // Often called as the app leaves the foreground (Autosave saves then), so ask for time to finish.
        beginUploadBackgroundTime()
        Task { [weak self] in
            defer { self?.endUploadBackgroundTime() }
            guard let self else { return }
            await self.flushPendingLocalChangesIfPossible()
            // If new writes landed while we were flushing (conditional delete kept them),
            // run one more pass so the latest content reaches the server.
            guard let pid = self.activeProfile?.id else { return }
            if self.hasPendingLocalChanges(serverProfileId: pid) {
                await self.flushPendingLocalChangesIfPossible()
            }
        }
    }

    /// Whether anything made on this device is still waiting to reach the server.
    func hasPendingLocalChanges(serverProfileId pid: String) -> Bool {
        let hasCreations = (try? persistence.fetchPendingNoteCreations(serverProfileId: pid))?.isEmpty == false
        let hasPatches = (try? persistence.fetchPendingNotePatches(serverProfileId: pid))?.isEmpty == false
        let hasDeletions = (try? persistence.fetchPendingNoteDeletions(serverProfileId: pid))?.isEmpty == false
        let hasUploads = (try? persistence.fetchPendingNoteBodyUploads(serverProfileId: pid))?.isEmpty == false
        let hasAttachments = (try? persistence.fetchPendingAttachmentImports(serverProfileId: pid))?.isEmpty == false
        return hasCreations || hasPatches || hasDeletions || hasUploads || hasAttachments
    }

    /// Flushes local changes but returns after `seconds` at most; a flush still running then carries on.
    private func flushPendingLocalChanges(waitingAtMost seconds: Double) async {
        let gate = FirstToFinish()
        Task { [weak self] in
            await self?.flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
            gate.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            gate.finish()
        }
        await gate.wait()
        timer.cancel()
    }

    /// Counted, so overlapping uploads share one background task, ended when the last finishes.
    private func beginUploadBackgroundTime() {
        uploadBackgroundTaskUsers += 1
        guard uploadBackgroundTask == .invalid else { return }
        uploadBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TrinoteNoteUpload") { [weak self] in
            // Runs on the main thread, and the task has to end before this returns or iOS ends the app.
            MainActor.assumeIsolated { self?.endUploadBackgroundTime(expired: true) }
        }
    }

    private func endUploadBackgroundTime(expired: Bool = false) {
        uploadBackgroundTaskUsers = expired ? 0 : max(0, uploadBackgroundTaskUsers - 1)
        guard uploadBackgroundTaskUsers == 0, uploadBackgroundTask != .invalid else { return }
        if expired { Log.sync.warning("Background time for uploads ran out; what's left uploads on the next launch or return") }
        UIApplication.shared.endBackgroundTask(uploadBackgroundTask)
        uploadBackgroundTask = .invalid
    }

    func flushPendingNoteCreationsIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        do {
            let pending = try persistence.fetchPendingNoteCreations(serverProfileId: profileId)
            guard !pending.isEmpty else { return }
        } catch {
            Log.sync.warning("Failed to read pending note creations: \(error)")
            return
        }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending note creation flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        var idMap: [String: String] = [:]
        var didApplyAny = false
        // Re-fetch after each success so parent→child order and parent id rewrites from SwiftData are always current.
        // A single snapshot `for row in rows` plus concurrent flushes caused duplicate `createNote` calls and crashes.
        while true {
            let rows: [PendingNoteCreation]
            do {
                rows = try persistence.fetchPendingNoteCreations(serverProfileId: profileId)
            } catch {
                Log.sync.warning("Failed to read pending note creations: \(error)")
                return
            }
            guard let row = rows.first else { break }
            // Every field is read now: the row is deleted once the server answers, another flush can delete it while
            // this one waits on the network, and a deleted model's attributes can't be read afterwards.
            let rowId = row.id
            let localNoteId = row.localNoteId
            let localBranchId = row.localBranchId
            let parentNoteId = row.parentNoteId
            // A protected note's queued title and body are encrypted: they open only while protected notes are
            // unlocked, so the queue waits (in order) until then.
            guard let rowTitle = row.readableTitle, let rowInitialContent = row.readableInitialContent else {
                Log.sync.info("Pending note creation waits for protected notes to be unlocked")
                break
            }
            let titleFromTemplate = row.titleFromTemplate
            let rowIsProtected = row.isProtected
            let noteType = row.noteType
            let rowMime = row.mime
            let initialContent = rowInitialContent
            let attrsJSON = row.initialAttributesJSON
            let resolvedParent = idMap[parentNoteId] ?? parentNoteId

            // Pre-parse attributes to find & resolve ~template before createNote.
            var parsedAttrs: [[String: Any]] = []
            var resolvedTemplateNoteId: String?
            var templateTitleFromAttrs: String?
            if attrsJSON != "[]", !attrsJSON.isEmpty,
               let data = attrsJSON.data(using: .utf8),
               let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                for item in raw {
                    guard let attr = item as? [String: Any] else { continue }
                    parsedAttrs.append(attr)
                }
                for attr in parsedAttrs {
                    guard let type = attr["type"] as? String, type == "relation",
                          let name = attr["name"] as? String, name == "template",
                          let value = attr["value"] as? String else { continue }
                    templateTitleFromAttrs = value
                    resolvedTemplateNoteId = await Self.resolveTemplateTitle(client: client, title: value)
                    break
                }
            }
            if let templateTitleFromAttrs, resolvedTemplateNoteId == nil {
                Log.sync.warning(
                    "Could not resolve template title '\(templateTitleFromAttrs)' for pending note \(localNoteId); falling back to non-template create."
                )
            }

            // Templates only clone attributes; the create request's content is always the
            // note's own body. Sending empty content here used to discard the initial
            // viewport JSON for geo maps (and any other initial body).
            let contentToSend = initialContent
            // v0.109 saves labels together with the note, so its reminders and a Task List never see it without them.
            let sentWithNote = Self.labelsSentWithNote(
                parsedAttrs, hasTemplate: resolvedTemplateNoteId != nil, serverInfo: serverAppInfo
            )

            let request = CreateNoteRequest(
                parentNoteId: resolvedParent,
                title: titleFromTemplate ? nil : rowTitle,
                type: noteType,
                mime: rowMime,
                content: contentToSend,
                notePosition: nil,
                prefix: nil,
                // Made under a protected note while unlocked. Locked by now, the server couldn't encrypt it (it would
                // refuse the request and leave the note stuck in the queue), so it goes up unprotected, as Trilium
                // makes notes while protected notes are locked.
                isProtected: rowIsProtected && protectedSessionActive ? true : nil,
                noteId: nil,
                branchId: nil,
                templateNoteId: resolvedTemplateNoteId,
                attributes: sentWithNote.isEmpty ? nil : sentWithNote
            )
            let attrsForLog: String = {
                let raw = attrsJSON
                if raw.count > 2800 {
                    return String(raw.prefix(2800)) + "…(+\(raw.count - 2800) chars)"
                }
                return raw
            }()
            let flushCreateLog = NoteDiagnostics.describeFlushPendingCreate(
                localNoteId: localNoteId,
                resolvedParent: resolvedParent,
                title: rowTitle,
                noteType: noteType,
                mime: rowMime,
                initialContentLen: initialContent.count,
                contentToSendLen: contentToSend.count,
                templateTitleFromAttrs: templateTitleFromAttrs,
                resolvedTemplateNoteId: resolvedTemplateNoteId,
                attrsJSONTruncated: attrsForLog,
                willPostCreateAttributes: resolvedTemplateNoteId == nil
            )
            Log.noteDiag.info("\(flushCreateLog)")
            Log.sync.info(
                "Flushing pending create \(localNoteId) type=\(noteType) templateNoteId=\(resolvedTemplateNoteId ?? "nil")"
            )
            do {
                let response = try await client.createNote(request)
                let newId = response.note.noteId
                idMap[localNoteId] = newId

                // Apply cache + dequeue **before** attributes. If any `createAttribute` fails, we must not
                // leave the row queued or the next flush would call `createNote` again (duplicate notes).
                try persistence.applyOfflineNoteCreationServerResult(
                    queueRowId: rowId,
                    localNoteId: localNoteId,
                    localBranchId: localBranchId,
                    response: response,
                    serverProfileId: profileId
                )
                offlineNoteIdReplacements[localNoteId] = newId
                HoistedNoteStore.remapOfflineId(from: localNoteId, to: newId, profileId: profileId)
                OpenInEditorChoices.shared.remapOfflineId(from: localNoteId, to: newId, profileId: profileId)
                if hoistedNote?.noteId == localNoteId, let hoisted = hoistedNote {
                    hoistedNote = NoteReference(noteId: newId, title: hoisted.title)
                }
                NotificationCenter.default.post(
                    name: .trinoteOfflineNoteIdReplaced,
                    object: nil,
                    userInfo: ["from": localNoteId, "to": newId]
                )

                // When templateNoteId was provided, the server handles everything:
                // ~template relation, content, type/mime, and child subtree. All other
                // attributes are inherited from the template — adding them directly
                // creates duplicates that break the desktop layout system.
                // Only add attributes when no template was resolved (plain note).
                if resolvedTemplateNoteId != nil {
                    Log.noteDiag.info(
                        "NoteDiag CREATE flush skipPostAttributes noteId=\(newId) reason=templateNoteId_applied_on_server parsedAttrCount=\(parsedAttrs.count)"
                    )
                    await Self.applyCalendarJournalLabelsAfterTemplateCreateIfNeeded(
                        client: client,
                        noteId: newId,
                        parsedAttrs: parsedAttrs
                    )
                    for attr in parsedAttrs where (attr["applyAfterTemplate"] as? Bool) == true && !Self.isSentWithNote(attr, sentWithNote) {
                        guard let type = attr["type"] as? String,
                              let name = attr["name"] as? String,
                              let value = attr["value"] as? String else { continue }
                        do {
                            try await client.createAttribute(CreateAttributeRequest(
                                noteId: newId, type: type, name: name,
                                value: value, isInheritable: (attr["isInheritable"] as? Bool) == true ? true : nil, position: nil
                            ))
                        } catch {
                            Log.sync.warning("createAttribute after template failed for \(newId) (\(type)/\(name)): \(error)")
                        }
                    }
                }
                if resolvedTemplateNoteId == nil {
                    for attr in parsedAttrs where !Self.isSentWithNote(attr, sentWithNote) {
                        guard let type = attr["type"] as? String,
                              let name = attr["name"] as? String else { continue }
                        if type == "relation", name == "template" {
                            guard let value = attr["value"] as? String else { continue }
                            let fallbackId = await Self.resolveTemplateTitle(client: client, title: value)
                            guard let resolvedId = fallbackId else {
                                Log.sync.warning("Skipping unresolvable ~template for note \(newId) (title: \(value))")
                                continue
                            }
                            do {
                                try await client.createAttribute(CreateAttributeRequest(
                                    noteId: newId, type: type, name: name,
                                    value: resolvedId, isInheritable: nil, position: nil
                                ))
                            } catch {
                                Log.sync.warning("createAttribute failed for ~template on \(newId): \(error)")
                            }
                            continue
                        }
                        let value: String
                        if let s = attr["value"] as? String {
                            value = s
                        } else if let n = attr["value"] as? NSNumber {
                            value = n.stringValue
                        } else {
                            continue
                        }
                        let inheritable = (attr["isInheritable"] as? Bool) ?? false
                        do {
                            try await client.createAttribute(CreateAttributeRequest(
                                noteId: newId, type: type, name: name,
                                value: value,
                                isInheritable: inheritable ? true : nil,
                                position: nil
                            ))
                        } catch {
                            Log.sync.warning(
                                "createAttribute failed for flushed note \(newId) (\(type)/\(name)): \(error)"
                            )
                        }
                    }
                }

                if let fresh = try? await client.getNote(newId) {
                    let postCreatePhase = "create.flush.postGetNote serverId=\(newId)"
                    Log.noteDiag.info("\(NoteDiagnostics.describeNoteResponse(fresh, phase: postCreatePhase))")
                    persistNoteResponseToCache(fresh, profileId: profileId)
                } else {
                    Log.noteDiag.warning("NoteDiag CREATE flush postGetNote failed for serverId=\(newId)")
                }

                didApplyAny = true
                Log.sync.info("Flushed offline-created note \(localNoteId) → \(newId)")
            } catch {
                Log.sync.warning("Pending note creation failed for \(localNoteId): \(error)")
                break
            }
        }
        if didApplyAny {
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
    }

    /// The queued labels that go with the note itself. With a template, only the ones it can't know.
    static func labelsSentWithNote(
        _ parsedAttrs: [[String: Any]], hasTemplate: Bool, serverInfo: AppInfoResponse?
    ) -> [OwnedAttributeUpdate] {
        guard TriliumServerCompatibility.usesV0109(serverInfo) else { return [] }
        return parsedAttrs.compactMap { attr in
            guard attr["type"] as? String == "label", let name = attr["name"] as? String,
                  let value = attr["value"] as? String,
                  !hasTemplate || (attr["applyAfterTemplate"] as? Bool) == true
            else { return nil }
            return .label(name, value, isInheritable: (attr["isInheritable"] as? Bool) ?? false)
        }
    }

    private static func isSentWithNote(_ attr: [String: Any], _ sent: [OwnedAttributeUpdate]) -> Bool {
        attr["type"] as? String == "label" && sent.contains { $0.name == attr["name"] as? String && $0.value == attr["value"] as? String }
    }

    /// Pushes queued title changes (`PendingNotePatch`) to the server.
    func flushPendingNotePatchesIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        let pending: [(noteId: String, title: String, mime: String?)]
        do {
            // Values, read now: another flush can delete these rows while this one waits on the network (the
            // WebSocket handler runs deletions outside the serializer), and a deleted model's attributes can't be read.
            // A protected note's queued title opens only while protected notes are unlocked; until then it waits.
            pending = try persistence.fetchPendingNotePatches(serverProfileId: profileId).compactMap { row in
                row.readableTitle.map { (row.noteId, $0, row.mime) }
            }
        } catch {
            Log.sync.warning("Failed to read pending note patches: \(error)")
            return
        }
        guard !pending.isEmpty else { return }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending note patch flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        var didAny = false
        for row in pending {
            do {
                let updated = try await client.updateNote(
                    row.noteId,
                    request: UpdateNoteRequest(
                        title: row.title,
                        type: row.mime != nil ? "code" : nil,
                        mime: row.mime
                    )
                )
                if let cached = try? persistence.fetchCachedNote(id: row.noteId, serverProfileId: profileId) {
                    cached.setReadableTitle(updated.title)
                    cached.mime = updated.mime
                }
                try persistence.deletePendingNotePatch(noteId: row.noteId, serverProfileId: profileId)
                didAny = true
                Log.sync.info("Flushed offline note patch for note \(row.noteId)")
            } catch {
                let apiErr = APIError.from(error)
                let rowNoteId = row.noteId
                if case .notFound = apiErr {
                    try? persistence.deletePendingNotePatch(noteId: rowNoteId, serverProfileId: profileId)
                    didAny = true
                } else if case .serverError(400, _) = apiErr,
                          let fresh = try? await client.getNote(rowNoteId), fresh.isContentWritable == false {
                    // A note the server keeps read-only: the change can never go through, and retrying it would hold
                    // up every row after it.
                    try? persistence.deletePendingNotePatch(noteId: rowNoteId, serverProfileId: profileId)
                    if let cached = try? persistence.fetchCachedNote(id: rowNoteId, serverProfileId: profileId) {
                        cached.setReadableTitle(fresh.title)
                        cached.mime = fresh.mime
                    }
                    refusedChangesNoteTitles.append(fresh.title)
                    didAny = true
                    Log.sync.warning("Dropped pending note patch for \(rowNoteId): the server keeps the note read-only")
                } else {
                    Log.sync.warning("Pending note patch failed for \(rowNoteId): \(error)")
                    break
                }
            }
        }
        if didAny {
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
    }

    /// Pushes queued note deletions (`PendingNoteDeletion`) to the server. Treats 404 (already gone) as success.
    func flushPendingNoteDeletionsIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        let pending: [(id: String, noteId: String, eraseNotes: Bool)]
        do {
            // Values, read now: another flush can delete these rows while this one waits on the network (the
            // WebSocket handler runs deletions outside the serializer), and a deleted model's attributes can't be read.
            pending = try persistence.fetchPendingNoteDeletions(serverProfileId: profileId).map { ($0.id, $0.noteId, $0.eraseNotes) }
        } catch {
            Log.sync.warning("Failed to read pending note deletions: \(error)")
            return
        }
        guard !pending.isEmpty else { return }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending note deletion flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        var didAny = false
        for row in pending {
            do {
                try await client.deleteNote(row.noteId, eraseNotes: row.eraseNotes)
                try persistence.deletePendingNoteDeletion(id: row.id, serverProfileId: profileId)
                GhostNoteTracker.shared.add(row.noteId, serverProfileId: profileId)
                try? persistence.deleteCachedNotes(noteIds: [row.noteId], serverProfileId: profileId, clearGhost: false)
                didAny = true
                Log.sync.info("Flushed offline-queued deletion for note \(row.noteId)")
            } catch {
                let apiErr = APIError.from(error)
                if case .notFound = apiErr {
                    try? persistence.deletePendingNoteDeletion(id: row.id, serverProfileId: profileId)
                    GhostNoteTracker.shared.add(row.noteId, serverProfileId: profileId)
                    try? persistence.deleteCachedNotes(noteIds: [row.noteId], serverProfileId: profileId, clearGhost: false)
                    didAny = true
                    Log.sync.info("Note \(row.noteId) already deleted on server, removed queue entry")
                } else {
                    Log.sync.warning("Pending note deletion failed for \(row.noteId): \(error)")
                    break
                }
            }
        }
        if didAny {
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
    }

    /// Applies queued tree moves (`PendingBranchMove`) after offline note creations (branch ids may remap).
    func flushPendingBranchMovesIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        let pending: [(id: String, sourceBranchId: String, targetParentBranchId: String, sourceNoteId: String)]
        do {
            // Values, read now: another flush can delete these rows while this one waits on the network (the
            // WebSocket handler runs deletions outside the serializer), and a deleted model's attributes can't be read.
            pending = try persistence.fetchPendingBranchMoves(serverProfileId: profileId)
                .map { ($0.id, $0.sourceBranchId, $0.targetParentBranchId, $0.sourceNoteId) }
        } catch {
            Log.sync.warning("Failed to read pending branch moves: \(error)")
            return
        }
        guard !pending.isEmpty else { return }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending branch move flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        var didAny = false
        for row in pending {
            do {
                try await client.moveBranchToParent(branchId: row.sourceBranchId, parentBranchId: row.targetParentBranchId)
                try persistence.deletePendingBranchMove(id: row.id, serverProfileId: profileId)
                didAny = true
                Log.sync.info(
                    "Flushed queued branch move note \(row.sourceNoteId) (branch \(row.sourceBranchId) → parent branch \(row.targetParentBranchId))"
                )
            } catch {
                Log.sync.warning("Pending branch move failed for note \(row.sourceNoteId): \(error)")
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
                break
            }
        }
        if didAny {
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
    }

    /// Pushes bodies queued while offline (`PendingNoteBodyUpload`) after `restoreSession` has obtained CSRF.
    /// - Parameter assumeSessionIsReady: Set `true` when this is called immediately after `restoreSession` / login so we don’t repeat a network round-trip.
    func flushPendingNoteBodyUploadsIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        let pending: [(
            noteId: String, body: Data, mime: String, queuedAt: Date, baseUtcDateModified: String, baseBlobId: String?,
            attachments: [NoteDataAttachmentRow]
        )]
        do {
            // Values, read now: another flush can delete these rows while this one waits on the network (the
            // WebSocket handler runs deletions outside the serializer), and a deleted model's attributes can't be read.
            // A protected note's queued edit is encrypted: it opens only while protected notes are unlocked, and waits
            // until then.
            pending = try persistence.fetchPendingNoteBodyUploads(serverProfileId: profileId)
                .compactMap { row in
                    row.readableBody.map {
                        (row.noteId, $0, row.mime, row.queuedAt, row.baseUtcDateModified, row.baseBlobId, row.readableAttachmentRows)
                    }
                }
        } catch {
            Log.sync.warning("Failed to read pending body uploads: \(error)")
            return
        }
        guard !pending.isEmpty else { return }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending body upload flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        for row in pending {
            let snapshotDate = row.queuedAt
            let rowNoteId = row.noteId
            // A note made offline keeps its temporary id until its creation reaches the server, which renames this
            // row; until then every request for it fails, so it waits without holding up the rows after it.
            if rowNoteId.isOfflineLocalNoteId { continue }
            let rowBody = row.body
            /// Trilium says the note doesn't exist (not just that the request failed).
            var noteMissingOnServer = false
            do {
                let fresh: NoteResponse?
                do {
                    fresh = try await client.getNote(row.noteId)
                } catch {
                    if case .notFound = APIError.from(error) { noteMissingOnServer = true }
                    fresh = nil
                }
                if let fresh, fresh.isContentWritable == false {
                    // A note the server keeps read-only (Trilium 0.107+'s help pages): the body would be refused, and
                    // retrying it would hold up every row after it. Drop it and put the server's copy back.
                    try? persistence.deletePendingNoteBodyUpload(noteId: rowNoteId, serverProfileId: profileId)
                    if let serverBody = try? await client.getNoteContent(rowNoteId) {
                        let parentNoteIds = (try? persistence.fetchCachedNote(id: rowNoteId, serverProfileId: profileId))?.parentNoteIds ?? []
                        try? persistence.cacheNoteContentIfAllowed(
                            rowNoteId,
                            content: serverBody,
                            parentNoteIds: parentNoteIds,
                            serverProfileId: profileId,
                            utcDateModified: fresh.utcDateModified,
                            policy: cacheExclusion
                        )
                    }
                    refusedChangesNoteTitles.append(fresh.title)
                    Log.sync.warning("Dropped pending body upload for \(rowNoteId): the server keeps the note read-only")
                    continue
                }
                let base = row.baseUtcDateModified.trimmingCharacters(in: .whitespacesAndNewlines)
                var isRealConflict = false
                if let fresh {
                    let serverMod = fresh.utcDateModified.trimmingCharacters(in: .whitespacesAndNewlines)
                    let canDetectConflict = !base.isEmpty && !serverMod.isEmpty
                    if canDetectConflict, serverMod != base {
                        // Check whether the timestamp mismatch was caused by our own previous upload.
                        let ownUpload = lastOwnUploadTimestamps[row.noteId] ?? ""
                        // Or by a change that isn't one of the body: the note's date moves when it's renamed, too.
                        let bodyIsUnchanged = row.baseBlobId != nil && fresh.blobId == row.baseBlobId
                        isRealConflict = ownUpload != serverMod && !bodyIsUnchanged
                    }
                    let serverBody = isRealConflict && !fresh.isProtected ? try? await client.getNoteContent(row.noteId) : nil
                    if let serverBody, let own = lastOwnTextUpload, own.noteId == rowNoteId,
                       TriliumBodyTidying.isTidied(serverBody, of: own.body) {
                        isRealConflict = false
                    }
                    if isRealConflict, let serverBody, PendingNoteBodyUpload.serverAlreadyHas(serverBody, queued: rowBody) {
                        // An earlier upload of this body landed, but the app was suspended or killed before it
                        // heard back, so the row stayed (and the record of our own upload went with the app).
                        // The server already has these edits: nothing to copy.
                        lastOwnUploadTimestamps[rowNoteId] = serverMod
                        let parentNoteIds = (try? persistence.fetchCachedNote(id: rowNoteId, serverProfileId: profileId))?.parentNoteIds ?? []
                        try? persistence.cacheNoteContentIfAllowed(
                            rowNoteId,
                            content: serverBody,
                            parentNoteIds: parentNoteIds,
                            serverProfileId: profileId,
                            utcDateModified: serverMod,
                            policy: cacheExclusion
                        )
                        let deleted = (try? persistence.deletePendingNoteBodyUploadIfUnchanged(noteId: rowNoteId, serverProfileId: profileId, snapshotDate: snapshotDate)) ?? true
                        if !deleted {
                            // Edited again since: that body still goes up, measured against the server as it is now.
                            try? persistence.updatePendingBodyUploadBase(
                                noteId: rowNoteId, serverProfileId: profileId, newBase: serverMod, newBlobId: fresh.blobId
                            )
                        }
                        Log.sync.info("Pending body for note \(rowNoteId) was already on the server (an upload cut off before its reply)")
                        continue
                    }
                    if isRealConflict {
                        if fresh.isProtected {
                            try await uploadQueuedBody(client: client, noteId: row.noteId, body: rowBody, mime: row.mime, attachments: row.attachments)
                            Log.sync.warning(
                                "Offline body conflict for protected note \(row.noteId): applied overwrite (duplicate not supported)."
                            )
                        } else if try await addToConflictCopy(
                            of: rowNoteId, writtenOn: row.baseBlobId, body: rowBody, mime: row.mime, attachments: row.attachments, client: client
                        ) {
                            Log.sync.info("Offline body conflict for \(row.noteId): saved in the copy made earlier")
                        } else {
                            let parentId = fresh.parentNoteIds.first ?? "root"
                            let trimmedTitle = fresh.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            let conflictSuffix = String(localized: " (ios-sync-conflict)", comment: "Appended to note title for offline/server merge conflict sibling")
                            let newTitle: String
                            if trimmedTitle.isEmpty {
                                newTitle = String(localized: "Note (ios-sync-conflict)", comment: "Title when original note has no title and iOS saved a conflict copy")
                            } else {
                                newTitle = "\(trimmedTitle)\(conflictSuffix)"
                            }
                            let response = try await client.createChildNoteWithContent(
                                parentNoteId: parentId,
                                title: newTitle,
                                noteType: fresh.type,
                                mime: fresh.mime,
                                body: rowBody,
                                isProtected: persistence.isNewNoteProtected(parentNoteId: parentId, serverProfileId: profileId)
                            )
                            if !row.attachments.isEmpty, let text = String(data: rowBody, encoding: .utf8) {
                                // The copy gets the picture of its own body.
                                try? await client.updateNoteData(response.note.noteId, content: text, attachments: row.attachments)
                            }
                            try? persistence.cacheNoteIfAllowed(from: response.note, serverProfileId: profileId, policy: cacheExclusion)
                            try? persistence.cacheBranchIfAllowed(
                                from: response.branch,
                                parentNoteIdsForNote: response.note.parentNoteIds,
                                serverProfileId: profileId,
                                policy: cacheExclusion
                            )
                            try? persistence.commitBatch()
                            await rememberConflictCopy(response.note.noteId, of: rowNoteId, body: rowBody, client: client)
                            Log.sync.info(
                                "Offline body conflict for \(row.noteId): saved iOS copy as new note \(response.note.noteId) under \(parentId)"
                            )
                        }
                        let deleted = (try? persistence.deletePendingNoteBodyUploadIfUnchanged(noteId: row.noteId, serverProfileId: profileId, snapshotDate: snapshotDate)) ?? true
                        if !fresh.isProtected {
                            if !deleted {
                                // Edited again since: that version goes on from what the copy holds by now.
                                try? persistence.updatePendingBodyUploadBase(
                                    noteId: rowNoteId, serverProfileId: profileId, newBase: "", newBlobId: TriliumBlobId.of(rowBody)
                                )
                            } else if let serverBody {
                                // The edit lives in the copy, and the note is what the server has.
                                let parentNoteIds = (try? persistence.fetchCachedNote(id: rowNoteId, serverProfileId: profileId))?.parentNoteIds ?? []
                                try? persistence.cacheNoteContentIfAllowed(
                                    rowNoteId,
                                    content: serverBody,
                                    parentNoteIds: parentNoteIds,
                                    serverProfileId: profileId,
                                    utcDateModified: fresh.utcDateModified,
                                    policy: cacheExclusion
                                )
                            }
                        }
                        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
                        continue
                    }
                }
                if let filename = fileBodyUploadName(noteId: rowNoteId, server: fresh, mime: row.mime, body: rowBody, profileId: profileId) {
                    // An image or file note's bytes go up as Trilium's own upload sends them. The generic path reads
                    // some binary types as text (Office documents: their MIME names "xml") and would empty them, and it
                    // names every upload `content.<ext>`, which Trilium then keeps as the note's `#originalFileName`.
                    try await client.uploadNoteFileContent(
                        noteId: row.noteId,
                        data: rowBody,
                        filename: filename,
                        contentType: row.mime,
                        savesRevision: true
                    )
                } else {
                    try await uploadQueuedBody(client: client, noteId: row.noteId, body: rowBody, mime: row.mime, attachments: row.attachments)
                }
                if fresh?.isProtected != true, NoteType(rawValue: fresh?.type ?? "") == .text {
                    lastOwnTextUpload = (rowNoteId, rowBody)
                }
                // Fetch the server's new utcDateModified after our upload so that
                // (a) the cache is current for future pending rows, and
                // (b) any surviving pending row won't false-conflict against our own upload.
                let afterUpload = try? await client.getNote(row.noteId)
                let newServerMod = afterUpload?.utcDateModified ?? ""
                if !newServerMod.isEmpty {
                    lastOwnUploadTimestamps[row.noteId] = newServerMod
                    let parentNoteIds = (try? persistence.fetchCachedNote(id: row.noteId, serverProfileId: profileId))?.parentNoteIds ?? []
                    try? persistence.cacheNoteContentIfAllowed(
                        row.noteId,
                        content: rowBody,
                        parentNoteIds: parentNoteIds,
                        serverProfileId: profileId,
                        utcDateModified: newServerMod,
                        policy: cacheExclusion
                    )
                }
                let deleted = (try? persistence.deletePendingNoteBodyUploadIfUnchanged(noteId: row.noteId, serverProfileId: profileId, snapshotDate: snapshotDate)) ?? true
                if !deleted {
                    let isProtected = afterUpload?.isProtected ?? fresh?.isProtected ?? true
                    try? persistence.updatePendingBodyUploadBase(
                        noteId: row.noteId, serverProfileId: profileId, newBase: newServerMod,
                        newBlobId: afterUpload?.blobId ?? (isProtected ? nil : TriliumBlobId.of(rowBody))
                    )
                }
                Log.sync.info("Flushed offline-edited body for note \(rowNoteId)")
            } catch {
                let apiError = APIError.from(error)
                if noteMissingOnServer, case .notFound = apiError {
                    // Deleted on the server: the upload can never succeed, and it would hold up every row after it.
                    try? persistence.deletePendingNoteBodyUpload(noteId: rowNoteId, serverProfileId: profileId)
                    Log.sync.warning("Dropped pending body upload for \(rowNoteId): the note no longer exists on the server")
                    continue
                }
                if PendingBodyUploadRefusal.isRefusal(apiError) {
                    // The server's answer about this body: it stays queued and shown on its note, and the rows after
                    // it go up (one refused row used to hold up every later save, issue #48).
                    try? persistence.recordPendingBodyRefusal(
                        noteId: rowNoteId, serverProfileId: profileId, message: PendingBodyUploadRefusal.message(for: apiError)
                    )
                    Log.sync.warning("Server refused the pending body for \(rowNoteId); going on with the next: \(error)")
                    continue
                }
                Log.sync.warning("Pending body upload failed for \(rowNoteId): \(error)")
                break
            }
        }
        NotificationCenter.default.post(name: .trinotePendingBodyUploadsChanged, object: nil)
    }

    /// A queued body as it goes up: with the attachments queued with it (a handwriting note's picture) in one save, as
    /// Trilium saves them, so the server never holds a picture of strokes its body lacks; alone otherwise.
    private func uploadQueuedBody(
        client: any TriliumClientProtocol,
        noteId: String,
        body: Data,
        mime: String,
        attachments: [NoteDataAttachmentRow]
    ) async throws {
        if !attachments.isEmpty, let text = String(data: body, encoding: .utf8) {
            try await client.updateNoteData(noteId, content: text, attachments: attachments)
        } else {
            try await client.updateNoteContent(noteId, content: body, contentType: mime)
        }
    }

    /// Saves an edit in the copy made earlier, when it goes on from what that copy holds and nobody has changed the copy.
    /// - Returns: Whether it did; the edit gets a new copy otherwise.
    private func addToConflictCopy(
        of noteId: String,
        writtenOn baseBlobId: String?,
        body: Data,
        mime: String,
        attachments: [NoteDataAttachmentRow],
        client: any TriliumClientProtocol
    ) async throws -> Bool {
        guard let copy = conflictCopies[noteId], copy.body == baseBlobId,
              let current = try? await client.getNote(copy.copyNoteId), current.blobId == copy.blobId
        else { return false }
        try await uploadQueuedBody(client: client, noteId: copy.copyNoteId, body: body, mime: mime, attachments: attachments)
        await rememberConflictCopy(copy.copyNoteId, of: noteId, body: body, client: client)
        return true
    }

    private func rememberConflictCopy(_ copyNoteId: String, of noteId: String, body: Data, client: any TriliumClientProtocol) async {
        let stored = try? await client.getNote(copyNoteId)
        conflictCopies[noteId] = (copyNoteId, TriliumBlobId.of(body), stored?.blobId)
    }

    /// The name a pending body goes up under when it's an image or file note's bytes; nil for every other note, and for
    /// a file note whose body is text (that still goes up as text). Trilium's `#originalFileName` comes first (a shared
    /// file's queued label), then the note's title with the extension its MIME implies.
    private func fileBodyUploadName(noteId: String, server: NoteResponse?, mime: String, body: Data, profileId: String) -> String? {
        let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId)
        let type = server?.type ?? cached?.noteType ?? ""
        guard type == NoteType.file.rawValue || type == NoteType.image.rawValue else { return nil }
        if TriliumNoteBodyEncoding.usesUTF8JSONContent(type: type, mime: mime), String(data: body, encoding: .utf8) != nil {
            return nil
        }
        let labelName = SharedImportImporter.originalFileNameLabel
        let serverLabel = server?.attributes.first { $0.type == "label" && $0.name == labelName }?.value
        let cachedLabel = (try? persistence.fetchCachedAttributes(noteId: noteId, serverProfileId: profileId))?
            .first { $0.type == "label" && $0.name == labelName }?.value
        for label in [serverLabel, cachedLabel] {
            if let name = label?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        }
        return OfficeMimeTypes.filename(fromTitle: server?.title ?? cached?.readableTitle ?? "", mime: mime)
    }

    /// Uploads attachments queued from local note transfer after the owning note has a server id.
    func flushPendingAttachmentImportsIfPossible(assumeSessionIsReady: Bool = false) async {
        guard isOnline,
              let client,
              let profile = activeProfile
        else { return }
        let profileId = profile.id
        let pending: [(id: String, noteId: String, drawingId: String?)]
        do {
            // Ids, read now: a share import can upload and delete these rows while this flush waits on the network,
            // and a deleted model's attributes can't be read. Each row's data is read just before its upload.
            let rows = try persistence.fetchPendingAttachmentImports(serverProfileId: profileId)
            let sourceIds = Dictionary(grouping: rows, by: \.noteId).mapValues { Set($0.compactMap(\.sourceAttachmentId)) }
            let mapped: [(id: String, noteId: String, drawingId: String?)] = rows.map {
                ($0.id, $0.noteId, CrossInstanceCopyBodyRewriter.drawingPictureOwner(title: $0.title, among: sourceIds[$0.noteId] ?? []))
            }
            // A drawing's picture is named after the drawing's attachment id, so it goes up after the drawing.
            pending = mapped.filter { $0.drawingId == nil } + mapped.filter { $0.drawingId != nil }
        } catch {
            Log.sync.warning("Failed to read pending attachment imports: \(error)")
            return
        }
        guard !pending.isEmpty else { return }
        if !assumeSessionIsReady, let tc = client as? TriliumClient {
            do {
                try await restoreSessionWithTimeout(client: tc, seconds: 10)
            } catch {
                Log.sync.warning("Pending attachment import flush skipped — session refresh failed: \(error)")
                return
            }
        }
        await touchServerProtectedSession()
        var newAttachmentIds: [String: [String: String]] = [:]
        defer {
            // Embeds name attachments by id, and the server erases the ones no body names.
            let client = client
            Task { [newAttachmentIds] in
                for (noteId, map) in newAttachmentIds {
                    await Self.repointEmbeddedAttachments(noteId: noteId, map: map, client: client)
                }
            }
        }
        for row in pending {
            if row.noteId.isOfflineLocalNoteId {
                let stillPending = (try? persistence.hasPendingNoteCreation(noteId: row.noteId, serverProfileId: profileId)) ?? true
                if stillPending { continue }
            }
            // Gone when the share import that queued it has uploaded it meanwhile.
            guard let current = (try? persistence.fetchPendingAttachmentImports(noteId: row.noteId, serverProfileId: profileId))?
                .first(where: { $0.id == row.id })
            else { continue }
            let data = current.data
            let sourceAttachmentId = current.sourceAttachmentId
            var filename = current.title
            if let drawingId = row.drawingId, let newDrawingId = newAttachmentIds[row.noteId]?[drawingId] {
                filename = "\(newDrawingId).svg"
            }
            let contentType = current.mime
            do {
                let newId = try await client.uploadNoteAttachment(
                    noteId: row.noteId,
                    data: data,
                    filename: filename,
                    contentType: contentType
                )
                if let sourceAttachmentId { newAttachmentIds[row.noteId, default: [:]][sourceAttachmentId] = newId }
                try persistence.deletePendingAttachmentImport(id: row.id, serverProfileId: profileId)
                Log.sync.info("Flushed local-transfer attachment for note \(row.noteId)")
            } catch {
                Log.sync.warning("Pending attachment import failed for note \(row.noteId): \(error)")
                break
            }
        }
    }

    /// Re-points a transferred note's embeds at its newly uploaded attachments.
    private static func repointEmbeddedAttachments(noteId: String, map: [String: String], client: (any TriliumClientProtocol)?) async {
        guard !map.isEmpty, let client, let body = try? await client.getNoteContent(noteId) else { return }
        let rewritten = CrossInstanceCopyBodyRewriter.rewrite(body, attachmentIdMap: map, imageNoteIdMap: [:], imageNoteToAttachmentId: [:])
        guard rewritten != body else { return }
        do {
            try await client.updateNoteContent(noteId, content: rewritten, contentType: "text/html")
        } catch {
            Log.sync.warning("Couldn't re-point embedded attachments for note \(noteId): \(error)")
        }
    }

    func bootstrap() async {
        isLoading = true
        defer { isLoading = false }
        localTransfer.configure(appState: self)
        shareImport.configure(appState: self)

        do {
            if let profile = try persistence.activeProfile() {
                activeProfile = profile
                syncManager.restoreSyncState(profileId: profile.id)
                await quickActivateProfileForLaunch(profile)
            }
        } catch {
            Log.auth.error("Bootstrap failed: \(error)")
            connectionError = error.localizedDescription
        }
        shareImport.checkForPendingPayload()
        observeNotesForWidgets()
        // After `isLoading` clears: a Shortcut that opened the app may be waiting for a note.
        Task { @MainActor in await self.handleExternalOpenRequests() }
        // …or a notification banner that was tapped.
        deliverPendingNotificationOpen()
    }

    private func triliumInstanceId(for profile: ServerProfile) async throws -> String {
        if let existing = try await keychain.loadTriliumInstanceId(forServer: profile.id) {
            return existing
        }
        let fresh = UUID().uuidString
        try await keychain.saveTriliumInstanceId(fresh, forServer: profile.id)
        return fresh
    }

    private func makeTriliumClient(
        baseURL: URL,
        profileId: String,
        persistedCookieData: Data?,
        pendingCloudflareAccessCredentials: CloudflareAccessCredentials? = nil,
        skipBootstrapWithoutOIDCSession: Bool? = nil
    ) async -> TriliumClient {
        let profile = (try? persistence.fetchServerProfiles())?.first(where: { $0.id == profileId })
        let skipBootstrap: Bool
        if let skipBootstrapWithoutOIDCSession {
            skipBootstrap = skipBootstrapWithoutOIDCSession
        } else if let profile {
            skipBootstrap = profile.authMethod == .sso
        } else {
            skipBootstrap = false
        }
        return await TriliumSessionFactory.makeClient(
            baseURL: baseURL,
            profileId: profileId,
            persistedCookieData: persistedCookieData,
            pendingCloudflareAccessCredentials: pendingCloudflareAccessCredentials,
            skipBootstrapWithoutOIDCSession: skipBootstrap,
            addresses: profile?.allBaseURLs ?? [],
            keychain: keychain
        )
    }

    /// The address to build a client on before any check: the Internal URL on a home network (issue #6), else the
    /// External URL. A server without an Internal URL gets `profile.url` without anything about the network read.
    private func initialServerAddress(for profile: ServerProfile) async -> URL? {
        guard profile.hasInternalAddress else { return profile.url }
        let candidates = await ServerAddressChooser.candidates(
            for: profile,
            reader: networkInfo,
            internalFailedOn: internalAddressFailedOn
        )
        return candidates.addresses.first?.url ?? profile.url
    }

    /// Restores the session on the address the network calls for, falling back from the Internal URL to the External
    /// one (issue #6), and returns the client the server confirmed. With `installsClient`, a client built for the
    /// other address becomes `client` at once. A server without an Internal URL: exactly
    /// `restoreSessionWithTimeout(client:seconds:)` on `client`, nothing about the network read.
    private func restoreSessionOnBestAddress(
        profile: ServerProfile,
        client: TriliumClient,
        seconds: TimeInterval,
        installsClient: Bool
    ) async throws -> TriliumClient {
        guard profile.hasInternalAddress else {
            try await restoreSessionWithTimeout(client: client, seconds: seconds)
            return client
        }
        let profileId = profile.id
        let (addresses, networkKey) = await ServerAddressChooser.candidates(
            for: profile,
            reader: networkInfo,
            internalFailedOn: internalAddressFailedOn
        )
        let result = try await TriliumSessionFactory.restoreSession(
            trying: addresses,
            startingWith: client,
            timeout: seconds,
            makeClient: { [weak self] url in
                guard let self else {
                    return await TriliumSessionFactory.makeClient(
                        baseURL: url, profileId: profileId, persistedCookieData: nil, skipBootstrapWithoutOIDCSession: false
                    )
                }
                let cookieData = try? await self.keychain.loadSessionCookies(forServer: profileId)
                let newClient = await self.makeTriliumClient(baseURL: url, profileId: profileId, persistedCookieData: cookieData)
                if installsClient, self.activeProfile?.id == profileId {
                    self.client = newClient
                }
                return newClient
            },
            restore: { [weak self] candidate, timeout in
                guard let self else { throw APIError.cancelled }
                try await self.restoreSessionWithTimeout(client: candidate, seconds: timeout)
            }
        )
        if result.internalAddressFailed {
            internalAddressFailedOn = networkKey
        }
        Log.auth.info("Using the \(result.address.kind.rawValue, privacy: .public) URL for \(profile.name, privacy: .private)")
        return result.client
    }

    enum InternalAddressTestResult: Equatable {
        /// The address answered and accepted this server's sign-in: the same Trilium.
        case signedIn
        /// A Trilium answered but refused the sign-in: likely another server, or the session ended.
        case refused
        /// Nothing usable answered there; the message says what happened.
        case unreachable(String)
        /// No sign-in is stored on the device to test with.
        case noSession
    }

    /// Tries `internalURL` with `profile`'s stored session moved onto it, for the Server Addresses screen's Test
    /// button. Uses a client of its own; the active one is left as it is.
    func testInternalAddress(_ internalURL: URL, for profile: ServerProfile) async -> InternalAddressTestResult {
        guard let externalURL = profile.url else { return .unreachable(APIError.invalidURL.localizedDescription) }
        guard let cookieData = try? await keychain.loadSessionCookies(forServer: profile.id), !cookieData.isEmpty else {
            return .noSession
        }
        let probe = await TriliumSessionFactory.makeClient(
            baseURL: internalURL,
            profileId: profile.id,
            persistedCookieData: cookieData,
            skipBootstrapWithoutOIDCSession: profile.authMethod == .sso,
            addresses: [externalURL, internalURL],
            keychain: keychain
        )
        do {
            try await TriliumSessionFactory.restoreSession(of: probe, timeout: Self.serverCheckSeconds)
            return .signedIn
        } catch {
            let apiError = APIError.from(error)
            if apiError.isAuthError { return .refused }
            return .unreachable(apiError.localizedDescription)
        }
    }

    /// The Internal URL or home networks of the active server changed in Settings: start again from the External
    /// URL and check, which moves to the Internal URL where it applies.
    func serverAddressesChanged() async {
        forgetInternalAddressFailure()
        guard isAuthenticated, let profile = activeProfile, let url = profile.url,
              let current = client as? TriliumClient else { return }
        if current.baseURL != url || current.otherAddresses != profile.allBaseURLs.filter({ $0 != url }) {
            let cookieData = try? await keychain.loadSessionCookies(forServer: profile.id)
            client = await makeTriliumClient(baseURL: url, profileId: profile.id, persistedCookieData: cookieData)
        }
        await checkServerAndCatchUp()
        startRealtimeIfPossible()
    }

    /// Short-lived client for another signed-in profile. Does not change `activeProfile`, sync, or UI.
    func makeRestoredClient(for profile: ServerProfile) async throws -> TriliumClient {
        guard let url = profile.url else { throw APIError.invalidURL }
        let cookieData = try await keychain.loadSessionCookies(forServer: profile.id)
        guard let cookieData, !cookieData.isEmpty else { throw APIError.noToken }
        let startURL = await initialServerAddress(for: profile) ?? url
        let newClient = await makeTriliumClient(baseURL: startURL, profileId: profile.id, persistedCookieData: cookieData)
        let used = try await restoreSessionOnBestAddress(profile: profile, client: newClient, seconds: 12, installsClient: false)
        await saveSessionCookies(of: used, profileId: profile.id, reason: "restored client")
        return used
    }

    /// Switches instance after the current UI (sheet/alert) has dismissed. The work is owned by `AppState` so tearing down `NavigationStack`s cannot cancel it.
    func scheduleActivateProfile(id profileId: String, after milliseconds: Int = 350) {
        Task { @MainActor in
            if milliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(milliseconds))
            }
            guard let profile = (try? persistence.fetchServerProfiles())?.first(where: { $0.id == profileId }) else {
                connectionError = String(
                    localized: "That instance is no longer signed in.",
                    comment: "Scheduled profile switch missing instance"
                )
                return
            }
            do {
                try await activateProfile(profile)
            } catch {
                let api = APIError.from(error)
                if case .cancelled = api { return }
                connectionError = api.localizedDescription
            }
        }
    }

    func hasCloudflareAccessCredentials(for profile: ServerProfile) async -> Bool {
        (try? await keychain.hasCloudflareAccessCredentials(forServer: profile.id)) ?? false
    }

    /// Recreates the active `TriliumClient` after Cloudflare Access settings change.
    func rebuildActiveClientIfNeeded() async {
        guard isAuthenticated, let profile = activeProfile, let externalURL = profile.url else { return }
        // Stays on the address in use (the Internal URL at home, issue #6).
        let url = (client as? TriliumClient)?.baseURL ?? externalURL
        let cookieData = try? await keychain.loadSessionCookies(forServer: profile.id)
        let newClient = await makeTriliumClient(baseURL: url, profileId: profile.id, persistedCookieData: cookieData)
        self.client = newClient
        do {
            try await restoreSessionWithTimeout(client: newClient, seconds: 12)
            connectionError = nil
            lastRefreshed = .now
            await saveSessionCookies(of: newClient, profileId: profile.id, reason: "client rebuilt")
        } catch {
            connectionError = APIError.from(error).localizedDescription
        }
        startRealtimeIfPossible()
    }

    /// Whether live updates are connected, or trying to be.
    var hasLiveUpdatesConnection: Bool { realtime != nil }

    func startRealtimeIfPossible() {
        // Invalidated, not just stopped: a stopped connection stays in memory (its URLSession keeps it) and a late
        // close from the server could start it again beside the new one.
        realtime?.invalidate()
        realtime = nil
        // A sync or check that ends in the background leaves this to the return to the foreground.
        guard !isInBackground, !startedInBackground, let client = client as? TriliumClient,
              activeProfile?.id != nil else { return }

        let storage = client.httpCookieStorage
        let base = client.baseURL
        let cfCredentials = client.cloudflareAccessCredentials
        realtime = TriliumWebSocketConnection(
            baseURL: base,
            cookieStorage: storage,
            cloudflareAccessCredentials: cfCredentials,
            onEvent: { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    guard let c = self.client, let pid = self.activeProfile?.id else { return }
                    await self.flushPendingNoteDeletionsIfPossible(assumeSessionIsReady: true)
                    if let iid = try? await self.keychain.loadTriliumInstanceId(forServer: pid) {
                        self.syncManager.incrementalSync(client: c, profileId: pid, triliumInstanceId: iid)
                    }
                }
            },
            onSessionRevoked: { [weak self] in
                Task { @MainActor [weak self] in await self?.confirmSessionAfterRevocationNotice() }
            },
            onProtectedSessionLogout: { [weak self] in
                Task { @MainActor in
                    self?.protectedSessionActive = false
                }
            },
            onServerPullProgress: { [weak self] progress in
                Task { @MainActor in
                    self?.syncManager.setServerPullProgress(
                        progress.map { SyncManager.ServerPullProgress(pulled: $0.pulled, total: $0.total) }
                    )
                }
            },
            onTaskProgress: { [weak self] progress in
                Task { @MainActor in
                    self?.serverTaskProgressHandlers[progress.taskId]?(progress)
                }
            },
            onReconnected: { [weak self] afterLongGap in
                Task { @MainActor in
                    guard let self else { return }
                    if afterLongGap {
                        // The server may have restarted (an upgrade does that), so its version may have changed, and
                        // changes made meanwhile weren't announced.
                        await self.refreshServerAppInfo()
                        await self.refreshAIConfig()
                        await self.refreshTaskStates()
                        await self.refreshPlugins()
                        await self.refreshIconPacks(maxAge: Self.iconPackRefreshAge)
                        await self.runIncrementalSync(maxWaitSeconds: 0)
                    }
                    if self.supportsNotifications {
                        self.notificationCenter.connectionRestarted()
                    }
                }
            },
            onNotificationSignal: { [weak self] signal in
                Task { @MainActor in
                    guard let self, self.supportsNotifications else { return }
                    self.notificationCenter.handle(signal)
                    if case .remindersChanged = signal { self.scheduleReminderReschedule() }
                }
            },
            csrfTokenProvider: { [weak self] refresh in
                await self?.realtimeCsrfToken(refresh: refresh)
            }
        )
        realtime?.start()
    }

    /// The token the WebSocket opens with on a Trilium sync 42+ server; `nil` for an older one, which admits a
    /// connection as it opens. After a refusal (`refresh`) the server's version is read again first, since a server
    /// upgraded while Trinote ran refuses a connection that sent no token.
    private func realtimeCsrfToken(refresh: Bool) async -> String? {
        if refresh { await refreshServerAppInfo() }
        guard let tc = client as? TriliumClient, TriliumServerCompatibility.usesSyncV42(serverAppInfo) else { return nil }
        return await tc.realtimeCsrfToken(refresh: refresh)
    }

    /// Re-reads the server's version (`/api/app-info`) for the `TriliumServerCompatibility` gates, which otherwise
    /// only refresh with the session. A server upgraded while Trinote stays open is picked up here.
    func refreshServerAppInfo() async {
        guard isOnline, let client else { return }
        do {
            let info = try await client.getAppInfo()
            if info.appVersion != serverAppInfo?.appVersion {
                Log.api.info("Server version now \(info.appVersion) (was \(self.serverAppInfo?.appVersion ?? "unknown"))")
            }
            serverAppInfo = info
            rememberServerVersion()
        } catch {
            Log.api.warning("Could not re-read the server version: \(error)")
        }
    }

    // MARK: - AI chat

    /// Whether the AI chat can be used right now (see `AIFeatureAvailability`).
    var aiAvailability: AIFeatureAvailability {
        AIFeatureAvailability(serverInfo: serverAppInfo, isOnline: isOnline, config: aiConfig)
    }

    /// Whether to offer the AI screens: the server supports the chat and Trilium's AI switch was on at the last read.
    var showsAIEntryPoints: Bool {
        AIFeatureAvailability.showsEntryPoints(serverInfo: serverAppInfo, config: aiConfig)
    }

    /// Re-reads Trilium's AI options (`GET /api/options`): after sign-in, on reconnect, when an AI screen appears and
    /// after every option write. A failed read keeps the last reading. API keys never leave the parse.
    @discardableResult
    func refreshAIConfig() async -> TriliumAIConfig? {
        guard canReadServerSettings, let client, let profile = activeProfile else { return aiConfig }
        do {
            let options = try await client.getOptions()
            guard activeProfile?.id == profile.id else { return aiConfig }
            aiConfig = TriliumAIConfig(options: options)
            serverAutoLinkPreviewsEnabled = options.autoLinkPreviewsEnabled
            rememberDisplayOptions(options.values, profileId: profile.id)
            if supportsNotifications {
                NotificationOptions(values: options.values).save(profileId: profile.id)
            }
        } catch {
            Log.api.warning("Could not read the server's AI options: \(error)")
        }
        return aiConfig
    }

    // MARK: - To-do task states

    /// Re-reads the server's task states (`_taskStates`): after sign-in, on reconnect, when a sync pull touches them and
    /// when the Task States screen appears or writes. Offline, the remembered list stays.
    func refreshTaskStates() async {
        observeTaskStatesChangedIfNeeded()
        guard let profile = activeProfile else { return }
        taskStates.activate(profileId: profile.id)
        guard canReadServerSettings, let client else { return }
        await taskStates.refresh(client: client, serverInfo: serverAppInfo, profileId: profile.id)
    }

    private func observeTaskStatesChangedIfNeeded() {
        guard taskStatesChangedObserver == nil else { return }
        taskStatesChangedObserver = NotificationCenter.default.addObserver(
            forName: .trinoteTaskStatesChanged, object: nil, queue: .main
        ) { [weak self] notification in
            let profileId = notification.userInfo?["profileId"] as? String
            Task { @MainActor in
                guard let self, profileId == self.activeProfile?.id else { return }
                await self.refreshTaskStates()
            }
        }
    }

    // MARK: - Plugins

    /// Re-reads what the server's plugins call their notes, for their names and icons here (Trilium v0.109+).
    func refreshPlugins() async {
        guard serverIsV0109, canReadServerSettings, let client, let profile = activeProfile else { return }
        do {
            let kinds = PluginNotes.kindsByMime(try await client.getPlugins())
            guard activeProfile?.id == profile.id, kinds != PluginNotes.kinds.active() ?? [:] else { return }
            PluginNotes.kinds.save(kinds, profileId: profile.id)
            persistence.invalidateDerivedCaches()
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        } catch {
            Log.api.warning("Could not read the server's plugins: \(error)")
        }
    }

    // MARK: - Icon packs

    /// How old the icon packs read from the server may get before a sign-in or reconnect reads them again. Changes made
    /// meanwhile arrive through sync (`IconPackSyncSignal`); the reply can be large with a big pack.
    static let iconPackRefreshAge: TimeInterval = 6 * 60 * 60

    /// Re-reads the server's icon packs, unless the last read is younger than `maxAge`. Offline, the kept ones stay.
    func refreshIconPacks(maxAge: TimeInterval = 0) async {
        observeIconPacksIfNeeded()
        guard let profile = activeProfile else { return }
        iconPacks.activate(profileId: profile.id)
        guard canReadServerSettings, let client else { return }
        await iconPacks.refresh(client: client, profileId: profile.id, maxAge: maxAge)
    }

    private func observeIconPacksIfNeeded() {
        if iconPacksChangedObserver == nil {
            // Icons resolved before the packs changed are resolved again: the cache's answers, then the tree's rows.
            iconPacksChangedObserver = NotificationCenter.default.addObserver(
                forName: .trinoteIconPacksChanged, object: nil, queue: .main
            ) { _ in
                Task { @MainActor in
                    PersistenceManager.shared.invalidateDerivedCaches()
                    NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
                }
            }
        }
        if iconPacksTouchedObserver == nil {
            iconPacksTouchedObserver = NotificationCenter.default.addObserver(
                forName: .trinoteIconPacksTouched, object: nil, queue: .main
            ) { [weak self] notification in
                let profileId = notification.userInfo?["profileId"] as? String
                Task { @MainActor in
                    guard let self, profileId == self.activeProfile?.id else { return }
                    await self.refreshIconPacks()
                }
            }
        }
    }

    /// Writes AI options (`PUT /api/options`), then re-reads them so the screens show what the server holds.
    func updateAIOptions(_ values: [String: String]) async throws {
        guard let client else { throw APIError.noToken }
        try await client.updateOptions(values)
        await refreshAIConfig()
    }

    /// Calls `onProgress` with each WebSocket progress message for `taskId` until `stopTrackingServerTask`.
    func trackServerTask(_ taskId: String, onProgress: @escaping @MainActor (ServerTaskProgress) -> Void) {
        serverTaskProgressHandlers[taskId] = onProgress
    }

    func stopTrackingServerTask(_ taskId: String) {
        serverTaskProgressHandlers[taskId] = nil
    }

    /// Bounded wait so offline / captive networks don’t leave bootstrap on “Connecting…” until URLSession’s default timeout.
    private func restoreSessionWithTimeout(client: TriliumClient, seconds: TimeInterval = 12) async throws {
        try await TriliumSessionFactory.restoreSession(of: client, timeout: seconds)
        serverAppInfo = await client.lastFetchedAppInfo
        // A client being tried for another server isn't the active one yet.
        if (self.client as? TriliumClient) === client { rememberServerVersion() }
    }

    /// Use SwiftData branch rows to repopulate `CachedNote` parent/child id lists (fixes detail sub-notes when incremental rows omitted tree fields).
    private func enterOfflineCacheMode(profile: ServerProfile) async {
        self.isAuthenticated = true
        self.connectionError = String(localized: "Offline — showing cached notes. Connect to refresh.", comment: "Banner when launch continues without server")
        self.lastRefreshed = nil
        try? persistence.setActiveProfile(profile)
        Log.auth.info("Proceeding offline with persisted session cookies for \(profile.name)")
        _ = try? await triliumInstanceId(for: profile)
        await runIncrementalSync(maxWaitSeconds: 0)
        startRealtimeIfPossible()
        let profileId = profile.id
        Task { @MainActor in
            try? persistence.reconcileCachedNoteBranchesMetadata(serverProfileId: profileId)
        }
    }

    /// Fast path for cold launch: attach client + profile, show cached UI when cookies exist, then validate session and sync in the background.
    private func quickActivateProfileForLaunch(_ profile: ServerProfile) async {
        guard let externalURL = profile.url else { return }
        let url = await initialServerAddress(for: profile) ?? externalURL
        let cookieData = try? await keychain.loadSessionCookies(forServer: profile.id)
        let newClient = await makeTriliumClient(baseURL: url, profileId: profile.id, persistedCookieData: cookieData)
        let hadPersistedSessionCookies = cookieData.map { !$0.isEmpty } ?? false

        self.client = newClient
        self.activeProfile = profile

        guard hadPersistedSessionCookies else {
            self.isAuthenticated = false
            return
        }

        showCachedNotesBeforeSessionCheck(profileId: profile.id)
        self.connectionError = nil
        try? persistence.setActiveProfile(profile)

        if !networkMonitor.isConnected {
            Task { @MainActor in
                await self.enterOfflineCacheMode(profile: profile)
            }
            return
        }

        Task { @MainActor in
            await self.checkSessionAfterLaunch(profile: profile)
        }
    }

    /// Signs in with the stored login, before the server has confirmed it.
    func showCachedNotesBeforeSessionCheck(profileId: String) {
        // Both before `isAuthenticated`, so the work it starts sees them: a server that couldn't be reached last time
        // starts this launch from the cache (no waiting on it while the check runs), and nothing that needs the
        // session is asked before the check has gone through.
        resetServerReachability(profileId: profileId)
        awaitsFirstSessionCheck = true
        isAuthenticated = true
    }

    /// Runs after launch, with the cached notes already showing: `restoreSession`, offline queues, a full or quick
    /// sync (`OfflineCacheSettings.fullSyncOnLaunch`), WebSocket.
    ///
    /// Signed in on this phone, the person stays signed in whatever the check finds, until they sign out: a server
    /// that is down or out of reach leaves the app on its cache (checking again), and a session the server refused
    /// shows the Signed Out alert over the cached notes, as it does while the app runs.
    func checkSessionAfterLaunch(profile: ServerProfile) async {
        guard let client else { return }
        do {
            // This is the launch's server check: one set off by a network change meanwhile would only repeat it.
            isCheckingServer = true
            var checkedClient: TriliumClient?
            do {
                if let tc = client as? TriliumClient {
                    checkedClient = try await restoreSessionOnBestAddress(
                        profile: profile,
                        client: tc,
                        seconds: Self.serverCheckSeconds,
                        installsClient: true
                    )
                } else {
                    try await TriliumSessionFactory.restoreSession(of: client, timeout: Self.serverCheckSeconds)
                }
                isCheckingServer = false
            } catch {
                isCheckingServer = false
                throw error
            }
            guard activeProfile?.id == profile.id else { return }
            markServerReachable()
            rememberServerVersion()
            await resumeOrEndProtectedSessionAfterLaunch(profileId: profile.id)
            self.connectionError = nil
            self.lastRefreshed = .now
            if let checkedClient {
                await saveSessionCookies(of: checkedClient, profileId: profile.id, reason: "launch")
            }
            Log.auth.info("Connected to \(profile.name)")
            syncManager.restoreSyncState(profileId: profile.id)
            _ = try await triliumInstanceId(for: profile)
            await flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
            // With "Full sync on every launch" off (for large vaults), pull only what changed, unless there's been no
            // full sync, it's over a week old, or there's no cursor to pull from.
            var fullSyncNow = OfflineCacheSettings.load(profileId: profile.id).fullSyncOnLaunch
            if !fullSyncNow {
                fullSyncNow = await syncManager.launchNeedsFullSync(profileId: profile.id)
            }
            if fullSyncNow {
                await runFullSync(maxWaitSeconds: 0)
            } else {
                await runIncrementalSync(maxWaitSeconds: 0)
            }
            startRealtimeIfPossible()
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError { return }
            guard activeProfile?.id == profile.id else { return }
            if apiError.isServerOutOfReach {
                // The phone has a network but no working server answered: cache only, until a later check reaches it.
                Log.auth.warning("Server out of reach at launch, working from the cache: \(error)")
                markServerUnreachable()
                await enterOfflineCacheMode(profile: profile)
            } else {
                // The session was refused: the cached notes stay open, and the alert offers to sign in again.
                Log.auth.warning("Session refused at launch, keeping the cached notes: \(error)")
                if case .unauthorized = apiError { markServerReachable(sessionConfirmed: false) }
                self.connectionError = apiError.localizedDescription
                self.sessionEndedByServer = true
            }
        }
    }

    func activateProfile(_ profile: ServerProfile) async throws {
        guard let url = profile.url else { throw APIError.invalidURL }

        let cookieData = try? await keychain.loadSessionCookies(forServer: profile.id)
        let hadPersistedSessionCookies = cookieData.map { !$0.isEmpty } ?? false
        guard hadPersistedSessionCookies else {
            throw APIError.noToken
        }

        if activeProfile?.id != profile.id {
            NotificationCenter.default.post(name: .trinoteWillSwitchServerProfile, object: nil)
            tabNavigationResetGeneration += 1
            serverAppInfo = nil
            aiConfig = nil
            await Task.yield()
        }

        syncManager.cancel()
        // Invalidated, not stopped: a reconnect it had scheduled would otherwise reopen it to the old server. Every way
        // out of here starts a new one (`startRealtimeIfPossible`).
        realtime?.invalidate()
        realtime = nil

        if activeProfile?.id != profile.id {
            forgetInternalAddressFailure()
        }
        let startURL = await initialServerAddress(for: profile) ?? url
        let newClient = await makeTriliumClient(baseURL: startURL, profileId: profile.id, persistedCookieData: cookieData)

        let previousClient = self.client
        let previousProfile = self.activeProfile
        let previousAuthenticated = self.isAuthenticated
        let previousConnectionError = self.connectionError
        let previousLastRefreshed = self.lastRefreshed
        let previousProtectedSession = self.protectedSessionActive

        if !networkMonitor.isConnected {
            self.client = newClient
            self.activeProfile = profile
            self.protectedSessionActive = false
            resetServerReachability(profileId: profile.id)
            syncManager.restoreSyncState(profileId: profile.id)
            await enterOfflineCacheMode(profile: profile)
            return
        }

        do {
            let usedClient = try await restoreSessionOnBestAddress(
                profile: profile,
                client: newClient,
                seconds: 12,
                installsClient: false
            )
            self.client = usedClient
            self.activeProfile = profile
            self.protectedSessionActive = false
            markServerReachable()
            await endServerProtectedSessionAndPersistCookies()
            self.isAuthenticated = true
            self.connectionError = nil
            self.lastRefreshed = .now
            try persistence.setActiveProfile(profile)
            await saveSessionCookies(of: usedClient, profileId: profile.id, reason: "profile activated")
            syncManager.restoreSyncState(profileId: profile.id)
            _ = try await triliumInstanceId(for: profile)
            await flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
            await runIncrementalSync(maxWaitSeconds: 30)
            startRealtimeIfPossible()
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError {
                revertProfileActivation(
                    previousClient: previousClient,
                    previousProfile: previousProfile,
                    previousAuthenticated: previousAuthenticated,
                    previousConnectionError: previousConnectionError,
                    previousLastRefreshed: previousLastRefreshed,
                    previousProtectedSession: previousProtectedSession
                )
                throw error
            }

            let canUseCacheOffline = !apiError.isAuthError
                && (apiError.isServerOutOfReach || !networkMonitor.isConnected)

            if canUseCacheOffline {
                self.client = newClient
                self.activeProfile = profile
                self.protectedSessionActive = false
                if networkMonitor.isConnected {
                    markServerUnreachable()
                } else {
                    resetServerReachability(profileId: profile.id)
                }
                syncManager.restoreSyncState(profileId: profile.id)
                await enterOfflineCacheMode(profile: profile)
                return
            }

            revertProfileActivation(
                previousClient: previousClient,
                previousProfile: previousProfile,
                previousAuthenticated: previousAuthenticated,
                previousConnectionError: previousConnectionError,
                previousLastRefreshed: previousLastRefreshed,
                previousProtectedSession: previousProtectedSession
            )
            throw error
        }
    }

    private func revertProfileActivation(
        previousClient: (any TriliumClientProtocol)?,
        previousProfile: ServerProfile?,
        previousAuthenticated: Bool,
        previousConnectionError: String?,
        previousLastRefreshed: Date?,
        previousProtectedSession: Bool
    ) {
        self.client = previousClient
        self.activeProfile = previousProfile
        self.isAuthenticated = previousAuthenticated
        self.connectionError = previousConnectionError
        self.lastRefreshed = previousLastRefreshed
        self.protectedSessionActive = previousProtectedSession
        if let p = previousProfile {
            syncManager.restoreSyncState(profileId: p.id)
        }
        startRealtimeIfPossible()
    }

    // MARK: - Sync connection (Trilium sync 42+)

    /// A two-factor sign-in's password, kept in memory until the next code fetches the sync secret (or Skip). The code
    /// the sign-in used can't be used again (Trilium takes each code once).
    struct PendingSyncConnection: Identifiable, Equatable {
        let profileId: String
        let password: String
        var id: String { profileId }
    }

    /// Asks for the next two-factor code right after such a sign-in (`FinishConnectingSheet`).
    var pendingSyncConnection: PendingSyncConnection?

    /// Whether the active server's sync secret is on this device (`SyncSecretStore`).
    private(set) var hasSyncDocumentSecret = false

    /// The active server opens its sync routes only to a sync session (Trilium sync 42+), and Trinote has no secret to
    /// make one: changes made elsewhere load only as notes are opened, until the user finishes connecting.
    var needsSyncConnection: Bool {
        guard isAuthenticated, TriliumServerCompatibility.usesSyncV42(serverAppInfo) else { return false }
        return !hasSyncDocumentSecret
    }

    // MARK: - Notifications (Trilium sync 42+)

    /// The server has Trilium's notification center and reminders.
    var supportsNotifications: Bool {
        isAuthenticated && TriliumServerCompatibility.usesSyncV42(serverAppInfo)
    }

    /// Whether to offer the bell and the Notifications tab: the server keeps notifications, or (offline, before the
    /// server has said which version it runs) a list from it was saved on this device.
    var showsNotificationEntryPoints: Bool {
        guard isAuthenticated else { return false }
        if serverAppInfo != nil { return supportsNotifications }
        return notificationCenter.hasSavedList
    }

    func setUpNotificationCenterIfNeeded() {
        guard !notificationCenterConfigured else { return }
        notificationCenterConfigured = true
        notificationCenter.configure(
            client: { [weak self] in self?.client },
            isOnline: { [weak self] in self?.isOnline ?? false }
        )
        notificationCenter.onRefreshed = { [weak self] in await self?.notificationListRefreshed() }
        notificationsChangedObserver = NotificationCenter.default.addObserver(
            forName: .trinoteNotificationsChanged, object: nil, queue: .main
        ) { [weak self] notification in
            let profileId = notification.userInfo?["profileId"] as? String
            Task { @MainActor in
                guard let self, profileId == self.activeProfile?.id, self.supportsNotifications else { return }
                self.notificationCenter.scheduleRefresh()
            }
        }
        remindersChangedObserver = NotificationCenter.default.addObserver(
            forName: .trinoteRemindersChanged, object: nil, queue: .main
        ) { [weak self] notification in
            let profileId = notification.userInfo?["profileId"] as? String
            Task { @MainActor in
                guard let self, profileId == self.activeProfile?.id, self.supportsNotifications else { return }
                self.scheduleReminderReschedule()
            }
        }
    }

    /// Sets the coming reminders up again two seconds after the last of several changes.
    private func scheduleReminderReschedule() {
        reminderRescheduleTask?.cancel()
        reminderRescheduleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.rescheduleReminders()
        }
    }

    /// After each read of the list: banners for new generations, reminder answers that waited, the coming reminders.
    private func notificationListRefreshed() async {
        guard supportsNotifications, let profileId = activeProfile?.id, let client else { return }
        let store = notificationCenter
        let options = NotificationOptions.cached(profileId: profileId)
        let noteInfo = NotificationNoteLookup.cached(profileId: profileId)
        let isSessionOpen = protectedSessionActive
        await ReminderBannerActions.flushQueued(profileId: profileId, items: store.items, client: client)
        await NotificationAlertCenter.shared.announce(
            items: store.items,
            isComplete: store.nextCursor == nil,
            profileId: profileId,
            discovery: isInBackground ? .background : .live,
            isSilent: store.isSilent,
            options: options,
            text: { item in
                let info = item.noteId.flatMap(noteInfo)
                return NotificationText.read(item, noteTitle: info?.title, isNoteProtected: info?.isProtected, isSessionOpen: isSessionOpen, scope: .banner)
            }
        )
        await ReminderScheduler.shared.reschedule(client: client, profileId: profileId, options: options, noteInfo: noteInfo)
    }

    /// Background App Refresh with the app's state alive (it was in the background, not ended).
    func refreshNotificationsInBackground() async {
        guard isAuthenticated, supportsNotifications else { return }
        await refreshNotificationOptions()
        await notificationCenter.refresh()
    }

    /// Sets the coming reminders up again now (Settings changed the zone, the switch, or banners were allowed).
    func rescheduleReminders() async {
        guard supportsNotifications, isOnline, let profileId = activeProfile?.id, let client else { return }
        await ReminderScheduler.shared.reschedule(
            client: client,
            profileId: profileId,
            options: NotificationOptions.cached(profileId: profileId),
            noteInfo: NotificationNoteLookup.cached(profileId: profileId),
            force: true
        )
    }

    /// Reads Trilium's notification options and keeps them for banners and reminders started in the background. An
    /// empty reminder time zone is filled with this device's once, as Trilium's web client does.
    @discardableResult
    func refreshNotificationOptions() async -> NotificationOptions? {
        guard supportsNotifications, isOnline, let client, let profileId = activeProfile?.id else { return nil }
        do {
            var options = NotificationOptions(values: try await client.getOptions().values)
            guard activeProfile?.id == profileId else { return nil }
            let filledKey = "notifications.zoneFilled.\(profileId)"
            if options.reminderTimeZone.isEmpty, !UserDefaults.standard.bool(forKey: filledKey) {
                let zone = TimeZone.current.identifier
                try await client.updateOptions([NotificationOptions.reminderTimeZoneName: zone])
                UserDefaults.standard.set(true, forKey: filledKey)
                options.reminderTimeZone = zone
            }
            options.save(profileId: profileId)
            return options
        } catch {
            Log.api.warning("Could not read the notification options: \(error)")
            return nil
        }
    }

    /// A banner tapped: its note (or link) opens and the generation is marked read, as a card tapped in the list.
    func openNotificationTarget(_ target: NotificationBannerTarget) {
        guard isAuthenticated, activeProfile?.id == target.profileId else { return }
        if target.opensList {
            pendingNotificationListOpen = true
            return
        }
        if let ref = target.ref {
            Task { await notificationCenter.markRead(refs: [ref]) }
        }
        if !target.isReminderCard, let link = target.link?.nilIfEmpty {
            if let noteId = NotificationSource.noteId(fromLink: link) {
                pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: ""))
            } else if let url = URL(string: link) {
                ExternalLink.open(url)
            }
            return
        }
        if let noteId = target.noteId?.nilIfEmpty {
            pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: ""))
        }
    }

    /// A banner tapped before the app could open anything.
    func deliverPendingNotificationOpen() {
        guard !isLoading, let target = NotificationAlertCenter.shared.takePendingOpen() else { return }
        openNotificationTarget(target)
    }

    /// Reads the notification list again (sign-in, return to the app, a sync that touched it).
    func refreshNotifications() async {
        setUpNotificationCenterIfNeeded()
        notificationCenter.activate(profileId: activeProfile?.id)
        guard supportsNotifications, let profileId = activeProfile?.id else { return }
        // Until a zone is known, reminders can't be set up: read the options (and fill the zone) first.
        if NotificationOptions.cached(profileId: profileId).reminderTimeZone.isEmpty {
            await refreshNotificationOptions()
        }
        await notificationCenter.refresh()
    }

    func refreshSyncSecretState() {
        observeSyncLoginRefusedIfNeeded()
        hasSyncDocumentSecret = activeProfile.map { SyncSecretStore.load(profileId: $0.id) != nil } ?? false
    }

    @ObservationIgnored private var syncLoginRefusedObserver: NSObjectProtocol?

    /// A sync login that a wrong secret failed (the server was set up again) drops the stored one, so Settings asks
    /// for the password again.
    private func observeSyncLoginRefusedIfNeeded() {
        guard syncLoginRefusedObserver == nil else { return }
        syncLoginRefusedObserver = NotificationCenter.default.addObserver(
            forName: .trinoteSyncLoginRefused, object: nil, queue: .main
        ) { [weak self] notification in
            let profileId = notification.userInfo?["profileId"] as? String
            let refusal = notification.userInfo?["refusal"] as? SyncLoginRefusal
            Task { @MainActor in
                guard let self, let profileId, refusal == .wrongDocumentSecret else { return }
                await self.forgetSyncSecret(profileId: profileId)
            }
        }
    }

    /// Fetches the sync secret with the Trilium password (and, with two-factor on, a code not used yet), keeps it, and
    /// pulls the changes made elsewhere.
    func finishSyncConnection(password: String, code: String?) async throws {
        guard let tc = client as? TriliumClient, let profile = activeProfile else { throw APIError.noToken }
        let secret = try await tc.fetchSyncSeed(password: password, totp: code)
        guard activeProfile?.id == profile.id else { return }
        await storeSyncSecret(secret, profileId: profile.id, client: tc)
        pendingSyncConnection = nil
        // Without a pull cursor yet (the first sync ran without one), a full sync takes one before its walk; pulling
        // from 0 instead would bring the server's whole history.
        if await syncManager.launchNeedsFullSync(profileId: profile.id) {
            Task { await self.runFullSync() }
        } else {
            Task { await self.runIncrementalSync(maxWaitSeconds: 0) }
        }
    }

    func skipPendingSyncConnection() {
        pendingSyncConnection = nil
    }

    private func storeSyncSecret(_ secret: SyncDocumentSecret, profileId: String, client: TriliumClient) async {
        SyncSecretStore.save(secret, profileId: profileId)
        await client.setSyncDocumentSecret(secret.documentSecret)
        if activeProfile?.id == profileId {
            hasSyncDocumentSecret = true
        }
        Log.auth.info("Sync secret stored for this server")
    }

    /// The stored secret no longer signs a sync login on this server (it was set up again): forget it, so Settings
    /// asks for the password again.
    func forgetSyncSecret(profileId: String) async {
        SyncSecretStore.remove(profileId: profileId)
        if activeProfile?.id == profileId {
            hasSyncDocumentSecret = false
            if let tc = client as? TriliumClient {
                await tc.setSyncDocumentSecret(nil)
            }
        }
    }

    /// Right after a password sign-in without two-factor: fetches the sync secret with the same password. Failing
    /// leaves Finish Connecting in Settings.
    private func fetchSyncSecretAfterSignIn(password: String, profileId: String) async {
        guard let tc = client as? TriliumClient, activeProfile?.id == profileId else { return }
        do {
            let secret = try await tc.fetchSyncSeed(password: password, totp: nil)
            guard activeProfile?.id == profileId else { return }
            await storeSyncSecret(secret, profileId: profileId, client: tc)
        } catch APIError.totpRequired {
            if SyncSecretStore.load(profileId: profileId) == nil {
                pendingSyncConnection = PendingSyncConnection(profileId: profileId, password: password)
            }
        } catch {
            Log.auth.warning("Couldn't fetch the sync secret after sign-in: \(error)")
        }
    }

    /// Client from a password login that stopped at `totpRequired`; reused on the TOTP step.
    private var pendingPasswordLoginClient: TriliumClient?

    func loginWithPassword(
        _ password: String,
        rememberMe: Bool,
        totpToken: String? = nil,
        profile: ServerProfile,
        cloudflareAccessCredentials: CloudflareAccessCredentials? = nil,
        isContinuingPendingLogin: Bool = false
    ) async throws {
        guard let url = profile.url else { throw APIError.invalidURL }

        let newClient: TriliumClient
        if isContinuingPendingLogin, let pending = pendingPasswordLoginClient {
            newClient = pending
        } else {
            pendingPasswordLoginClient = nil
            newClient = await makeTriliumClient(
                baseURL: url,
                profileId: profile.id,
                persistedCookieData: nil,
                pendingCloudflareAccessCredentials: cloudflareAccessCredentials
            )
        }

        do {
            try await newClient.login(password: password, rememberMe: rememberMe, totpToken: totpToken)
        } catch APIError.totpRequired {
            pendingPasswordLoginClient = newClient
            throw APIError.totpRequired
        } catch {
            pendingPasswordLoginClient = nil
            throw error
        }

        pendingPasswordLoginClient = nil
        // Only now: a sign-in that fails (the server down, a wrong password) leaves the stored one to use again.
        try await keychain.clearServerAuthArtifacts(forServer: profile.id)
        // Trilium sync 42+ needs the document secret for its sync routes, which only the password gives out. Without
        // two-factor the same password fetches it; with it, the code just used can't, so the next one is asked for
        // (unless a secret is already kept).
        let needsSyncSecret = TriliumServerCompatibility.usesSyncV42(await newClient.lastFetchedAppInfo)
        let fetchesSyncSecret = needsSyncSecret && totpToken == nil
        try await finalizeSuccessfulLogin(
            profile: profile,
            client: newClient,
            cloudflareAccessCredentials: cloudflareAccessCredentials,
            authMethod: .password,
            syncSecretPassword: fetchesSyncSecret ? password : nil
        )
        if needsSyncSecret, totpToken != nil, SyncSecretStore.load(profileId: profile.id) == nil {
            pendingSyncConnection = PendingSyncConnection(profileId: profile.id, password: password)
        }
    }

    func clearPendingPasswordLogin() {
        pendingPasswordLoginClient = nil
    }

    func loginWithImportedSession(
        cookieData: Data,
        profile: ServerProfile,
        cloudflareAccessCredentials: CloudflareAccessCredentials?,
        authMethod: ServerAuthMethod
    ) async throws {
        guard let url = profile.url else { throw APIError.invalidURL }

        let newClient = await makeTriliumClient(
            baseURL: url,
            profileId: profile.id,
            persistedCookieData: cookieData,
            pendingCloudflareAccessCredentials: cloudflareAccessCredentials,
            skipBootstrapWithoutOIDCSession: true
        )
        try await restoreSessionWithTimeout(client: newClient, seconds: 12)
        // Only once the new session works, as for a password sign-in.
        try await keychain.clearServerAuthArtifacts(forServer: profile.id)

        try await finalizeSuccessfulLogin(
            profile: profile,
            client: newClient,
            cloudflareAccessCredentials: cloudflareAccessCredentials,
            authMethod: authMethod
        )
    }

    private func finalizeSuccessfulLogin(
        profile: ServerProfile,
        client newClient: TriliumClient,
        cloudflareAccessCredentials: CloudflareAccessCredentials?,
        authMethod: ServerAuthMethod,
        syncSecretPassword: String? = nil
    ) async throws {
        try await activateLoggedInSession(
            profile: profile,
            client: newClient,
            cloudflareAccessCredentials: cloudflareAccessCredentials,
            authMethod: authMethod
        )
        finishLoginInBackground(profileId: profile.id, syncSecretPassword: syncSecretPassword)
    }

    /// Persists session cookies and switches the active profile — fast path so login UI can dismiss immediately.
    private func activateLoggedInSession(
        profile: ServerProfile,
        client newClient: TriliumClient,
        cloudflareAccessCredentials: CloudflareAccessCredentials?,
        authMethod: ServerAuthMethod
    ) async throws {
        if activeProfile?.id != profile.id {
            NotificationCenter.default.post(name: .trinoteWillSwitchServerProfile, object: nil)
            tabNavigationResetGeneration += 1
            serverAppInfo = nil
            aiConfig = nil
            await Task.yield()
        }

        await saveSessionCookies(of: newClient, profileId: profile.id, reason: "login")
        _ = try await triliumInstanceId(for: profile)

        profile.authMethod = authMethod
        try persistence.saveProfile(profile)
        if let cloudflareAccessCredentials {
            try await keychain.saveCloudflareAccessCredentials(cloudflareAccessCredentials, forServer: profile.id)
        }

        self.client = newClient
        self.activeProfile = profile
        self.protectedSessionActive = false
        // The sign-in just went through, so the server is answering.
        markServerReachable()
        self.isAuthenticated = true
        self.connectionError = nil
        self.lastRefreshed = .now
        self.serverAppInfo = await newClient.lastFetchedAppInfo
        rememberServerVersion()
        try persistence.setActiveProfile(profile)
        Log.auth.info("Logged in to \(profile.name) (session, \(authMethod.rawValue))")
        syncManager.restoreSyncState(profileId: profile.id)
    }

    /// Flush queues, incremental sync, and WebSocket — same work as launch, without blocking login UI.
    private func finishLoginInBackground(profileId: String, syncSecretPassword: String? = nil) {
        Task { @MainActor in
            guard self.activeProfile?.id == profileId, self.isAuthenticated else { return }
            if let syncSecretPassword {
                // Before the first pull, which needs it.
                await self.fetchSyncSecretAfterSignIn(password: syncSecretPassword, profileId: profileId)
            }
            await self.flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
            guard self.activeProfile?.id == profileId else { return }
            await self.runIncrementalSync(maxWaitSeconds: 30)
            guard self.activeProfile?.id == profileId else { return }
            self.startRealtimeIfPossible()
            await self.refreshNotifications()
        }
    }

    func logout() async {
        if let profileId = activeProfile?.id {
            SyncSecretStore.remove(profileId: profileId)
            hasSyncDocumentSecret = false
        }
        pendingSyncConnection = nil
        await clearLocalSessionState(notifyServer: true)
        Log.auth.info("Logged out")
    }

    /// Tears down the in-app session and clears local auth artifacts. Optionally notifies the server (explicit logout only).
    private func clearLocalSessionState(notifyServer: Bool) async {
        syncManager.cancel()
        realtime?.invalidate()
        realtime = nil
        protectedSessionActive = false

        if notifyServer, let client {
            if let tc = client as? TriliumClient {
                try? await tc.exitProtectedSession()
            }
            try? await client.logout()
        }

        if let profile = activeProfile {
            // Signed out: no more reminders or background reads for this server.
            await ReminderScheduler.shared.removeScheduled(profileId: profile.id, keeping: [])
            NotificationBackgroundRefresh.cancel()
            try? await keychain.clearServerAuthArtifacts(forServer: profile.id)
            try? persistence.deleteSyncStatus(domain: "fullSync", serverProfileId: profile.id)
            // Refresh in-memory sync state after removing the persisted full-sync marker.
            syncManager.restoreSyncState(profileId: profile.id)
        }

        client = nil
        // A sync awaited elsewhere can finish during the awaits above and start a connection; without a client, none
        // can start after this one goes.
        realtime?.invalidate()
        realtime = nil
        isAuthenticated = false
        connectionError = nil
        lastRefreshed = nil
        serverAppInfo = nil
        aiConfig = nil
        // Signed out, nothing is checked; the next sign-in or server starts from its own answer.
        stopServerRetryLoop()
        serverReachable = true
    }

    func signOutAndRemoveProfile(_ profile: ServerProfile) async {
        let wasActive = profile.id == activeProfile?.id
        if wasActive {
            await clearLocalSessionState(notifyServer: false)
            activeProfile = nil
        } else {
            try? await keychain.clearServerAuthArtifacts(forServer: profile.id)
        }
        try? await keychain.deleteCloudflareAccessCredentials(forServer: profile.id)
        SyncSecretStore.remove(profileId: profile.id)
        NotificationCenterStore.forget(profileId: profile.id)
        NotificationOptions.forget(profileId: profile.id)
        ReminderScheduler.forget(profileId: profile.id)
        ReminderAnswerQueue.removeAll(profileId: profile.id)
        await NotificationAlertCenter.shared.forget(profileId: profile.id)
        UserDefaults.standard.removeObject(forKey: "notifications.zoneFilled.\(profile.id)")
        OfflineCacheSettings.remove(profileId: profile.id)
        ServerReachabilityMemory.forget(profileId: profile.id)
        ServerVersionMemory.forget(profileId: profile.id)
        HoistedNoteStore.remove(profileId: profile.id)
        OpenInEditorChoices.shared.forget(profileId: profile.id)
        ProtectedSessionTimeout.forgetServerValue(profileId: profile.id)
        TaskStateStore.forget(profileId: profile.id)
        CodeDisplaySettings.options.forget(profileId: profile.id)
        HandwritingOptions.cache.forget(profileId: profile.id)
        PluginNotes.kinds.forget(profileId: profile.id)
        IconPackStore.forget(profileId: profile.id)
        NoteWidgetPublisher.shared.forget(profileId: profile.id)
        do {
            try persistence.clearCache(for: profile.id)
            try persistence.deleteProfile(profile)
        } catch {
            Log.auth.error("Failed to remove profile: \(error)")
        }
        if wasActive {
            let remaining = (try? persistence.fetchServerProfiles()) ?? []
            let next = remaining.sorted {
                ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast)
            }.first
            if let next {
                do {
                    try await activateProfile(next)
                } catch {
                    Log.auth.warning("Could not activate next instance after sign-out: \(error)")
                }
            }
        }
    }

    /// Called when the app becomes active: on a return from the background, but also at launch and after Control
    /// Center, a Face ID prompt or a system alert covered it. Only a return from the background checks the server and
    /// syncs; otherwise live updates never stopped, and launch checks by itself (`checkSessionAfterLaunch`).
    func onForegroundResume() async {
        let wasInBackground = isInBackground || startedInBackground
        syncManager.endBackgroundTimeExtension()
        shareImport.checkForPendingPayload()
        await enforceProtectedSessionTimeoutIfNeeded()
        isInBackground = false
        startedInBackground = false
        deliverPendingNotificationOpen()
        guard wasInBackground else { return }
        // The phone may have joined or left the home Wi-Fi meanwhile (issue #6).
        forgetInternalAddressFailure()
        // Checks the session; an answer is followed by the queued uploads, a quick sync and live updates.
        await checkServerAndCatchUp(alwaysCatchUp: true)
        // Stopped while in the background: keep asking if the server is still out of reach.
        startServerRetryLoopIfNeeded()
    }

    /// The server said sessions are ending; only a refused request shows that this one did.
    private func confirmSessionAfterRevocationNotice() async {
        guard isAuthenticated, let client else { return }
        do {
            try await client.restoreSession()
        } catch {
            let apiError = APIError.from(error)
            if apiError.isAuthError {
                connectionError = apiError.localizedDescription
                sessionEndedByServer = true
            }
        }
    }

    /// Goes to the sign-in screen as a failed session restore at launch does: the server and any unsent changes stay.
    func signInAgainAfterSessionEnded() {
        sessionEndedByServer = false
        realtime?.invalidate()
        realtime = nil
        isAuthenticated = false
    }

    /// Handles `trinote://` URLs opened by the Share Extension, Safari SSO handoff or a note widget.
    func handleIncomingURL(_ url: URL) {
        if SSOHandoffInbox.deliver(url) { return }
        // A note widget, tapped (issue #49).
        if let target = NoteWidgetURL.parse(url) {
            ExternalOpenInbox.post(.note(profileId: target.profileId, noteId: target.noteId, title: ""))
            Task { @MainActor in await self.handleExternalOpenRequests() }
            return
        }
        if url.scheme?.lowercased() == TriliumAppLink.scheme {
            if let link = TriliumAppLink(url) { openAppLink(link) }
            return
        }
        shareImport.handleOpenURL(url)
    }

    // MARK: - Offline flush helpers

    private func persistNoteResponseToCache(_ response: NoteResponse, profileId: String) {
        try? persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: cacheExclusion)
        for attr in response.attributes {
            try? persistence.cacheAttributeBatchIfAllowed(
                from: attr,
                parentNoteIds: response.parentNoteIds,
                serverProfileId: profileId,
                policy: cacheExclusion
            )
        }
        try? persistence.commitBatch()
    }

    /// After `createNote` with `templateNoteId`, the server clones the template but the new note often lacks Trilium journal labels `#calendarRoot` and `#sorted`. Those remain in `parsedAttrs` from `NoteType.calendar.creationInitialAttributes`; apply them here so desktop and search treat the note as a calendar root.
    private static func applyCalendarJournalLabelsAfterTemplateCreateIfNeeded(
        client: any TriliumClientProtocol,
        noteId: String,
        parsedAttrs: [[String: Any]]
    ) async {
        let journalLabelNames: Set<String> = ["calendarRoot", "sorted"]
        for attr in parsedAttrs {
            guard (attr["type"] as? String) == "label",
                  let name = attr["name"] as? String,
                  journalLabelNames.contains(name)
            else { continue }
            let value: String
            if let s = attr["value"] as? String {
                value = s
            } else if let n = attr["value"] as? NSNumber {
                value = n.stringValue
            } else {
                value = ""
            }
            let inheritable = (attr["isInheritable"] as? Bool) ?? false
            do {
                try await client.createAttribute(CreateAttributeRequest(
                    noteId: noteId,
                    type: "label",
                    name: name,
                    value: value,
                    isInheritable: inheritable ? true : nil,
                    position: nil
                ))
            } catch {
                Log.sync.warning(
                    "createAttribute failed for journal label \(name) on \(noteId) after template create: \(error)"
                )
            }
        }
    }

    /// Resolves a human-readable template title to a concrete note ID.
    /// Uses fast search first, then falls back to scanning `_templates` children directly.
    /// This handles title variants across Trilium versions (e.g. "Geo Map", "GeoMap", "Geo Map (beta)").
    private static func resolveTemplateTitle(client: any TriliumClientProtocol, title: String) async -> String? {
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = normalizeTemplateTitle(raw)

        // A note id: a built-in `_template_*` (stable across locales, so preferred over title search) or a template
        // picked by id, such as a board's card template. A title that isn't an id just misses and falls through.
        if raw.range(of: #"^[A-Za-z0-9_]{4,128}$"#, options: .regularExpression) != nil,
           let note = try? await client.getNote(raw),
           !note.isDeleted {
            return note.noteId
        }
        if normalized == "kanbanboard" || normalized == "kanban" || normalized == "board",
           let note = try? await client.getNote("_template_board"),
           !note.isDeleted {
            return note.noteId
        }
        if normalized == "presentation",
           let note = try? await client.getNote("_template_presentation"),
           !note.isDeleted {
            return note.noteId
        }

        var titlesToTry: [String] = [raw]
        var preferredType: String?
        if normalized == "geomap" {
            titlesToTry = ["Geo Map", "GeoMap", "Geo Map (beta)"]
            preferredType = "geoMap"
        } else if normalized == "calendar" {
            titlesToTry = ["Calendar"]
        } else if normalized == "kanbanboard" || normalized == "kanban" || normalized == "board" {
            titlesToTry = ["Kanban Board", "Board", "Kanban"]
        } else if normalized == "presentation" {
            titlesToTry = ["Presentation"]
        }

        // 1) Fast search by title (cheap and usually enough).
        for t in titlesToTry {
            if let id = await resolveTemplateRelationTargetNoteId(client: client, title: t) {
                return id
            }
        }

        // 2) Fallback: desktop's own endpoint (`/api/search-templates`) + note fetch.
        if let id = await resolveTemplateFromSearchTemplates(client: client, preferredTitles: titlesToTry, preferredType: preferredType) {
            return id
        }

        // 3) Fallback: inspect `_templates` children directly and match by title/type.
        if let id = await resolveTemplateFromTemplatesRoot(
            client: client,
            preferredTitles: titlesToTry,
            preferredType: preferredType
        ) {
            return id
        }

        return nil
    }

    private static func resolveTemplateFromSearchTemplates(
        client: any TriliumClientProtocol,
        preferredTitles: [String],
        preferredType: String?
    ) async -> String? {
        guard let tc = client as? TriliumClient,
              let ids = try? await tc.searchTemplateNoteIds(),
              !ids.isEmpty
        else {
            return nil
        }

        var candidates: [NoteResponse] = []
        for id in ids {
            if let note = try? await client.getNote(id), !note.isDeleted {
                candidates.append(note)
            }
        }
        guard !candidates.isEmpty else { return nil }

        for wanted in preferredTitles {
            if let match = candidates.first(where: { $0.title.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match.noteId
            }
        }

        let normalizedWanted = Set(preferredTitles.map(normalizeTemplateTitle))
        if let match = candidates.first(where: { normalizedWanted.contains(normalizeTemplateTitle($0.title)) }) {
            return match.noteId
        }

        if let preferredType, let match = candidates.first(where: { $0.type == preferredType }) {
            return match.noteId
        }
        return nil
    }

    private static func resolveTemplateFromTemplatesRoot(
        client: any TriliumClientProtocol,
        preferredTitles: [String],
        preferredType: String?
    ) async -> String? {
        guard let templatesRoot = try? await client.getNote("_templates") else {
            return nil
        }
        var children: [NoteResponse] = []
        for childId in templatesRoot.childNoteIds {
            if let child = try? await client.getNote(childId), !child.isDeleted {
                children.append(child)
            }
        }
        guard !children.isEmpty else { return nil }

        // Exact case-insensitive title match first.
        for wanted in preferredTitles {
            if let match = children.first(where: { $0.title.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match.noteId
            }
        }

        // Normalized title match (ignores spaces/punctuation/case).
        let normalizedWanted = Set(preferredTitles.map(normalizeTemplateTitle))
        if let match = children.first(where: { normalizedWanted.contains(normalizeTemplateTitle($0.title)) }) {
            return match.noteId
        }

        // Last resort for geo map variants: pick first `_templates` child with matching note type.
        if let preferredType, let match = children.first(where: { $0.type == preferredType }) {
            return match.noteId
        }
        return nil
    }

    private static func normalizeTemplateTitle(_ title: String) -> String {
        let lower = title.lowercased()
        let filtered = lower.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        return String(String.UnicodeScalarView(filtered))
    }

    /// Trilium relation `template` values are note ids; resolve from the built-in template title when possible.
    /// `note.title` is the note's own title (`#title` would be a label named "title"), and `#template` keeps an
    /// ordinary note that shares the title — e.g. a journal root called "Calendar" — from being picked.
    private static func resolveTemplateRelationTargetNoteId(client: any TriliumClientProtocol, title: String) async -> String? {
        let q = templateTitleSearchQuery(title: title)
        do {
            let resp = try await client.searchNotes(
                query: q,
                fastSearch: true,
                includeArchived: false,
                ancestorNoteId: nil,
                orderBy: nil,
                orderDirection: nil,
                limit: 30
            )
            // Require an exact (case-insensitive) title match — never fall back to an arbitrary hit
            // (that previously could resolve "Presentation" to the wrong built-in template).
            return resp.results.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame })?.noteId
        } catch {
            return nil
        }
    }

    /// Multi-word titles must be quoted in search (e.g. `#template note.title = "Geo Map"`).
    nonisolated static func templateTitleSearchQuery(title: String) -> String {
        let escaped = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "#template note.title = \"\(escaped)\""
    }
}

/// Resumes one waiter when the first of several tasks finishes.
@MainActor
private final class FirstToFinish {
    private var finished = false
    private var waiter: CheckedContinuation<Void, Never>?

    func finish() {
        guard !finished else { return }
        finished = true
        waiter?.resume()
        waiter = nil
    }

    func wait() async {
        guard !finished else { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
