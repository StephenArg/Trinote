import XCTest
@testable import Trinote

/// Whether the server answers, apart from whether the phone has a network (`AppState.serverReachable`): a session
/// check that finds no working Trilium turns `isOnline` off so the app works from its cache, an answer turns it back
/// on and sends what was queued, and a launch stays signed in whatever its check finds.
/// Uses the app's shared store under a server id of its own, cleared after each test.
@MainActor
final class ServerReachabilityTests: XCTestCase {
    private let profileId = "server-reachability-test-server"
    private var appState: AppState!
    private var client: MockTriliumClient!
    private var retryDelays: [TimeInterval] = []

    override func setUp() async throws {
        try await super.setUp()
        // `AppState` reads the app's shared store, which the test host creates at launch.
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        ServerReachabilityMemory.forget(profileId: profileId)
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        let client = MockTriliumClient()
        appState.client = client
        appState.isAuthenticated = true
        self.appState = appState
        self.client = client
        NetworkMonitor.shared.isConnected = true
        // The retry loop stays out of the way: each test asks for its own checks.
        retryDelays = AppState.serverRetryDelays
        AppState.serverRetryDelays = [600]
    }

    override func tearDown() async throws {
        NetworkMonitor.shared.resync()
        AppState.serverRetryDelays = retryDelays
        ServerReachabilityMemory.forget(profileId: profileId)
        if PersistenceManager.isInitialized {
            try? PersistenceManager.shared.clearCache(for: profileId)
        }
        appState = nil
        client = nil
        try await super.tearDown()
    }

    private func queueBody(_ noteId: String) throws {
        try PersistenceManager.shared.upsertPendingNoteBodyUpload(
            noteId: noteId,
            body: Data("<p>edited</p>".utf8),
            mime: "text/html",
            serverProfileId: profileId
        )
    }

    private func queuedNoteIds() -> [String] {
        ((try? PersistenceManager.shared.fetchPendingNoteBodyUploads(serverProfileId: profileId)) ?? []).map(\.noteId)
    }

    private func waitUntil(_ seconds: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: - Going out of reach

    func testACheckThatCannotConnectTurnsOnlineOffWithTheNetworkStillUp() async throws {
        XCTAssertTrue(appState.isOnline)
        await client.setAppInfoResult(.failure(APIError.timeout))

        let answered = await appState.checkServerAndCatchUp()

        XCTAssertFalse(answered)
        XCTAssertTrue(appState.hasNetwork, "the phone is still on a network")
        XCTAssertFalse(appState.serverReachable)
        XCTAssertFalse(appState.isOnline)
        XCTAssertNotNil(appState.connectionError)
        XCTAssertTrue(ServerReachabilityMemory.wasUnreachable(profileId: profileId), "the next launch starts from the cache")
    }

    func testARefusedSessionIsStillAnAnswer() async throws {
        await client.setAppInfoResult(.failure(APIError.timeout))
        await appState.checkServerAndCatchUp()
        XCTAssertFalse(appState.serverReachable)

        await client.setAppInfoResult(.failure(APIError.unauthorized))
        let answered = await appState.checkServerAndCatchUp()
        XCTAssertFalse(answered)
        XCTAssertTrue(appState.serverReachable, "the server answered, if only to refuse")
        XCTAssertTrue(appState.sessionEndedByServer)
        XCTAssertTrue(appState.isAuthenticated)
    }

    func testAProxyAnsweringForAServerThatIsDownIsOutOfReach() async throws {
        await client.setAppInfoResult(.failure(APIError.serverError(statusCode: 502, message: nil)))
        await appState.checkServerAndCatchUp()
        XCTAssertFalse(appState.isOnline, "a 502 comes from the proxy, not Trilium")
        XCTAssertTrue(ServerReachabilityMemory.wasUnreachable(profileId: profileId))
        XCTAssertFalse(appState.sessionEndedByServer)
    }

    func testAnythingButAWorkingTriliumIsOutOfReach() async throws {
        for failure in [APIError.unknown("TLS handshake failed"), .notFound("/api/app-info"), .serverError(statusCode: 500, message: nil)] {
            await client.setAppInfoResult(.success(AppInfoResponse(
                appVersion: "0.107.0", dbVersion: 227, syncVersion: 32, buildDate: "2026-11-08", buildRevision: "abc",
                dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
            )))
            await appState.checkServerAndCatchUp()
            XCTAssertTrue(appState.serverReachable)

            await client.setAppInfoResult(.failure(failure))
            await appState.checkServerAndCatchUp()
            XCTAssertFalse(appState.serverReachable, "\(failure)")
        }
    }

    func testSessionRefreshRecordsTheSameThing() async throws {
        await client.setAppInfoResult(.failure(APIError.connectionRefused))
        let refreshed = await appState.refreshTriliumSession()
        XCTAssertFalse(refreshed)
        XCTAssertFalse(appState.isOnline)

        await client.setAppInfoResult(.success(AppInfoResponse(
            appVersion: "0.107.0", dbVersion: 227, syncVersion: 32, buildDate: "2026-11-08", buildRevision: "abc",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )))
        let refreshedAgain = await appState.refreshTriliumSession()
        XCTAssertTrue(refreshedAgain, "pull-to-refresh asks even while the server is marked out of reach")
        XCTAssertTrue(appState.isOnline)
    }

    // MARK: - While out of reach

    func testWhileOutOfReachUploadsAndSyncSendNothing() async throws {
        await client.setAppInfoResult(.failure(APIError.timeout))
        await appState.checkServerAndCatchUp()
        try queueBody("kept")

        await appState.flushPendingLocalChangesIfPossible(assumeSessionIsReady: true)
        await appState.runIncrementalSync(maxWaitSeconds: 0)

        let uploaded = await client.updateNoteContentCalls.map(\.0)
        XCTAssertEqual(uploaded, [])
        XCTAssertEqual(queuedNoteIds(), ["kept"], "it waits on the device")
        let pulls = await client.syncPullCursors
        XCTAssertEqual(pulls, [])
    }

    // MARK: - Coming back

    func testAnAnswerTurnsOnlineBackOnAndSendsWhatWasQueued() async throws {
        await client.setAppInfoResult(.failure(APIError.timeout))
        await appState.checkServerAndCatchUp()
        try queueBody("kept")

        await client.setAppInfoResult(.success(AppInfoResponse(
            appVersion: "0.107.0", dbVersion: 227, syncVersion: 32, buildDate: "2026-11-08", buildRevision: "abc",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )))
        let answered = await appState.checkServerAndCatchUp()

        XCTAssertTrue(answered)
        XCTAssertTrue(appState.isOnline)
        XCTAssertNil(appState.connectionError)
        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: profileId))
        let uploaded = await client.updateNoteContentCalls.map(\.0)
        XCTAssertEqual(uploaded, ["kept"], "the change made while out of reach goes up")
        XCTAssertEqual(queuedNoteIds(), [])
    }

    func testACheckWhileTheServerWasReachableDoesNotRunTheCatchUp() async throws {
        try queueBody("kept")

        let answered = await appState.checkServerAndCatchUp()

        XCTAssertTrue(answered)
        let uploaded = await client.updateNoteContentCalls.map(\.0)
        XCTAssertEqual(uploaded, [], "a network change with the server still there only asks")
        XCTAssertEqual(queuedNoteIds(), ["kept"])
    }

    // MARK: - Leaving and coming back

    func testBecomingActiveWithoutHavingLeftAsksNothing() async throws {
        await appState.onForegroundResume()

        let askedWithoutLeaving = await client.restoreSessionCalls
        XCTAssertEqual(askedWithoutLeaving, 0, "Control Center, a Face ID prompt or a system alert")

        await appState.onBackground()
        await appState.onForegroundResume()

        let askedAfterLeaving = await client.restoreSessionCalls
        XCTAssertEqual(askedAfterLeaving, 1)
        await appState.onForegroundResume()
        let askedAgain = await client.restoreSessionCalls
        XCTAssertEqual(askedAgain, 1, "one return, one check")
    }

    func testOpeningTrinoteAfterIOSStartedItInTheBackgroundCatchesUp() async throws {
        // For a widget's tick or a background refresh: launch ran, but the app never entered the background.
        appState.launchedInBackground()
        try queueBody("kept")

        await appState.onForegroundResume()

        let asked = await client.restoreSessionCalls
        XCTAssertEqual(asked, 1)
        let uploaded = await client.updateNoteContentCalls.map(\.0)
        XCTAssertEqual(uploaded, ["kept"])
        await appState.onForegroundResume()
        let askedAgain = await client.restoreSessionCalls
        XCTAssertEqual(askedAgain, 1, "only the first opening")
    }

    func testLiveUpdatesWaitForTrinoteToBeOpenedAfterABackgroundStart() async throws {
        // Nothing listens on the discard port, so nothing leaves this machine.
        appState.client = TriliumClient(baseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:9")))
        appState.launchedInBackground()
        appState.startRealtimeIfPossible()
        XCTAssertFalse(appState.hasLiveUpdatesConnection)

        NetworkMonitor.shared.isConnected = false
        await appState.onForegroundResume()
        appState.startRealtimeIfPossible()
        XCTAssertTrue(appState.hasLiveUpdatesConnection)
    }

    func testAReturnWhileACheckRunsStillCatchesUp() async throws {
        await appState.onBackground()
        await client.setRestoreSessionDelaySeconds(0.3)
        let appState = try XCTUnwrap(self.appState)
        let running = Task { await appState.checkServerAndCatchUp() }
        try await Task.sleep(nanoseconds: 100_000_000)
        try queueBody("kept")

        await appState.onForegroundResume()
        _ = await running.value

        let uploaded = await client.updateNoteContentCalls.map(\.0)
        XCTAssertEqual(uploaded, ["kept"], "the check already running catches up for the return")
        let asked = await client.restoreSessionCalls
        XCTAssertEqual(asked, 1)
    }

    func testLiveUpdatesCloseInTheBackgroundAndDontOpenThere() async throws {
        // Nothing listens on the discard port, so nothing leaves this machine.
        appState.client = TriliumClient(baseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:9")))
        appState.startRealtimeIfPossible()
        XCTAssertTrue(appState.hasLiveUpdatesConnection)

        await appState.onBackground()
        XCTAssertFalse(appState.hasLiveUpdatesConnection)

        appState.startRealtimeIfPossible()
        XCTAssertFalse(appState.hasLiveUpdatesConnection, "a sync that ends in the background")
    }

    // MARK: - Asking

    func testASecondCheckWhileOneRunsAsksTheServerOnce() async throws {
        await client.setRestoreSessionDelaySeconds(0.3)

        async let first = appState.checkServerAndCatchUp()
        async let second = appState.checkServerAndCatchUp()
        _ = await (first, second)

        let asked = await client.restoreSessionCalls
        XCTAssertEqual(asked, 1)
    }

    func testARequestThatCouldNotConnectStartsACheck() async throws {
        await client.setAppInfoResult(.failure(APIError.timeout))

        appState.serverRequestFailed(APIError.notFound("note"))
        try await Task.sleep(nanoseconds: 100_000_000)
        let askedAfterAnAnswer = await client.restoreSessionCalls
        XCTAssertEqual(askedAfterAnAnswer, 0, "the server answered that request")

        appState.serverRequestFailed(URLError(.timedOut))
        await waitUntil { !self.appState.serverReachable }
        XCTAssertFalse(appState.isOnline)
    }

    func testWithoutANetworkNothingIsAsked() async throws {
        NetworkMonitor.shared.isConnected = false

        let answered = await appState.checkServerAndCatchUp()

        XCTAssertFalse(answered)
        XCTAssertFalse(appState.isOnline)
        XCTAssertTrue(appState.serverReachable, "no network says nothing about the server")
        let asked = await client.restoreSessionCalls
        XCTAssertEqual(asked, 0)
    }

    // MARK: - Launch

    /// The launch's own check, with the cached notes already showing (`quickActivateProfileForLaunch` has set
    /// `isAuthenticated`).
    private func launchCheck(_ result: Result<AppInfoResponse, Error>) async throws {
        await client.setAppInfoResult(result)
        let profile = try XCTUnwrap(appState.activeProfile)
        // Working from the cache makes this test's server the active one in the app's own store and gives it a sync
        // id in the Keychain: both are put back, so the simulator's app still opens on its own server.
        let storedProfiles = try PersistenceManager.shared.fetchServerProfiles()
        let activeIds = Set(storedProfiles.filter(\.isActive).map(\.id))
        let lastConnected = Dictionary(storedProfiles.map { ($0.id, $0.lastConnected) }, uniquingKeysWith: { first, _ in first })
        await appState.checkSessionAfterLaunch(profile: profile)
        for stored in storedProfiles {
            stored.isActive = activeIds.contains(stored.id)
            stored.lastConnected = lastConnected[stored.id] ?? nil
        }
        try? PersistenceManager.shared.context.save()
        try? await KeychainManager.shared.clearServerAuthArtifacts(forServer: profileId)
    }

    func testALaunchWithTheServerDownOrOutOfReachStaysSignedIn() async throws {
        let failures: [APIError] = [
            .serverError(statusCode: 502, message: nil),
            .serverError(statusCode: 530, message: nil),
            .timeout,
            .connectionRefused,
            .certificateError,
            .unknown("An SSL error has occurred"),
            .notFound("/api/app-info"),
            .decodingFailed("HTML")
        ]
        for failure in failures {
            ServerReachabilityMemory.forget(profileId: profileId)
            appState.markServerReachable()
            appState.connectionError = nil

            try await launchCheck(.failure(failure))

            XCTAssertTrue(appState.isAuthenticated, "signed out by \(failure)")
            XCTAssertFalse(appState.serverReachable, "\(failure)")
            XCTAssertFalse(appState.isOnline)
            XCTAssertNotNil(appState.connectionError)
            XCTAssertFalse(appState.sessionEndedByServer, "\(failure)")
            XCTAssertTrue(ServerReachabilityMemory.wasUnreachable(profileId: profileId), "the next launch starts from the cache")
        }
    }

    func testALaunchWhoseSessionWasRefusedKeepsTheCachedNotesAndAsks() async throws {
        try await launchCheck(.failure(APIError.unauthorized))

        XCTAssertTrue(appState.isAuthenticated, "only signing out leaves the notes")
        XCTAssertTrue(appState.sessionEndedByServer, "the Signed Out alert offers to sign in again")
        XCTAssertTrue(appState.serverReachable)
        XCTAssertNotNil(appState.connectionError)
    }

    func testALaunchWhoseServerAnswersIsOnline() async throws {
        ServerReachabilityMemory.remember(unreachable: true, profileId: profileId)
        appState.markServerUnreachable()

        try await launchCheck(.success(AppInfoResponse(
            appVersion: "0.107.0", dbVersion: 227, syncVersion: 32, buildDate: "2026-11-08", buildRevision: "abc",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )))

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertTrue(appState.isOnline)
        XCTAssertNil(appState.connectionError)
        XCTAssertFalse(appState.sessionEndedByServer)
        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: profileId))
    }

    /// A launch up to its session check: a new `AppState` signed in with the stored login.
    private func startLaunch() async {
        let appState = AppState()
        let client = MockTriliumClient()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.invalid")
        appState.client = client
        appState.showCachedNotesBeforeSessionCheck(profileId: profileId)
        self.appState = appState
        self.client = client
        // What `isAuthenticated` starts gets its turn before the check.
        try? await Task.sleep(nanoseconds: 200_000_000)
        // `setUp`'s sign-in has read the icon packs into the shared store by now: a recent read would be skipped.
        IconPackStore.forget(profileId: profileId)
    }

    /// How often the server was asked for its task states, options and icon packs.
    private func settingsReads() async -> [Int] {
        let taskStates = await client.batchTreeLoadCalls.filter { $0 == [TaskStateCatalog.containerNoteId] }.count
        return [taskStates, await client.getOptionsCallCount, await client.iconPackBootstrapCalls]
    }

    func testALaunchReadsTheServersSettingsOnceAfterItsSessionCheck() async throws {
        defer { TaskStateStore.forget(profileId: profileId); IconPackStore.forget(profileId: profileId) }
        await startLaunch()
        XCTAssertTrue(appState.isAuthenticated, "the cached notes show")
        XCTAssertTrue(appState.isOnline)
        var reads = await settingsReads()
        XCTAssertEqual(reads, [0, 0, 0], "the client has no CSRF token yet")

        try await launchCheck(.success(AppInfoResponse(
            appVersion: "0.109.0", dbVersion: 240, syncVersion: 42, buildDate: "2026-12-20", buildRevision: "abc",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )))
        try await Task.sleep(nanoseconds: 300_000_000)

        reads = await settingsReads()
        XCTAssertEqual(reads, [1, 1, 1])
        await appState.checkServerAndCatchUp()
        try await Task.sleep(nanoseconds: 200_000_000)
        reads = await settingsReads()
        XCTAssertEqual(reads, [1, 1, 1], "a later check reads nothing again")
    }

    func testALaunchOutOfReachReadsTheServersSettingsOnceItAnswers() async throws {
        defer { TaskStateStore.forget(profileId: profileId); IconPackStore.forget(profileId: profileId) }
        await startLaunch()
        try await launchCheck(.failure(APIError.timeout))
        try await Task.sleep(nanoseconds: 200_000_000)
        var reads = await settingsReads()
        XCTAssertEqual(reads, [0, 0, 0])

        await client.setAppInfoResult(.success(AppInfoResponse(
            appVersion: "0.109.0", dbVersion: 240, syncVersion: 42, buildDate: "2026-12-20", buildRevision: "abc",
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )))
        await appState.checkServerAndCatchUp()
        try await Task.sleep(nanoseconds: 300_000_000)
        reads = await settingsReads()
        XCTAssertEqual(reads, [1, 1, 1])
        try? await KeychainManager.shared.clearServerAuthArtifacts(forServer: profileId)
    }

    func testALaunchWhoseSessionWasRefusedReadsNoServerSettings() async throws {
        ServerReachabilityMemory.remember(unreachable: true, profileId: profileId)
        await startLaunch()
        try await launchCheck(.failure(APIError.unauthorized))
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(appState.serverReachable)
        let reads = await settingsReads()
        XCTAssertEqual(reads, [0, 0, 0], "each would be refused too")
    }

    // MARK: - Remembered between launches

    func testTheLastResultIsRememberedPerServer() throws {
        let suite = "server-reachability-memory-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: "a", defaults: defaults), "reachable until found otherwise")
        ServerReachabilityMemory.remember(unreachable: true, profileId: "a", defaults: defaults)
        XCTAssertTrue(ServerReachabilityMemory.wasUnreachable(profileId: "a", defaults: defaults))
        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: "b", defaults: defaults))

        ServerReachabilityMemory.remember(unreachable: false, profileId: "a", defaults: defaults)
        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: "a", defaults: defaults))

        ServerReachabilityMemory.remember(unreachable: true, profileId: "a", defaults: defaults)
        ServerReachabilityMemory.forget(profileId: "a", defaults: defaults)
        XCTAssertFalse(ServerReachabilityMemory.wasUnreachable(profileId: "a", defaults: defaults))
    }
}
