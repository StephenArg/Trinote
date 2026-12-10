import Foundation
import XCTest
@testable import Trinote

/// The Run button's server calls over a stubbed network, and how their answers are read.
final class ScriptClientTests: XCTestCase {

    final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    /// A signed-in client (CSRF from `/bootstrap`) whose `/api/…` calls go to `answer`.
    private func makeClient(answer: @escaping (URLRequest) -> (Int, String)) async throws -> TriliumClient {
        StubProtocol.handler = { request in
            let path = request.url!.path
            let (status, body): (Int, String)
            if path.contains("bootstrap") {
                (status, body) = (200, #"{"csrfToken":"csrf_1","device":"mobile","triliumVersion":"0.108.0"}"#)
            } else if path.contains("api/app-info") {
                (status, body) = (200, #"{"appVersion":"0.108.0","dbVersion":242}"#)
            } else {
                (status, body) = answer(request)
            }
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let cookie = HTTPCookie(properties: [
            .domain: "trilium.test", .path: "/", .name: "appSession", .value: "s", .version: 0,
        ])!
        let client = TriliumClient(
            baseURL: URL(string: "https://trilium.test")!,
            persistedCookieData: TriliumCookieArchive.export(cookies: [cookie], for: URL(string: "https://trilium.test")!),
            cloudflareAccessCredentials: nil,
            urlSessionConfiguration: config,
            skipBootstrapWithoutOIDCSession: false
        )
        try await client.restoreSession()
        return client
    }

    private static func bodyText(_ request: URLRequest) -> String {
        if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return String(decoding: data, as: UTF8.self)
    }

    func testRunBackendScriptPostsWithCsrfAndReadsTheResult() async throws {
        nonisolated(unsafe) var seen: URLRequest?
        let client = try await makeClient { request in
            seen = request
            return (200, #"{"executionResult":{"count":3,"names":["a","b"]}}"#)
        }
        let result = try await client.runBackendScript(noteId: "abc123")
        XCTAssertEqual(seen?.httpMethod, "POST")
        XCTAssertEqual(seen?.url?.path, "/api/script/run/abc123")
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "x-csrf-token"), "csrf_1")
        XCTAssertEqual(result, .object(["count": .int(3), "names": .array([.string("a"), .string("b")])]))
    }

    func testRunBackendScriptWithoutAResultIsNil() async throws {
        let client = try await makeClient { _ in (200, "{}") }
        let result = try await client.runBackendScript(noteId: "abc123")
        XCTAssertNil(result)
    }

    func testBackendScriptFailureCarriesTheServersMessage() async throws {
        let client = try await makeClient { _ in
            (500, #"{"message":"Load of script note \"Test\" (abc123) failed with: boom","noteId":"abc123"}"#)
        }
        do {
            _ = try await client.runBackendScript(noteId: "abc123")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(ScriptRunSession.message(for: error), #"Load of script note "Test" (abc123) failed with: boom"#)
        }
    }

    func testExecuteScriptSendsTriliumsBodyAndRejectsAFailure() async throws {
        nonisolated(unsafe) var body = ""
        let client = try await makeClient { request in
            body = Self.bodyText(request)
            return (200, #"{"success":false,"error":"ReferenceError: x is not defined"}"#)
        }
        let request = ScriptExecRequest(
            script: "() => x", params: [.int(1)], startNoteId: "s1", currentNoteId: "c1",
            originEntityName: nil, originEntityId: nil, transactional: true
        )
        do {
            _ = try await client.executeScript(request)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(ScriptRunSession.message(for: error), "ReferenceError: x is not defined")
        }
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        XCTAssertEqual(sent["script"] as? String, "() => x")
        XCTAssertEqual(sent["startNoteId"] as? String, "s1")
        XCTAssertEqual(sent["currentNoteId"] as? String, "c1")
        XCTAssertEqual(sent["transactional"] as? Bool, true)
        XCTAssertEqual(sent["params"] as? [Int], [1])
    }

    func testScriptBundleIsReadAndAnEmptyAnswerMeansNone() async throws {
        let bundleClient = try await makeClient { _ in
            (200, #"{"script":"return 1","html":"","noteId":"n1","allNoteIds":["n1","m1"]}"#)
        }
        let bundle = try await bundleClient.getScriptBundle(noteId: "n1")
        XCTAssertEqual(bundle, ScriptBundle(script: "return 1", html: "", noteId: "n1", allNoteIds: ["n1", "m1"]))

        let emptyClient = try await makeClient { _ in (204, "") }
        let none = try await emptyClient.getScriptBundle(noteId: "n1")
        XCTAssertNil(none)
    }

    func testSQLConsoleKeepsColumnOrderAndReadsStatements() async throws {
        let client = try await makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/sql/execute/sql1")
            return (200, #"{"success":true,"results":[[{"zeta":1,"alpha":"x","mid":null},{"zeta":2,"alpha":"y","mid":1.5}],{"changes":2,"lastInsertRowid":7},[]]}"#)
        }
        let results = try await client.executeSQLConsole(noteId: "sql1")
        XCTAssertEqual(results, [
            .rows(columns: ["zeta", "alpha", "mid"], rows: [
                [.int(1), .string("x"), .null],
                [.int(2), .string("y"), .double(1.5)],
            ]),
            .statement(.object(["changes": .int(2), "lastInsertRowid": .int(7)])),
            .rows(columns: [], rows: []),
        ])
        XCTAssertEqual(ScriptRunSession.tabSeparated(results[0]), "zeta\talpha\tmid\n1\tx\tNULL\n2\ty\t1.5")
    }

    func testSQLErrorIsRejectedWithSQLitesMessage() throws {
        XCTAssertThrowsError(try SQLConsoleResult.parse(Data(#"{"success":false,"error":"no such table: nope"}"#.utf8))) { error in
            XCTAssertEqual(ScriptRunSession.message(for: error), "no such table: nope")
        }
    }

    func testCalendarNoteUsesTriliumsSpecialNotesRoute() async throws {
        nonisolated(unsafe) var path = ""
        let client = try await makeClient { request in
            path = request.url!.path
            return (200, #"{"noteId":"wk50","title":"Week 50","type":"text"}"#)
        }
        let note = try await client.getCalendarNote(kind: .week, value: "2026-W50")
        XCTAssertEqual(path, "/api/special-notes/weeks/2026-W50")
        XCTAssertEqual(note.noteId, "wk50")
        XCTAssertEqual(note.title, "Week 50")
    }
}
