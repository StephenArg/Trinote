import CryptoKit
import Foundation

/// Trilium's sync protocol, as this build of Trinote speaks it.
enum TriliumSyncProtocol {
    /// The `syncVersion` Trinote sends to `POST /api/login/sync`. Trilium accepts only its own number, so a server
    /// that moved past this one refuses the sync login until Trinote is updated (its rows may have changed shape).
    static let version = 42
}

/// Why a sync session (Trilium sync 42+) couldn't be had. The interactive session isn't affected by any of these.
enum SyncLoginRefusal: Equatable, Sendable {
    /// No document secret is stored for this server: the user hasn't finished connecting.
    case needsDocumentSecret
    /// The server speaks another sync version (`serverVersion` when its message said which).
    case versionMismatch(serverVersion: Int?)
    /// The stored document secret isn't this server's (the server was set up again, or it's another document).
    case wrongDocumentSecret
    /// The device's clock and the server's differ by more than the 5 minutes a sync login allows.
    case clockSkew
    /// The server took the sync login but then refused its session.
    case sessionRefused
    /// `GET /api/setup/sync-seed` refused the password.
    case wrongPassword
    /// The server has no password (OpenID only), so it gives its sync secret to no one.
    case noPassword
    /// Another refusal, in the server's words.
    case serverMessage(String)

    var message: String {
        switch self {
        case .needsDocumentSecret:
            return String(
                localized: "Changes made elsewhere load when you open notes. Finish connecting in Settings → Cache & Sync to sync them.",
                comment: "Sync status when Trinote has no sync secret for a Trilium server that needs one"
            )
        case .versionMismatch(let serverVersion):
            if let serverVersion {
                return String(
                    localized: "This server uses version \(serverVersion) of Trilium’s sync protocol and this version of Trinote uses \(TriliumSyncProtocol.version). Update Trinote to sync changes made elsewhere.",
                    comment: "Sync error when the server's sync protocol version differs from Trinote's; first number is the server's, second Trinote's"
                )
            }
            return String(
                localized: "This server uses another version of Trilium’s sync protocol. Update Trinote to sync changes made elsewhere.",
                comment: "Sync error when the server's sync protocol version differs from Trinote's and the server didn't say which it uses"
            )
        case .wrongDocumentSecret:
            return String(
                localized: "The server’s sync secret changed. Finish connecting again in Settings → Cache & Sync.",
                comment: "Sync error when the stored sync secret no longer matches the Trilium server"
            )
        case .clockSkew:
            return String(
                localized: "This device’s clock and the server’s differ by more than 5 minutes. Check the date and time on both to sync.",
                comment: "Sync error when Trilium refuses the sync login because the clocks differ"
            )
        case .sessionRefused:
            return String(
                localized: "The server refused the sync session. Try again later.",
                comment: "Sync error when Trilium accepted the sync login but then refused its session"
            )
        case .wrongPassword:
            return String(localized: "Incorrect password.", comment: "Error when Trilium refuses the password while finishing connecting for sync")
        case .noPassword:
            return String(
                localized: "Sync needs a Trilium password. Set one in Trilium’s Options → Password, then finish connecting.",
                comment: "Error when the Trilium server has no password, so it can't give Trinote its sync secret"
            )
        case .serverMessage(let message):
            return message
        }
    }
}

/// The answer to `POST /api/login/sync`.
struct SyncLoginResponse: Decodable, Sendable {
    /// The server's own instance id (not Trinote's).
    let instanceId: String?
    let maxEntityChangeId: Int64?
}

/// A session for Trilium's sync routes (`GET /api/sync/check`, `GET /api/sync/changed`,
/// `POST /api/sync/queue-sector/…`), which from sync version 42 on admit only a session made by `POST /api/login/sync`
/// with the document secret. A password session gets `401 Sync session not found` there.
///
/// It keeps its own cookies, apart from the shared jar: the sync login calls `session.regenerate()`, which would end
/// the interactive session if its cookie came along, and a sync session can't do anything else, so it mustn't
/// replace the interactive one in the jar. Its failures never touch the interactive session.
actor TriliumSyncSession {
    let baseURL: URL
    private let session: URLSession
    private let accessHeaders: [String: String]?
    /// The shared jar, read only for the cookies of whatever stands in front of Trilium (Cloudflare Access,
    /// an authenticating proxy). Trilium's own cookies there belong to the interactive session.
    private let sharedJar: HTTPCookieStorage
    private let redirectDelegate: SameHostRedirectDelegate
    private let decoder = JSONDecoder()

    private var documentSecret: String?
    /// The pull cursor the next login reports (`pullCursor`), so the server can tell that its own history went back.
    private var pullCursor: Int64?
    /// This session's cookies from the server, by name (`trilium.sid` above all).
    private var cookies: [String: String] = [:]
    private var isLoggedIn = false
    /// A login in flight, which concurrent requests wait on instead of logging in again.
    private var loginTask: Task<Void, Error>?

    init(
        baseURL: URL,
        accessHeaders: [String: String]?,
        sharedJar: HTTPCookieStorage,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.baseURL = baseURL
        self.accessHeaders = accessHeaders
        self.sharedJar = sharedJar
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = protocolClasses == nil
        // Cookies are sent and kept by hand (see `cookieHeader`), so neither jar takes this session's.
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        let delegate = SameHostRedirectDelegate(allowedHost: baseURL.host?.lowercased() ?? "")
        self.redirectDelegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    // MARK: - State

    var hasDocumentSecret: Bool { documentSecret?.isEmpty == false }

    /// A new secret (or none) ends the current sync session.
    func setDocumentSecret(_ secret: String?) {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = trimmed?.isEmpty == false ? trimmed : nil
        guard new != documentSecret else { return }
        documentSecret = new
        endSession()
    }

    func setPullCursor(_ cursor: Int64?) {
        pullCursor = cursor
    }

    func endSession() {
        loginTask?.cancel()
        loginTask = nil
        cookies.removeAll()
        isLoggedIn = false
    }

    // MARK: - Routes

    func check() async throws -> Data {
        try await send(path: "/api/sync/check", method: "GET", queryParams: nil)
    }

    func changed(queryParams: [String: String]) async throws -> Data {
        try await send(path: "/api/sync/changed", method: "GET", queryParams: queryParams)
    }

    func queueSector(entityName: String, sector: String) async throws {
        _ = try await send(path: "/api/sync/queue-sector/\(entityName)/\(sector)", method: "POST", queryParams: nil)
    }

    /// Sends one sync request, logging in first when there's no session; a 401 (the server restarted, or the
    /// session ran out) logs in once more and sends it again.
    private func send(path: String, method: String, queryParams: [String: String]?) async throws -> Data {
        try await ensureLoggedIn()
        let first = try await perform(path: path, method: method, queryParams: queryParams)
        if first.status != 401 {
            return try Self.validated(first)
        }
        endSession()
        try await ensureLoggedIn()
        let second = try await perform(path: path, method: method, queryParams: queryParams)
        if second.status == 401 {
            endSession()
            throw APIError.syncLoginRefused(.sessionRefused)
        }
        return try Self.validated(second)
    }

    private func ensureLoggedIn() async throws {
        if isLoggedIn { return }
        if let loginTask {
            try await loginTask.value
            return
        }
        let task = Task { try await self.login() }
        loginTask = task
        defer { loginTask = nil }
        try await task.value
    }

    private func login() async throws {
        guard let documentSecret, !documentSecret.isEmpty else {
            throw APIError.syncLoginRefused(.needsDocumentSecret)
        }
        cookies.removeAll()
        let timestamp = Self.timestamp(for: Date())
        let body = Self.loginBody(
            timestamp: timestamp,
            hash: Self.hash(documentSecret: documentSecret, timestamp: timestamp),
            pullCursor: pullCursor
        )
        var request = try makeRequest(path: "/api/login/sync", method: "POST", queryParams: nil)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if let refusal = Self.loginRefusal(status: http.statusCode, body: data) {
            throw APIError.syncLoginRefused(refusal)
        }
        _ = try Self.validated((http.statusCode, data, http))
        storeCookies(from: http)
        guard cookies.isEmpty == false else {
            // Without a cookie no later request would carry the session.
            throw APIError.syncLoginRefused(.sessionRefused)
        }
        isLoggedIn = true
        let answer = try? decoder.decode(SyncLoginResponse.self, from: data)
        Log.sync.info("Sync login: session open (server change \(answer?.maxEntityChangeId ?? -1))")
    }

    // MARK: - Sync seed

    /// `GET /api/setup/sync-seed`: the document id and secret, for the password (`trilium-cred`) and, when two-factor
    /// is on, a code (`trilium-totp`) that Trilium then takes as used. Sent without any session.
    func fetchSeed(password: String, totp: String?) async throws -> SyncDocumentSecret {
        let url = try TriliumClient.makeURL(baseURL: baseURL, path: "/api/setup/sync-seed", queryParams: nil)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in Self.seedHeaders(password: password, totp: totp) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let cookieHeader = sharedCookieHeader(for: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if let accessHeaders {
            for (name, value) in accessHeaders {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw Self.seedRefusal(status: http.statusCode, body: data)
        }
        guard let secret = Self.parseSeed(data) else {
            throw APIError.decodingFailed("sync-seed")
        }
        return secret
    }

    static func seedHeaders(password: String, totp: String?) -> [String: String] {
        // Trilium reads the part after the first colon as the password and ignores the user name.
        var headers = ["trilium-cred": Data("trinote:\(password)".utf8).base64EncodedString()]
        if let totp = totp?.trimmingCharacters(in: .whitespacesAndNewlines), !totp.isEmpty {
            headers["trilium-totp"] = totp
        }
        return headers
    }

    static func parseSeed(_ data: Data) -> SyncDocumentSecret? {
        struct Option: Decodable {
            let name: String
            let value: String?
        }
        struct Seed: Decodable {
            let options: [Option?]
        }
        guard let seed = try? JSONDecoder().decode(Seed.self, from: data) else { return nil }
        let options = seed.options.compactMap { $0 }
        guard let secret = options.first(where: { $0.name == "documentSecret" })?.value, !secret.isEmpty else {
            return nil
        }
        return SyncDocumentSecret(
            documentId: options.first(where: { $0.name == "documentId" })?.value,
            documentSecret: secret
        )
    }

    /// Reads `checkCredentials`' plain-text refusals (Trilium's own English for the password and code; its second-factor
    /// refusals in the server's language, read here when English).
    static func seedRefusal(status: Int, body: Data) -> APIError {
        let text = (String(data: body, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch text {
        case "TOTP token is required":
            return .totpRequired
        case "Incorrect TOTP token":
            return .totpInvalid
        case "Incorrect password":
            return .syncLoginRefused(.wrongPassword)
        default:
            break
        }
        if text.hasPrefix("Password has not been set yet") {
            return .syncLoginRefused(.noPassword)
        }
        if let refusal = SecondFactorRefusal(serverText: text) {
            return .secondFactorRefused(refusal)
        }
        if status == 404 {
            return .notFound("/api/setup/sync-seed")
        }
        if !text.isEmpty, text.count <= 300, !text.hasPrefix("<") {
            return .syncLoginRefused(.serverMessage(text))
        }
        return .serverError(statusCode: status, message: nil)
    }

    // MARK: - Requests

    private func perform(
        path: String,
        method: String,
        queryParams: [String: String]?
    ) async throws -> (status: Int, data: Data, response: HTTPURLResponse) {
        let request = try makeRequest(path: path, method: method, queryParams: queryParams)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        storeCookies(from: http)
        return (http.statusCode, data, http)
    }

    private func makeRequest(path: String, method: String, queryParams: [String: String]?) throws -> URLRequest {
        let url = try TriliumClient.makeURL(baseURL: baseURL, path: path, queryParams: queryParams)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookieHeader = cookieHeader(for: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if let accessHeaders {
            for (name, value) in accessHeaders {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        return request
    }

    /// This session's cookies, plus the shared jar's cookies for the host that aren't Trilium's.
    private func cookieHeader(for url: URL) -> String? {
        var parts: [String] = []
        var seen = Set<String>()
        for (name, value) in cookies.sorted(by: { $0.key < $1.key }) where seen.insert(name.lowercased()).inserted {
            parts.append("\(name)=\(value)")
        }
        appendSharedCookies(for: url, to: &parts, seen: &seen)
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// The shared jar's cookies for the host that aren't Trilium's (Cloudflare Access and the like).
    private func sharedCookieHeader(for url: URL) -> String? {
        var parts: [String] = []
        var seen = Set<String>()
        appendSharedCookies(for: url, to: &parts, seen: &seen)
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private func appendSharedCookies(for url: URL, to parts: inout [String], seen: inout Set<String>) {
        if let host = url.host?.lowercased() {
            let shared = (sharedJar.cookies(for: url) ?? []) + (sharedJar.cookies ?? []).filter {
                TriliumClient.cookieDomainMatchesHost($0.domain, host: host)
            }
            for cookie in shared where !Self.isTriliumCookie(cookie.name) {
                guard seen.insert(cookie.name.lowercased()).inserted else { continue }
                parts.append("\(cookie.name)=\(cookie.value)")
            }
        }
    }

    private func storeCookies(from response: HTTPURLResponse) {
        guard let url = response.url else { return }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            if let expires = cookie.expiresDate, expires <= Date() || cookie.value.isEmpty {
                cookies.removeValue(forKey: cookie.name)
            } else {
                cookies[cookie.name] = cookie.value
            }
        }
    }

    // MARK: - Pure helpers (tested)

    /// Cookies Trilium sets for its interactive session, which a sync request mustn't carry: `trilium.sid` would be
    /// replaced by the sync login, and the CSRF and OpenID cookies belong to the web client.
    static func isTriliumCookie(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("trilium") || lower == "_csrf" || lower == "appsession" || lower.hasPrefix("appsession.")
    }

    /// `YYYY-MM-DD HH:mm:ss.SSSZ` in UTC, as Trilium's `utcNowDateTime()` writes it.
    static func timestamp(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date).replacingOccurrences(of: "T", with: " ")
    }

    /// Trilium's `utils.hmac(documentSecret, timestamp)`: base64 of HMAC-SHA256 keyed with the secret's UTF-8.
    static func hash(documentSecret: String, timestamp: String) -> String {
        let key = SymmetricKey(data: Data(documentSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(timestamp.utf8), using: key)
        return Data(mac).base64EncodedString()
    }

    static func loginBody(timestamp: String, hash: String, pullCursor: Int64?) -> [String: Any] {
        var body: [String: Any] = [
            "timestamp": timestamp,
            "syncVersion": TriliumSyncProtocol.version,
            "hash": hash
        ]
        if let pullCursor, pullCursor > 0 {
            body["pullCursor"] = pullCursor
        }
        return body
    }

    /// Reads a refused sync login: 400 for another sync version or a wrong secret, 401 for clocks too far apart.
    static func loginRefusal(status: Int, body: Data) -> SyncLoginRefusal? {
        guard status == 400 || status == 401 else { return nil }
        let message = (try? JSONDecoder().decode(MessageBody.self, from: body))?.message
            ?? String(data: body, encoding: .utf8)
            ?? ""
        if message.contains("Non-matching sync versions") {
            return .versionMismatch(serverVersion: serverSyncVersion(in: message))
        }
        if message.contains("credentials are incorrect") {
            return .wrongDocumentSecret
        }
        if message.contains("time is out of sync") {
            return .clockSkew
        }
        return status == 401 ? .sessionRefused : nil
    }

    /// The server's number in "Non-matching sync versions, local is version 43, remote is 42."
    static func serverSyncVersion(in message: String) -> Int? {
        guard let range = message.range(of: "local is version ") else { return nil }
        let digits = message[range.upperBound...].prefix(while: \.isNumber)
        return Int(digits)
    }

    private struct MessageBody: Decodable {
        let message: String?
    }

    /// Maps a sync route's answer as `TriliumClient` does, except that a 401 here is the sync session's, not the
    /// interactive one's.
    private static func validated(_ result: (status: Int, data: Data, response: HTTPURLResponse)) throws -> Data {
        switch result.status {
        case 200...299:
            return result.data
        case 401:
            throw APIError.syncLoginRefused(.sessionRefused)
        case 404:
            throw APIError.notFound(result.response.url?.path ?? "resource")
        default:
            let message = (try? JSONDecoder().decode(MessageBody.self, from: result.data))?.message
                ?? String(data: result.data, encoding: .utf8).flatMap { $0.isEmpty || $0.count > 300 ? nil : $0 }
            throw APIError.serverError(statusCode: result.status, message: message)
        }
    }
}
