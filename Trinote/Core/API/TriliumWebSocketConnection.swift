import Foundation

/// A Trilium `taskProgressCount` message: how far a server task (a delete, an import) has got.
struct ServerTaskProgress: Equatable, Sendable {
    let taskId: String
    let progressCount: Int
    /// Only when the request that started the task said how much there is to do.
    let totalCount: Int?
}

/// What a Trilium sync 42+ server says over the socket about its notifications.
enum TriliumNotificationSignal: Sendable {
    /// The list changed (rows of the notification tables, a generation came due, the protected session opened, so
    /// private texts read differently): read it again.
    case listChanged
    /// `notification-alert`: a pending `medium` or `high` generation raised within 10 minutes.
    case alert(notificationId: String)
    /// `transient-notifications`: transients that changed or ended; `seq` counts the messages.
    case transients(seq: Int, changed: [TriliumTransientNotification], removed: [String])
    /// `reminder-list-changed` (Trilium v0.109+): a reminder was added, changed, answered or removed.
    case remindersChanged
    /// `reminder-status-changed` (Trilium v0.109+): the status of these notes' reminders may have changed.
    case reminderStatusChanged(noteIds: [String])
}

/// Minimal Trilium-style WebSocket client: same host/path as HTTP, shared cookies, debounced sync trigger.
@MainActor
final class TriliumWebSocketConnection: NSObject, URLSessionWebSocketDelegate {
    private var task: URLSessionWebSocketTask?
    private var session: URLSession!
    /// Reconnects since a connection last held for `stableConnectionSeconds`; sets the wait before the next one.
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    /// When the server took the current connection; `nil` while there is none.
    private var admittedAt: ContinuousClock.Instant?
    /// Since when there has been no open connection, and how many tries to get one failed: how much was missed.
    private var withoutConnectionSince: ContinuousClock.Instant?
    private var failedOpens = 0
    private var openedAfterLongGap = false
    /// Pings a quiet connection (see `keepaliveSeconds`).
    private var keepaliveTask: Task<Void, Never>?
    private var lastTrafficAt = ContinuousClock.now
    private var debounceTask: Task<Void, Never>?
    /// Invalidates receive loops belonging to sockets we have already torn down, so a stale
    /// completion cannot drive a reconnect for a connection nobody is using any more.
    private var connectionGeneration = 0
    private(set) var isReconnectScheduled = false
    /// Set by `invalidate()`: the connection never starts again.
    private var isInvalidated = false
    private var lastPingAckAt: Date?

    /// We answer the server's `ping` with a message of the same type, so without a floor the two
    /// sides can trade pings as fast as the socket allows. Trilium's own client pings once a second.
    private static let pingAckMinimumInterval: TimeInterval = 1

    /// A connection quiet this long gets a WebSocket ping. Trilium's server sends nothing by itself, and proxies close
    /// quiet connections (nginx and HAProxy after about a minute by default, Trilium's own nginx example after 90 s);
    /// each close cost a new connection and everything `onReconnected` reads again. A `var` for tests.
    static var keepaliveSeconds: TimeInterval = 40
    /// How long a connection has to hold before the next drop counts as a first one. Without it, a proxy that closes
    /// every connection soon after it opens would be asked again every couple of seconds.
    static let stableConnectionSeconds: TimeInterval = 60
    /// Without a connection for longer than this, or after a failed try, the server may have restarted.
    static let longGapSeconds: TimeInterval = 10

    private let cookieStorage: HTTPCookieStorage
    private let baseURL: URL
    private let cloudflareAccessCredentials: CloudflareAccessCredentials?
    private let onEvent: @Sendable () -> Void
    private let onProtectedSessionLogout: (@Sendable () -> Void)?
    private let onSessionRevoked: (@Sendable () -> Void)?
    /// `(pulled, total)` while the server pulls from its own sync server; `nil` once it finishes.
    private let onServerPullProgress: (@Sendable (_ progress: (pulled: Int, total: Int)?) -> Void)?
    /// Every client hears every task's progress, so the receiver keeps only the tasks it started.
    private let onTaskProgress: (@Sendable (ServerTaskProgress) -> Void)?
    /// Called when the socket opens again after dropping, and for a first open that took several tries.
    /// `afterLongGap`: the server may have restarted, and changes made meanwhile weren't announced here. `false` for a
    /// connection that was only cut and came back at once.
    private let onReconnected: (@Sendable (_ afterLongGap: Bool) -> Void)?
    private let onNotificationSignal: (@Sendable (TriliumNotificationSignal) -> Void)?
    private var hasOpenedBefore = false

    /// The CSRF token Trilium sync 42+ wants as a connection's first message (`refresh`: read a new one, the server
    /// refused the last). `nil` from it, or no provider: the server admits a connection as it opens.
    private let csrfTokenProvider: (@Sendable (_ refresh: Bool) async -> String?)?
    /// The token went out and the server hasn't answered yet: it may still close with 4403.
    private var isAwaitingAdmission = false
    /// A refused token was renewed once; a second refusal stops the connection, as in Trilium's web client.
    private var hasRenewedRefusedToken = false
    /// The server refused the token twice: no more reconnects (a new connection starts on the next foreground).
    private(set) var areLiveUpdatesRefused = false
    private var admissionTask: Task<Void, Never>?
    private var renewTask: Task<Void, Never>?
    /// A receive that failed without a close code yet waits briefly for `didCloseWith`, which carries it.
    private var pendingFailureTask: Task<Void, Never>?

    /// Trilium closes a connection whose first message isn't a valid CSRF token with this code.
    nonisolated static let csrfRefusedCloseCode = 4403
    /// Without a refusal by then, a connection that sent its token counts as admitted (the server answers nothing).
    private static let admissionGraceSeconds: TimeInterval = 12

    init(
        baseURL: URL,
        cookieStorage: HTTPCookieStorage,
        cloudflareAccessCredentials: CloudflareAccessCredentials? = nil,
        onEvent: @escaping @Sendable () -> Void,
        onSessionRevoked: (@Sendable () -> Void)? = nil,
        onProtectedSessionLogout: (@Sendable () -> Void)? = nil,
        onServerPullProgress: (@Sendable (_ progress: (pulled: Int, total: Int)?) -> Void)? = nil,
        onTaskProgress: (@Sendable (ServerTaskProgress) -> Void)? = nil,
        onReconnected: (@Sendable (_ afterLongGap: Bool) -> Void)? = nil,
        onNotificationSignal: (@Sendable (TriliumNotificationSignal) -> Void)? = nil,
        csrfTokenProvider: (@Sendable (_ refresh: Bool) async -> String?)? = nil
    ) {
        self.baseURL = baseURL
        self.cookieStorage = cookieStorage
        self.cloudflareAccessCredentials = cloudflareAccessCredentials?.isComplete == true ? cloudflareAccessCredentials : nil
        self.onEvent = onEvent
        self.onProtectedSessionLogout = onProtectedSessionLogout
        self.onSessionRevoked = onSessionRevoked
        self.onServerPullProgress = onServerPullProgress
        self.onTaskProgress = onTaskProgress
        self.onReconnected = onReconnected
        self.onNotificationSignal = onNotificationSignal
        self.csrfTokenProvider = csrfTokenProvider
        super.init()
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = cookieStorage
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start() {
        stop()
        guard !isInvalidated, !areLiveUpdatesRefused, let wsURL = Self.webSocketURL(from: baseURL) else { return }
        var request = URLRequest(url: wsURL)
        if let cloudflareAccessCredentials {
            for (name, value) in cloudflareAccessCredentials.httpHeaders {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        if withoutConnectionSince == nil { withoutConnectionSince = .now }
        let t = session.webSocketTask(with: request)
        task = t
        t.resume()
        let generation = connectionGeneration
        receiveLoop(generation: generation)
    }

    func stop() {
        onServerPullProgress?(nil)
        connectionGeneration &+= 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        debounceTask?.cancel()
        debounceTask = nil
        admissionTask?.cancel()
        admissionTask = nil
        pendingFailureTask?.cancel()
        pendingFailureTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        isAwaitingAdmission = false
    }

    /// Stops for good and lets the connection be freed. Its `URLSession` keeps its delegate (this object) until it is
    /// invalidated, so a connection that is only stopped stays in memory for the rest of the run, and a late close
    /// from the server could still start it again.
    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        renewTask?.cancel()
        renewTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        stop()
        session.invalidateAndCancel()
    }

    /// The current socket's task identifier, if a socket is open or opening. For tests.
    var currentSocketIdentifier: Int? {
        task?.taskIdentifier
    }

    private func receiveLoop(generation: Int) {
        guard generation == connectionGeneration, let task else { return }
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, generation == self.connectionGeneration else { return }
                switch result {
                case .success(let message):
                    self.lastTrafficAt = .now
                    // Trilium sync 42+ sends nothing to a connection it hasn't admitted.
                    if self.isAwaitingAdmission { self.markAdmitted() }
                    switch message {
                    case .string(let text):
                        self.handleMessageText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleMessageText(text)
                        }
                    @unknown default:
                        break
                    }
                    self.receiveLoop(generation: generation)
                case .failure:
                    self.receiveDidFail(generation: generation)
                }
            }
        }
    }

    private func handleMessageText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        if let signal = Self.notificationSignal(from: obj) {
            onNotificationSignal?(signal)
        }

        switch type {
        case "frontend-update":
            // Trilium announces every change; a pull only ever returns the synced ones.
            if Self.announcesSyncedChange(frontendUpdate: obj) { scheduleDebouncedNotify() }
        case "sync-finished":
            onServerPullProgress?(nil)
            scheduleDebouncedNotify()
        case "sync-pull-in-progress":
            // The server is pulling from its own sync server. What it applies reaches us as `frontend-update`, and
            // `sync-finished` pulls once more at the end, so a pull per progress message would only repeat work.
            if let progress = Self.pullProgress(from: obj) {
                onServerPullProgress?(progress)
            }
        case "sync-push-in-progress":
            // The server sending its own changes upstream: nothing new for us.
            break
        case "taskProgressCount":
            if let progress = Self.taskProgress(from: obj) {
                onTaskProgress?(progress)
            }
        case "protectedSessionLogout":
            onProtectedSessionLogout?()
        case "reload-frontend":
            // The server's own protected session expiry (its 30 s `checkProtectedSessionExpiration`) arrives this
            // way, not as `protectedSessionLogout`.
            if Self.isProtectedSessionEnd(reloadFrontendMessage: obj) {
                onProtectedSessionLogout?()
            }
            if Self.isSessionRevocation(reloadFrontendMessage: obj) {
                onSessionRevoked?()
            }
        case "ping":
            sendPingAck()
        case "api-log-messages":
            // `api.log()` lines of a backend script this account started (the Run button), batched every 100 ms.
            if let log = Self.apiLogMessages(from: obj) {
                ScriptLogCenter.shared.deliver(noteId: log.noteId, lines: log.lines)
            }
        default:
            break
        }
    }

    /// `{ type: "api-log-messages", noteId, messages: [String] }`.
    nonisolated static func apiLogMessages(from message: [String: Any]) -> (noteId: String, lines: [String])? {
        guard message["type"] as? String == "api-log-messages",
              let noteId = message["noteId"] as? String, !noteId.isEmpty
        else { return nil }
        let lines = (message["messages"] as? [Any] ?? []).map { item -> String in
            if let text = item as? String { return text }
            if JSONSerialization.isValidJSONObject(item),
               let data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) {
                return String(decoding: data, as: UTF8.self)
            }
            return String(describing: item)
        }
        return lines.isEmpty ? nil : (noteId, lines)
    }

    /// The notification news in a message, if any. `frontend-update` counts only when one of its entity changes is a
    /// row of the notification tables (the pull skips those rows, and needs a sync session anyway).
    nonisolated static func notificationSignal(from message: [String: Any]) -> TriliumNotificationSignal? {
        switch message["type"] as? String {
        case "frontend-update":
            let changes = (message["data"] as? [String: Any])?["entityChanges"] as? [[String: Any]] ?? []
            let touches = changes.contains { change in
                (change["entityName"] as? String).map(SyncPullResponse.notificationEntityNames.contains) ?? false
            }
            return touches ? .listChanged : nil
        case "notifications-due", "protectedSessionLogin":
            return .listChanged
        case "notification-alert":
            guard let id = message["notificationId"] as? String, !id.isEmpty else { return .listChanged }
            return .alert(notificationId: id)
        case "transient-notifications":
            guard let seq = (message["seq"] as? NSNumber)?.intValue else { return nil }
            let removed = message["removed"] as? [String] ?? []
            let raw = message["changed"] as? [Any] ?? []
            // One this build can't read: the list is read again rather than the message half applied.
            guard let data = try? JSONSerialization.data(withJSONObject: raw),
                  let changed = try? JSONDecoder().decode([TriliumTransientNotification].self, from: data)
            else { return .listChanged }
            return .transients(seq: seq, changed: changed, removed: removed)
        case "reminder-list-changed":
            return .remindersChanged
        case "reminder-status-changed":
            return .reminderStatusChanged(noteIds: message["noteIds"] as? [String] ?? [])
        default:
            return nil
        }
    }

    /// Whether a `frontend-update` has a change a pull would return. Trilium also announces what stays on the server
    /// (`isSynced` 0: which tabs are open on the desktop, for one), and each of those started a sync that found
    /// nothing. A message that doesn't say counts as one that has.
    nonisolated static func announcesSyncedChange(frontendUpdate message: [String: Any]) -> Bool {
        guard let changes = (message["data"] as? [String: Any])?["entityChanges"] as? [[String: Any]], !changes.isEmpty
        else { return true }
        return changes.contains { ($0["isSynced"] as? NSNumber)?.boolValue ?? true }
    }

    /// `{ type: "reload-frontend", reason: "password changed" }`: Trilium v0.107 ends every session when the password
    /// changes, and tells open connections so just before closing them.
    nonisolated static func isSessionRevocation(reloadFrontendMessage message: [String: Any]) -> Bool {
        (message["reason"] as? String)?.localizedCaseInsensitiveContains("password changed") == true
    }

    /// `{ type: "reload-frontend", reason: "leaving protected session" }`: Trilium's scheduler ending the protected
    /// session after `protectedSessionTimeout` passed without a touch. Other reload reasons (erased notes, a layout
    /// change) leave the session alone.
    nonisolated static func isProtectedSessionEnd(reloadFrontendMessage message: [String: Any]) -> Bool {
        guard message["type"] as? String == "reload-frontend",
              let reason = message["reason"] as? String
        else { return false }
        return reason.range(of: "protected session", options: .caseInsensitive) != nil
    }

    /// Trilium v0.106+ `progress: { pulled, total }` on `sync-pull-in-progress`.
    nonisolated static func pullProgress(from message: [String: Any]) -> (pulled: Int, total: Int)? {
        guard let progress = message["progress"] as? [String: Any],
              let pulled = (progress["pulled"] as? NSNumber)?.intValue,
              let total = (progress["total"] as? NSNumber)?.intValue,
              total > 0
        else { return nil }
        return (max(0, pulled), total)
    }

    /// `{ type: "taskProgressCount", taskId, progressCount, totalCount? }`. Trilium sends at most one every 300 ms.
    nonisolated static func taskProgress(from message: [String: Any]) -> ServerTaskProgress? {
        guard let taskId = message["taskId"] as? String, !taskId.isEmpty,
              let count = (message["progressCount"] as? NSNumber)?.intValue
        else { return nil }
        let total = (message["totalCount"] as? NSNumber)?.intValue
        return ServerTaskProgress(taskId: taskId, progressCount: max(0, count), totalCount: total.flatMap { $0 > 0 ? $0 : nil })
    }

    private func scheduleDebouncedNotify() {
        debounceTask?.cancel()
        debounceTask = Task { [onEvent] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            onEvent()
        }
    }

    private func sendPingAck() {
        let now = Date()
        if let lastPingAckAt, now.timeIntervalSince(lastPingAckAt) < Self.pingAckMinimumInterval {
            return
        }
        lastPingAckAt = now
        let payload = #"{"type":"ping"}"#
        task?.send(.string(payload)) { _ in }
    }

    private func receiveDidFail(generation: Int) {
        let code = task?.closeCode.rawValue
        let reason = task?.closeReason
        if Self.isCsrfRefusal(closeCode: code, reason: reason) {
            handleClose(closeCode: code, reason: reason)
            return
        }
        // `didCloseWith` usually follows with the close code; give it a moment before reconnecting.
        pendingFailureTask?.cancel()
        pendingFailureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled, generation == self.connectionGeneration else { return }
            self.handleClose(closeCode: nil, reason: nil)
        }
    }

    /// A 4403 close (Trilium sync 42+ refused the CSRF token) reads a new token and connects once more; a second one
    /// stops reconnecting. Any other close reconnects with backoff.
    private func handleClose(closeCode: Int?, reason: Data?) {
        guard Self.isCsrfRefusal(closeCode: closeCode, reason: reason), let csrfTokenProvider else {
            scheduleReconnect()
            return
        }
        stop()
        if hasRenewedRefusedToken {
            areLiveUpdatesRefused = true
            Log.sync.warning("WebSocket: the server refused the CSRF token again; live updates stop until the next foreground")
            return
        }
        hasRenewedRefusedToken = true
        Log.sync.info("WebSocket: the server refused the CSRF token; reading a new one")
        renewTask?.cancel()
        renewTask = Task { @MainActor [weak self] in
            _ = await csrfTokenProvider(true)
            guard let self, !Task.isCancelled, !self.isInvalidated else { return }
            self.start()
        }
    }

    /// The server took the connection: keep it open, and after a drop tell the app it's back.
    private func markAdmitted() {
        isAwaitingAdmission = false
        admissionTask?.cancel()
        admissionTask = nil
        hasRenewedRefusedToken = false
        admittedAt = .now
        withoutConnectionSince = nil
        failedOpens = 0
        startKeepalive()
        if hasOpenedBefore || openedAfterLongGap {
            onReconnected?(openedAfterLongGap)
        }
        hasOpenedBefore = true
    }

    /// Pings the connection whenever nothing has come in or gone out for `keepaliveSeconds`. A protocol ping, not
    /// Trilium's `ping` message: the server's WebSocket library answers it without Trilium doing any work.
    private func startKeepalive() {
        keepaliveTask?.cancel()
        lastTrafficAt = .now
        keepaliveTask = Task { @MainActor [weak self] in
            let interval = Duration.seconds(Self.keepaliveSeconds)
            while !Task.isCancelled {
                guard let quietSince = self?.lastTrafficAt else { return }
                let due = quietSince.advanced(by: interval)
                if due > .now {
                    // The tolerance lets iOS wake the phone for this along with something else.
                    try? await Task.sleep(until: due, tolerance: interval / 8, clock: .continuous)
                    continue
                }
                guard let self, let task = self.task else { return }
                self.lastTrafficAt = .now
                // A connection that is gone fails its receive too, which reconnects.
                task.sendPing { _ in }
            }
        }
    }

    /// `{"type":"csrf-token","token":…}`, the first message Trilium sync 42+ admits a connection with.
    nonisolated static func admissionMessage(token: String) -> String? {
        let payload: [String: String] = ["type": "csrf-token", "token": token]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated static func isCsrfRefusal(closeCode: Int?, reason: Data?) -> Bool {
        if closeCode == csrfRefusedCloseCode { return true }
        guard let reason, let text = String(data: reason, encoding: .utf8) else { return false }
        return text.contains("CSRF token refused")
    }

    private func scheduleReconnect() {
        guard !isInvalidated, !areLiveUpdatesRefused, !isReconnectScheduled else { return }
        isReconnectScheduled = true
        stop()
        if let admittedAt {
            if ContinuousClock.now - admittedAt >= .seconds(Self.stableConnectionSeconds) { reconnectAttempt = 0 }
            withoutConnectionSince = .now
        } else {
            failedOpens += 1
        }
        admittedAt = nil
        reconnectAttempt += 1
        let delay = Self.reconnectDelay(attempt: reconnectAttempt)
        // Weak: a connection nobody uses any more mustn't keep itself alive by reconnecting.
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.isReconnectScheduled = false
            self.start()
        }
    }

    /// Seconds before the `attempt`-th reconnect in a row: 1.5, then twice as long each time, up to 5 minutes. A proxy
    /// that lets no WebSocket through never answers better, and each try costs a new connection.
    nonisolated static func reconnectDelay(attempt: Int) -> TimeInterval {
        min(1.5 * pow(2, Double(max(attempt, 1) - 1)), 300)
    }

    /// The network or the server just came back: a reconnect still waiting out its delay runs now. If it fails, the
    /// waits go on from where they were.
    func reconnectNowIfWaiting() {
        guard isReconnectScheduled, !isInvalidated else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnectScheduled = false
        start()
    }

    private static func webSocketURL(from baseURL: URL) -> URL? {
        guard var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = (c.scheme == "https") ? "wss" : "ws"
        guard let u = c.url else { return nil }
        return u
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let taskIdentifier = webSocketTask.taskIdentifier
        Task { @MainActor [weak self] in
            self?.socketDidOpen(taskIdentifier: taskIdentifier)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let taskIdentifier = webSocketTask.taskIdentifier
        // An imported NS_ENUM keeps codes it has no case for, such as Trilium's 4403.
        let code = closeCode.rawValue
        Task { @MainActor [weak self] in
            self?.socketDidClose(taskIdentifier: taskIdentifier, closeCode: code, reason: reason)
        }
    }

    private func socketDidOpen(taskIdentifier: Int) {
        guard task?.taskIdentifier == taskIdentifier else { return }
        let gap = withoutConnectionSince.map { ContinuousClock.now - $0 } ?? .zero
        openedAfterLongGap = failedOpens > 0 || gap >= .seconds(Self.longGapSeconds)
        guard let csrfTokenProvider else {
            markAdmitted()
            return
        }
        let generation = connectionGeneration
        admissionTask?.cancel()
        admissionTask = Task { @MainActor [weak self] in
            let token = await csrfTokenProvider(false)
            guard let self, !Task.isCancelled, generation == self.connectionGeneration, let task = self.task else { return }
            guard let token, let message = Self.admissionMessage(token: token) else {
                // A server before sync 42: open means admitted.
                self.markAdmitted()
                return
            }
            self.isAwaitingAdmission = true
            task.send(.string(message)) { _ in }
            try? await Task.sleep(nanoseconds: UInt64(Self.admissionGraceSeconds * 1_000_000_000))
            guard !Task.isCancelled, generation == self.connectionGeneration, self.isAwaitingAdmission else { return }
            self.markAdmitted()
        }
    }

    /// Only the current socket's close reconnects. A socket this side stopped or replaced still reports its close
    /// (the server's answer to `stop()`'s `cancel(with: .goingAway)` comes later); reconnecting then started a
    /// connection nobody used, which kept itself alive.
    func socketDidClose(taskIdentifier: Int, closeCode: Int? = nil, reason: Data? = nil) {
        guard task?.taskIdentifier == taskIdentifier else { return }
        handleClose(closeCode: closeCode, reason: reason)
    }
}
