import XCTest
@testable import Trinote

final class TriliumSSOHandoffTests: XCTestCase {
    private let baseURL = URL(string: "https://trilium.example.com")!

    func testDetectsMissingHandlerMessage() {
        XCTAssertTrue(TriliumSSOHandoff.responseIndicatesMissingHandler(
            "No handler matched for custom 'trinote-sso-handoff' request."
        ))
        XCTAssertFalse(TriliumSSOHandoff.responseIndicatesMissingHandler("<html>Return to Trinote</html>"))
    }

    // MARK: What the server says about the setup

    private func problem(_ status: Int, _ contentType: String?, _ body: String) -> SSOLoginError? {
        TriliumSSOHandoff.setupProblem(status: status, contentType: contentType, body: body)
    }

    func testTriliumsAnswersNameWhatIsMissing() {
        XCTAssertEqual(
            problem(404, "text/plain; charset=utf-8", "No handler matched for custom 'trinote-sso-handoff' request."),
            .handlerMissing
        )
        XCTAssertEqual(
            problem(403, "text/html; charset=utf-8", "Backend script execution is disabled on this server."),
            .backendScriptingOff
        )
        XCTAssertEqual(
            problem(500, "text/plain; charset=utf-8", "Unexpected token '}'\n    at Script.runInContext"),
            .handlerFailed("Unexpected token '}'")
        )
        XCTAssertEqual(problem(500, "text/plain", String(repeating: "x", count: 500)), .handlerFailed(String(repeating: "x", count: 200) + "…"))
    }

    func testOtherAnswersAreLeftToSafari() {
        XCTAssertNil(problem(200, "text/html; charset=utf-8", "<html>Taking you to sign-in…</html>"))
        XCTAssertNil(problem(403, "text/html", "<html>Forbidden by the proxy</html>"))
        XCTAssertNil(problem(500, "text/html", "<html>Internal Server Error</html>"))
        XCTAssertNil(problem(502, "text/plain", "Bad Gateway"))
        XCTAssertNil(problem(401, nil, ""))
    }

    func testEachProblemHasItsOwnMessage() {
        let problems: [SSOLoginError] = [.handlerMissing, .backendScriptingOff, .handlerFailed("Unexpected token"), .handlerNeverAnswers]
        let messages = problems.compactMap(\.errorDescription)
        XCTAssertEqual(Set(messages).count, 4)
        XCTAssertTrue(messages[1].contains("backendScriptingEnabled=true"))
        XCTAssertTrue(messages[2].hasSuffix("\n\nUnexpected token"))
        XCTAssertFalse(SSOLoginError.handlerFailed("").errorDescription?.hasSuffix("\n") ?? true)
    }

    /// Answers by path; a path without an answer never gets one.
    private final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var answers: [String: (status: Int, contentType: String, body: String)] = [:]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url else { return }
            guard let answer = Self.answers[url.path] else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let response = HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: nil, headerFields: ["Content-Type": answer.contentType]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// What the check before Safari opens finds, with the server answering as `answers` says.
    @MainActor
    private func check(_ answers: [String: (status: Int, contentType: String, body: String)]) async -> SSOLoginError? {
        StubProtocol.answers = answers
        defer { StubProtocol.answers = [:] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        do {
            try await TriliumSSOSafariHandoffLoginService.verifyHandler(
                at: TriliumSSOHandoff.startURL(baseURL: baseURL, nonce: "n"),
                baseURL: baseURL,
                session: URLSession(configuration: configuration)
            )
            return nil
        } catch {
            return error as? SSOLoginError
        }
    }

    @MainActor
    func testTheCheckBeforeSafariOpens() async {
        let handoff = "/custom/trinote-sso-handoff"
        let health = "/api/health-check"
        let ready = await check([handoff: (200, "text/html", "<html></html>")])
        XCTAssertNil(ready)
        let off = await check([handoff: (403, "text/html", "Backend script execution is disabled on this server.")])
        XCTAssertEqual(off, .backendScriptingOff)

        let silentNote = await check([health: (200, "application/json", #"{"status":"ok"}"#)])
        XCTAssertEqual(silentNote, .handlerNeverAnswers)
        let silentServer = await check([:])
        XCTAssertNil(silentServer, "a server out of reach says nothing about the note")
        let signInPage = await check([health: (200, "text/html", "<html>Sign in to the proxy</html>")])
        XCTAssertNil(signInPage)
    }

    func testIsHandoffURL() {
        XCTAssertTrue(TriliumSSOHandoff.isHandoffURL(URL(string: "trinote://sso-complete?p=abc")!))
        XCTAssertFalse(TriliumSSOHandoff.isHandoffURL(URL(string: "trinote://share-import")!))
        XCTAssertFalse(TriliumSSOHandoff.isHandoffURL(URL(string: "https://example.com")!))
    }

    func testStartURLIncludesNonce() {
        let url = TriliumSSOHandoff.startURL(baseURL: baseURL, nonce: "nonce-1")
        XCTAssertEqual(url.path, "/custom/trinote-sso-handoff")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "n" })?.value, "nonce-1")
    }

    func testCookieArchiveFromQueryPayload() throws {
        let nonce = "abc-123"
        let json = """
        {"n":"\(nonce)","cookies":[{"name":"trilium.sid","value":"sid-value"},{"name":"_csrf","value":"csrf-value"}]}
        """
        let encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = URL(string: "trinote://sso-complete?p=\(encoded)")!
        let data = try TriliumSSOHandoff.cookieArchive(from: url, expectedNonce: nonce, baseURL: baseURL)
        XCTAssertFalse(data.isEmpty)
    }

    func testRejectsNonceMismatch() {
        let json = #"{"n":"other","cookies":[{"name":"trilium.sid","value":"sid-value"}]}"#
        let encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = URL(string: "trinote://sso-complete?p=\(encoded)")!
        XCTAssertThrowsError(try TriliumSSOHandoff.cookieArchive(from: url, expectedNonce: "expected", baseURL: baseURL))
    }

    func testHandlerNoteSourceMatchesDocs() throws {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let docsURL = testsDir
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/trinote-sso-handoff.js")
        let docs = try String(contentsOf: docsURL, encoding: .utf8)
        let docsBody = docs
            .split(separator: "\n", omittingEmptySubsequences: false)
            .drop(while: { $0.hasPrefix("//") || $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundled = TriliumSSOHandoff.handlerNoteSource.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(bundled, docsBody)
    }

    func testRejectsMissingSessionCookie() {
        let json = #"{"n":"n1","cookies":[{"name":"_csrf","value":"csrf-value"}]}"#
        let encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = URL(string: "trinote://sso-complete?p=\(encoded)")!
        XCTAssertThrowsError(try TriliumSSOHandoff.cookieArchive(from: url, expectedNonce: "n1", baseURL: baseURL))
    }

    /// A second sign-in's wait ends the first one (cancelled) instead of leaving it waiting forever, and gets the
    /// callback itself.
    @MainActor
    func testSecondWaitCancelsTheFirstAndReceivesTheCallback() async throws {
        SSOHandoffInbox.prepare()
        defer { SSOHandoffInbox.cancel() }
        let first = Task { @MainActor in try await SSOHandoffInbox.wait() }
        for _ in 0..<5 { await Task.yield() }
        let second = Task { @MainActor in try await SSOHandoffInbox.wait() }
        for _ in 0..<5 { await Task.yield() }

        do {
            _ = try await first.value
            XCTFail("The first wait should end when the second starts")
        } catch {
            XCTAssertEqual(error as? SSOLoginError, .cancelled)
        }

        let callback = URL(string: "trinote://sso-complete?p=abc")!
        XCTAssertTrue(SSOHandoffInbox.deliver(callback))
        let received = try await second.value
        XCTAssertEqual(received, callback)
    }
}
