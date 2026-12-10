import XCTest
@testable import Trinote

/// The run session's rules: what needs the server, the server's script switches, results, failures and backend
/// `api.log` lines.
@MainActor
final class ScriptRunSessionTests: XCTestCase {

    private final class Calls {
        var syncs = 0
        var prepared = 0
    }

    private func note(mime: String) -> NoteItem {
        NoteItem(
            noteId: "script1", title: "Script", type: .code, mime: mime, isProtected: false,
            dateCreated: "", dateModified: "", parentNoteIds: ["root"], childNoteIds: [], parentBranchIds: [], childBranchIds: [],
            attributes: []
        )
    }

    private func session(
        mime: String,
        client: MockTriliumClient?,
        online: Bool = true,
        source: String = "",
        prepareProblem: String? = nil,
        calls: Calls = Calls()
    ) -> ScriptRunSession {
        let note = note(mime: mime)
        let environment = ScriptRunEnvironment(
            client: { client },
            isOnline: { online },
            source: { source },
            serverNoteId: { note.noteId },
            prepareServerCopy: {
                calls.prepared += 1
                return prepareProblem
            },
            notePath: { "root/\(note.noteId)" },
            sync: { calls.syncs += 1 }
        )
        return ScriptRunSession(kind: ScriptRunKind.forNote(note)!, note: note, environment: environment)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, seconds: Double = 20) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func runToEnd(_ session: ScriptRunSession) async {
        session.start()
        await waitUntil { !session.isRunning }
    }

    func testTriliumScriptsDontRunOffline() async {
        let client = MockTriliumClient()
        for mime in ["application/javascript;env=backend", "application/javascript;env=frontend", "text/x-sqlite;schema=trilium"] {
            let calls = Calls()
            let session = session(mime: mime, client: client, online: false, calls: calls)
            await runToEnd(session)
            XCTAssertEqual(session.state, .notRun, mime)
            XCTAssertEqual(session.notice, ScriptRunSession.needsServerMessage, mime)
            XCTAssertEqual(calls.prepared, 0, mime)
        }
        let backendCalls = await client.runBackendScriptCalls
        XCTAssertEqual(backendCalls, [])
    }

    func testUnsentChangesStopAServerRun() async {
        let client = MockTriliumClient()
        let session = session(mime: "application/javascript;env=backend", client: client, prepareProblem: "not yet")
        await runToEnd(session)
        XCTAssertEqual(session.state, .notRun)
        XCTAssertEqual(session.notice, "not yet")
        let backendCalls = await client.runBackendScriptCalls
        XCTAssertEqual(backendCalls, [])
    }

    func testServerSwitchesTurnedOffExplainInsteadOfCalling() async {
        let client = MockTriliumClient()
        await client.setOptionsResult(.success(TriliumOptionsResponse(values: ["backendScriptingEnabled": "false", "sqlConsoleEnabled": "false"])))

        let backend = session(mime: "application/javascript;env=backend", client: client)
        await runToEnd(backend)
        XCTAssertEqual(backend.state, .notRun)
        XCTAssertEqual(backend.notice, ScriptRunSession.backendScriptingOffMessage)

        let sql = session(mime: "text/x-sqlite;schema=trilium", client: client)
        await runToEnd(sql)
        XCTAssertEqual(sql.notice, ScriptRunSession.sqlConsoleOffMessage)

        let backendCalls = await client.runBackendScriptCalls
        let sqlCalls = await client.executeSQLConsoleCalls
        XCTAssertEqual(backendCalls, [])
        XCTAssertEqual(sqlCalls, [])
    }

    func testBackendRunShowsItsResultAndLogLinesThenPulls() async {
        let client = MockTriliumClient()
        await client.setOptionsResult(.success(TriliumOptionsResponse(values: ["backendScriptingEnabled": "true"])))
        await client.setRunBackendScriptResult(.success(.object(["done": .bool(true)])))
        let calls = Calls()
        let session = session(mime: "application/javascript;env=backend", client: client, calls: calls)
        session.start()
        await waitUntil { session.state == .running }
        // Lines arrive over the WebSocket, possibly after the server's reply.
        ScriptLogCenter.shared.deliver(noteId: "script1", lines: ["first", "second"])
        ScriptLogCenter.shared.deliver(noteId: "someoneElse", lines: ["not ours"])
        await waitUntil { !session.isRunning }
        XCTAssertEqual(session.state, .finished)
        XCTAssertEqual(session.returned, "{\n  \"done\" : true\n}")
        XCTAssertEqual(session.pieces.map(\.text), ["first\nsecond\n"])
        XCTAssertEqual(session.pieces.map(\.stream), [.log])
        await waitUntil { calls.syncs > 0 }
        XCTAssertEqual(calls.syncs, 1)
        XCTAssertEqual(calls.prepared, 1)
    }

    func testBackendFailureShowsTheServersMessage() async {
        let client = MockTriliumClient()
        await client.setRunBackendScriptResult(.failure(APIError.serverError(statusCode: 500, message: "boom")))
        let session = session(mime: "application/javascript;env=backend", client: client)
        await runToEnd(session)
        XCTAssertEqual(session.state, .failed)
        XCTAssertEqual(session.failure, "boom")
    }

    func testSQLResultsAreKept() async {
        let client = MockTriliumClient()
        let table = SQLConsoleResult.rows(columns: ["n"], rows: [[.int(1)]])
        await client.setExecuteSQLConsoleResult(.success([table]))
        let session = session(mime: "text/x-sqlite;schema=trilium", client: client)
        await runToEnd(session)
        XCTAssertEqual(session.state, .finished)
        XCTAssertEqual(session.sqlResults, [table])
        XCTAssertTrue(session.transcript.contains("n\n1"))
    }

    func testJavaScriptRunsOnTheDeviceWithoutAServer() async {
        let session = session(mime: "text/javascript", client: nil, online: false, source: "console.log('hi'); 6 * 7")
        await runToEnd(session)
        XCTAssertEqual(session.state, .finished)
        XCTAssertEqual(session.pieces.map(\.text).joined(), "hi\n")
        XCTAssertEqual(session.returned, "42")
    }

    func testAFailureWithCurlyQuotesInTheCodeSaysSo() async {
        let curly = session(mime: "text/x-python", client: nil, online: false, source: "what = “pizza”\nprint(what)")
        await runToEnd(curly)
        XCTAssertEqual(curly.state, .failed)
        XCTAssertEqual(curly.hint, ScriptRunSession.curlyPunctuationHint)

        let straight = session(mime: "text/x-python", client: nil, online: false, source: "print(what)")
        await runToEnd(straight)
        XCTAssertEqual(straight.state, .failed)
        XCTAssertNil(straight.hint, "no curly quotes, no hint")

        let fine = session(mime: "text/x-python", client: nil, online: false, source: "print(\"“quoted”\")")
        await runToEnd(fine)
        XCTAssertEqual(fine.state, .finished)
        XCTAssertNil(fine.hint, "a run that works needs no hint")
        XCTAssertTrue(ScriptRunSession.hasCurlyPunctuation("-- a — b"))
        XCTAssertFalse(ScriptRunSession.hasCurlyPunctuation("-- \"a\" 'b'"))
    }

    func testStopEndsAnOnDeviceRun() async {
        let session = session(mime: "text/x-lua", client: nil, online: false, source: "while true do end")
        session.start()
        await waitUntil { session.state == .running }
        try? await Task.sleep(for: .milliseconds(500))
        session.stop()
        await waitUntil { !session.isRunning }
        XCTAssertEqual(session.state, .stopped)
    }

    func testWebSocketLogMessagesAreRead() {
        let parsed = TriliumWebSocketConnection.apiLogMessages(from: [
            "type": "api-log-messages", "noteId": "n1", "messages": ["a", 2, ["k": "v"]],
        ])
        XCTAssertEqual(parsed?.noteId, "n1")
        XCTAssertEqual(parsed?.lines, ["a", "2", #"{"k":"v"}"#])
        XCTAssertNil(TriliumWebSocketConnection.apiLogMessages(from: ["type": "api-log-messages", "messages": ["a"]]))
        XCTAssertNil(TriliumWebSocketConnection.apiLogMessages(from: ["type": "frontend-update"]))
    }
}
