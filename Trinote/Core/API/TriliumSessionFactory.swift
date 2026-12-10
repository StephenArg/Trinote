import Foundation

/// Builds a Trilium client from a profile's stored login, restores its session, and stores the confirmed cookies back.
/// `AppState` uses it for the app's own client; Shortcuts that run while the app has no window use it on their own
/// (`ShortcutSession`).
enum TriliumSessionFactory {
    /// A client for `baseURL` holding the profile's stored cookies. Cloudflare Access credentials come from the
    /// Keychain unless `pendingCloudflareAccessCredentials` (not saved yet) is given.
    ///
    /// The client's init replaces the host's cookies in the shared jar, so build one only when no other client for
    /// the same server is in use in this process.
    ///
    /// `addresses` are all of the server's addresses (`ServerProfile.allBaseURLs`; External URL first). With an
    /// Internal URL among them (issue #6) the stored session is moved onto `baseURL`'s host, and on the Internal URL
    /// no Cloudflare Access credentials are sent: Cloudflare sits in front of the External URL only. With one
    /// address (no Internal URL) the client is built exactly as before.
    static func makeClient(
        baseURL: URL,
        profileId: String,
        persistedCookieData: Data?,
        pendingCloudflareAccessCredentials: CloudflareAccessCredentials? = nil,
        skipBootstrapWithoutOIDCSession: Bool,
        addresses: [URL] = [],
        keychain: KeychainManager = .shared
    ) async -> TriliumClient {
        let externalBaseURL = addresses.first ?? baseURL
        let isInternalAddress = baseURL != externalBaseURL
        let cfCredentials: CloudflareAccessCredentials?
        if isInternalAddress {
            cfCredentials = nil
        } else if let pendingCloudflareAccessCredentials {
            cfCredentials = pendingCloudflareAccessCredentials
        } else {
            cfCredentials = try? await keychain.loadCloudflareAccessCredentials(forServer: profileId)
        }
        let client = TriliumClient(
            baseURL: baseURL,
            persistedCookieData: persistedCookieData,
            cloudflareAccessCredentials: cfCredentials,
            skipBootstrapWithoutOIDCSession: skipBootstrapWithoutOIDCSession,
            otherAddresses: addresses.filter { $0 != baseURL },
            externalBaseURL: externalBaseURL
        )
        // Trilium sync 42+ opens its sync routes only to a session signed with the document secret.
        if let secret = SyncSecretStore.load(profileId: profileId) {
            await client.setSyncDocumentSecret(secret.documentSecret)
        }
        return client
    }

    /// `restoreSession()`, bounded so offline or captive networks fail fast with `APIError.timeout` instead of
    /// waiting out URLSession's default timeout.
    static func restoreSession(of client: some TriliumClientProtocol, timeout seconds: TimeInterval) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await client.restoreSession()
            }
            group.addTask {
                let ns = UInt64(seconds * 1_000_000_000)
                try await Task.sleep(nanoseconds: ns)
                throw APIError.timeout
            }
            try await group.next()!
            group.cancelAll()
        }
    }

    /// How long the Internal URL gets to answer before the External URL is tried (issue #6). Short: it is on the
    /// same network as the phone, and a wait here delays every check away from it.
    static let internalAddressCheckSeconds: TimeInterval = 4

    struct AddressedSession {
        /// The client whose session the server confirmed.
        let client: TriliumClient
        let address: ServerAddress
        /// The Internal URL was tried first and couldn't be reached.
        let internalAddressFailed: Bool
    }

    /// Restores the session on the first of `addresses` that answers (`ServerAddressChooser`). `client` is used for
    /// the address it is already on; `makeClient` builds one for any other. Only the Internal URL falls through to
    /// the next address, and only when it can't be reached (`APIError.isServerOutOfReach`): a refused session is
    /// thrown as it is. With one address this is `restore(client, timeout)` and nothing else.
    static func restoreSession(
        trying addresses: [ServerAddress],
        startingWith client: TriliumClient,
        timeout: TimeInterval,
        makeClient: (URL) async -> TriliumClient,
        restore: (TriliumClient, TimeInterval) async throws -> Void
    ) async throws -> AddressedSession {
        guard !addresses.isEmpty else {
            try await restore(client, timeout)
            let address = ServerAddress(url: client.baseURL, kind: .external)
            return AddressedSession(client: client, address: address, internalAddressFailed: false)
        }
        var internalFailed = false
        for (index, address) in addresses.enumerated() {
            let isLast = index == addresses.count - 1
            let candidate = client.baseURL == address.url ? client : await makeClient(address.url)
            do {
                try await restore(candidate, isLast ? timeout : internalAddressCheckSeconds)
                return AddressedSession(client: candidate, address: address, internalAddressFailed: internalFailed)
            } catch {
                let apiError = APIError.from(error)
                guard !isLast, address.kind == .internal, apiError.isServerOutOfReach else { throw error }
                Log.auth.info("Internal URL didn't answer (\(apiError.localizedDescription, privacy: .public)); trying the External URL")
                internalFailed = true
            }
        }
        throw APIError.invalidURL
    }

    /// Stores `client`'s cookies as the profile's login, but only while they carry the session the server confirmed
    /// as signed in. Otherwise the stored login is left alone: replacing it with a jar that lost its `trilium.sid`, or
    /// holds an anonymous one, is what sent a relaunch to the server login page.
    static func saveSessionCookies(
        of client: TriliumClient,
        profileId: String,
        reason: String,
        keychain: KeychainManager = .shared
    ) async {
        guard let data = await client.exportVerifiedSessionCookieData() else {
            Log.auth.info("Kept the stored login (\(reason, privacy: .public)): the cookie jar doesn't hold the confirmed session")
            return
        }
        do {
            try await keychain.saveSessionCookies(data, forServer: profileId)
        } catch {
            Log.auth.warning("Could not save the session cookies: \(error)")
        }
    }
}
