import Foundation
import UIKit

/// Opens Safari for WebAuthn / Face ID, then imports the session from `trinote://sso-complete`.
@MainActor
final class TriliumSSOSafariHandoffLoginService {
    private let baseURL: URL
    private let cloudflareAccessCredentials: CloudflareAccessCredentials?
    private var nonce: String?

    init(baseURL: URL, cloudflareAccessCredentials: CloudflareAccessCredentials?) {
        self.baseURL = baseURL
        self.cloudflareAccessCredentials = cloudflareAccessCredentials
    }

    func performLogin() async throws -> Data {
        let nonce = UUID().uuidString
        self.nonce = nonce
        SSOHandoffInbox.prepare()

        let startURL = TriliumSSOHandoff.startURL(baseURL: baseURL, nonce: nonce)
        try await Self.verifyHandler(at: startURL, baseURL: baseURL)

        let opened = await UIApplication.shared.open(startURL)
        guard opened else { throw SSOLoginError.invalidURL }

        let callback = try await SSOHandoffInbox.wait()
        let cookieData = try TriliumSSOHandoff.cookieArchive(
            from: callback,
            expectedNonce: nonce,
            baseURL: baseURL
        )

        do {
            try await TriliumSSOSessionProbe.validateSession(
                cookieData: cookieData,
                baseURL: baseURL,
                cloudflareAccessCredentials: cloudflareAccessCredentials
            )
        } catch {
            if Self.isRedirectLoop(error) {
                throw SSOLoginError.redirectLoop
            }
            if let apiError = error as? APIError, apiError.isAuthError {
                throw SSOLoginError.staleSafariSession
            }
            throw error
        }
        return cookieData
    }

    func cancel() {
        SSOHandoffInbox.cancel()
    }

    func reopenSafari() {
        guard let nonce else { return }
        let startURL = TriliumSSOHandoff.startURL(baseURL: baseURL, nonce: nonce)
        Task { await UIApplication.shared.open(startURL) }
    }

    private static func isRedirectLoop(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorHTTPTooManyRedirects
    }

    /// Asks for the handoff page once before Safari does, to say what is missing on the server rather than leave the
    /// person with a bare line of text or an empty page there. What it can't judge is left to Safari.
    static func verifyHandler(
        at url: URL,
        baseURL: URL,
        session: URLSession = .shared,
        timeout: TimeInterval = 15
    ) async throws {
        do {
            let (data, response) = try await session.data(for: preflightRequest(url, timeout: timeout))
            guard let response = response as? HTTPURLResponse, !(300...399).contains(response.statusCode) else { return }
            if let problem = TriliumSSOHandoff.setupProblem(
                status: response.statusCode,
                contentType: response.value(forHTTPHeaderField: "Content-Type"),
                body: String(data: data, encoding: .utf8) ?? ""
            ) {
                throw problem
            }
        } catch let error as SSOLoginError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            // Trilium never answers for a note with the label that isn't a backend script. A server that is slow or
            // out of reach doesn't answer its health check either.
            if await isHealthy(baseURL: baseURL, session: session, timeout: timeout) {
                throw SSOLoginError.handlerNeverAnswers
            }
            Log.auth.debug("SSO handoff preflight skipped: the server didn't answer in time")
        } catch {
            if isRedirectLoop(error) { return }
            Log.auth.debug("SSO handoff preflight skipped: \(error.localizedDescription)")
        }
    }

    private static func isHealthy(baseURL: URL, session: URLSession, timeout: TimeInterval) async -> Bool {
        let url = baseURL.appendingPathComponent("api").appendingPathComponent("health-check")
        guard let (data, response) = try? await session.data(for: preflightRequest(url, timeout: min(timeout, 5))) else { return false }
        return TriliumSSOHandoff.isHealthy(status: (response as? HTTPURLResponse)?.statusCode ?? -1, body: data)
    }

    private static func preflightRequest(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        return request
    }
}
