import XCTest
@testable import Trinote

/// Runs real scripts in `script-runner.html` (a hidden web view, one Web Worker per run): JavaScript, Python
/// (MicroPython), Lua, Stop on endless loops, and a Trilium frontend bundle in the server's own format.
@MainActor
final class ScriptRunnerTests: XCTestCase {

    private struct Outcome {
        var output: [(ScriptOutputStream, String)] = []
        var end: ScriptRunEvent?
        var apiCalls: [String] = []

        var stdout: String { output.filter { $0.0 == .stdout }.map(\.1).joined() }
        var stderr: String { output.filter { $0.0 == .stderr }.map(\.1).joined() }
        func text(_ stream: ScriptOutputStream) -> String { output.filter { $0.0 == stream }.map(\.1).joined() }
    }

    /// Runs `request` to its end, answering frontend `api` calls with `answer`.
    private func run(
        _ request: ScriptRunRequest,
        timeout: Duration = .seconds(30),
        stopAfter: Duration? = nil,
        answer: ((String, JSONValue) -> Result<JSONValue, Error>)? = nil
    ) async throws -> Outcome {
        let runner = ScriptRunner.shared
        let started = runner.run(request)
        if let stopAfter {
            Task { @MainActor in
                try? await Task.sleep(for: stopAfter)
                runner.stop(started.id)
            }
        }
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { runner.stop(started.id) }
        }
        defer { watchdog.cancel() }
        var outcome = Outcome()
        for await event in started.events {
            switch event {
            case .output(let stream, let text):
                outcome.output.append((stream, text))
            case .apiCall(let callId, let name, let args):
                outcome.apiCalls.append(name)
                let result = answer?(name, args) ?? .failure(APIError.rejected("no answer"))
                runner.reply(runId: started.id, callId: callId, result: result)
            case .truncated:
                break
            case .finished, .failed, .stopped:
                outcome.end = event
            }
        }
        return outcome
    }

    // MARK: JavaScript

    func testJavaScriptPrintsAndReturnsItsLastValue() async throws {
        let outcome = try await run(ScriptRunRequest(
            language: "javascript",
            code: "console.log('hi', 1 + 1, {a: [1, 2]});\nconsole.error('careful');\nconst x = {b: true};\nx"
        ))
        XCTAssertEqual(outcome.stdout, "hi 2 {\"a\":[1,2]}\n")
        XCTAssertEqual(outcome.stderr, "careful\n")
        XCTAssertEqual(outcome.end, .finished(returned: "{\n  \"b\": true\n}"))
    }

    func testJavaScriptTopLevelAwaitAndTimers() async throws {
        let outcome = try await run(ScriptRunRequest(
            language: "javascript",
            code: "await new Promise(r => setTimeout(r, 10));\nsetTimeout(() => console.log('later'), 30);\nconsole.log('now');\nreturn 5;"
        ))
        XCTAssertEqual(outcome.stdout, "now\nlater\n")
        XCTAssertEqual(outcome.end, .finished(returned: "5"))
    }

    func testJavaScriptErrorNamesItsLine() async throws {
        let outcome = try await run(ScriptRunRequest(language: "javascript", code: "let a = 1;\nnull.x;\n"))
        guard case .failed(let message) = outcome.end else { return XCTFail("expected failure, got \(String(describing: outcome.end))") }
        XCTAssertTrue(message.hasPrefix("TypeError:"), message)
        XCTAssertTrue(message.contains("line 2"), message)
    }

    func testJavaScriptPromptReadsInput() async throws {
        let outcome = try await run(ScriptRunRequest(
            language: "javascript",
            code: "const name = prompt('Name?');\nconsole.log('hello ' + name);\nprompt('More?')",
            input: "Ada\n"
        ))
        XCTAssertEqual(outcome.stdout, "Name? Ada\nhello Ada\nMore? \n")
        XCTAssertEqual(outcome.end, .finished(returned: "null"))
    }

    func testStopEndsAnEndlessJavaScriptLoop() async throws {
        let outcome = try await run(
            ScriptRunRequest(language: "javascript", code: "console.log('start');\nwhile (true) {}"),
            stopAfter: .milliseconds(800)
        )
        XCTAssertEqual(outcome.stdout, "start\n")
        XCTAssertEqual(outcome.end, .stopped)
    }

    // MARK: Python

    func testPythonPrintsReadsInputAndFlushesTheLastLine() async throws {
        let outcome = try await run(ScriptRunRequest(
            language: "python",
            code: "import json, math\nname = input('Name? ')\nn = int(input())\nprint('hello', name, n * 2)\nprint(json.dumps({'pi': round(math.pi, 2)}), end='')",
            input: "Ada\n21"
        ))
        XCTAssertEqual(outcome.stdout, "Name? Ada\n21\nhello Ada 42\n{\"pi\": 3.14}")
        XCTAssertEqual(outcome.end, .finished(returned: nil))
    }

    func testPythonTracebackNamesTheLineAndHidesTheInputHelper() async throws {
        let outcome = try await run(ScriptRunRequest(language: "python", code: "x = input()\ndef f():\n    return 1 / 0\nf()\n", input: "1"))
        guard case .failed(let message) = outcome.end else { return XCTFail("expected failure, got \(String(describing: outcome.end))") }
        XCTAssertTrue(message.contains("line 4"), message)
        XCTAssertTrue(message.hasSuffix("ZeroDivisionError: divide by zero"), message)

        let noInput = try await run(ScriptRunRequest(language: "python", code: "input('Name? ')"))
        guard case .failed(let eof) = noInput.end else { return XCTFail("expected failure") }
        XCTAssertTrue(eof.contains("EOFError"), eof)
        XCTAssertFalse(eof.contains("_trinote_input"), eof)
    }

    func testStopEndsAnEndlessPythonLoop() async throws {
        let outcome = try await run(
            ScriptRunRequest(language: "python", code: "print('start')\nwhile True:\n    pass\n"),
            stopAfter: .seconds(2)
        )
        XCTAssertEqual(outcome.stdout, "start\n")
        XCTAssertEqual(outcome.end, .stopped)
    }

    // MARK: Lua

    func testLuaPrintsReadsInputAndReturns() async throws {
        let outcome = try await run(ScriptRunRequest(
            language: "lua",
            code: "io.write('Name? ')\nlocal name = io.read()\nprint('hello', name, _VERSION)\nreturn 6 * 7",
            input: "Ada"
        ))
        XCTAssertEqual(outcome.stdout, "Name? Ada\nhello\tAda\tLua 5.4\n")
        XCTAssertEqual(outcome.end, .finished(returned: "42"))
    }

    func testLuaErrorNamesTheLine() async throws {
        let outcome = try await run(ScriptRunRequest(language: "lua", code: "local function f()\n  error('boom')\nend\nf()"))
        guard case .failed(let message) = outcome.end else { return XCTFail("expected failure, got \(String(describing: outcome.end))") }
        XCTAssertTrue(message.contains("note:2: boom"), message)
    }

    // MARK: Trilium frontend

    /// One module of a bundle, as `getScriptBundle` (trilium-core `services/script.ts`) writes it for a frontend script.
    private static func bundleModule(noteId: String, title: String, content: String, root: Bool, modules: [(String, String)]) -> String {
        let moduleNames = modules.map(\.1).map { ", \($0)" }.joined()
        let moduleIds = "[" + modules.map { "\"\($0.0)\"" }.joined(separator: ",") + "]"
        let moduleExports = modules.map { ", apiContext.modules['\($0.0)'].exports" }.joined()
        return """

        apiContext.modules['\(noteId)'] = { exports: {} };
        \(root ? "return " : "")await ((async function(exports, module, require, api\(moduleNames)) {
        try {
        \(content);
        } catch (e) { throw Object.assign(new Error("Load of script note \\"\(title)\\" (\(noteId)) failed with: " + e.message, { cause: e }), { scriptNoteId: "\(noteId)" }); }
        for (const exportKey in exports) module.exports[exportKey] = exports[exportKey];
        return module.exports;
        }).call({}, {}, apiContext.modules['\(noteId)'], apiContext.require(\(moduleIds)), apiContext.apis['\(noteId)']\(moduleExports)));

        """
    }

    private static func frontendRequest(main: String, isStrict: Bool = false) throws -> ScriptRunRequest {
        let script = bundleModule(noteId: "help1", title: "helper", content: "module.exports = { double: (x) => x * 2 }", root: false, modules: [])
            + bundleModule(noteId: "main1", title: "Main", content: main, root: true, modules: [("help1", "helper")])
        let bundle: JSONValue = .object([
            "script": .string(script),
            "html": .string(""),
            "noteId": .string("main1"),
            "allNoteIds": .array([.string("main1"), .string("help1")]),
        ])
        func note(_ id: String, _ title: String) -> JSONValue {
            .object([
                "noteId": .string(id), "title": .string(title), "type": .string("code"),
                "mime": .string("application/javascript;env=frontend"),
                "attributes": .array([]), "childNoteIds": .array([]), "parentNoteIds": .array([.string("root")]),
            ])
        }
        let context: JSONValue = .object([
            "notes": .object(["main1": note("main1", "Main"), "help1": note("help1", "helper")]),
            "options": .object(["backendScriptingEnabled": .bool(true), "sqlConsoleEnabled": .bool(false)]),
            "isStrict": .bool(isStrict),
        ])
        return ScriptRunRequest(language: "trilium-frontend", code: "", bundleJSON: bundle.jsonText, contextJSON: context.jsonText)
    }

    func testFrontendBundleRunsWithModulesAndTheApi() async throws {
        let request = try Self.frontendRequest(main: """
        api.showMessage('double ' + helper.double(21));
        const other = await api.getNote('other1');
        api.log('found', other.title, other.getLabelValue('color'), api.isSqlConsoleEnabled());
        api.log(api.dayjs('2026-12-10').format('D MMM YYYY'));
        return api.startNote.title
        """)
        let outcome = try await run(request) { name, args in
            XCTAssertEqual(name, "getNotes")
            XCTAssertEqual(args["noteIds"], .array([.string("other1")]))
            return .success(.array([.object([
                "noteId": .string("other1"), "title": .string("Other"), "type": .string("text"), "mime": .string("text/html"),
                "attributes": .array([.object(["type": .string("label"), "name": .string("color"), "value": .string("red")])]),
            ])]))
        }
        XCTAssertEqual(outcome.text(.message), "double 42\n")
        XCTAssertEqual(outcome.text(.log), "found Other red false\n10 Dec 2026\n")
        XCTAssertEqual(outcome.apiCalls, ["getNotes"])
        XCTAssertEqual(outcome.end, .finished(returned: "Main"))
    }

    func testFrontendScriptChangesLabelsAndSeesTheNewValue() async throws {
        let request = try Self.frontendRequest(main: """
        await api.setLabel('main1', 'status', 'done');
        api.log(api.startNote.getLabelValue('status'), api.currentNote.hasLabel('status'));
        await api.removeRelation('main1', 'target', 'abc');
        try { await api.setLabel('main1', '#status'); } catch (e) { api.log('refused'); }
        """)
        var changes: [JSONValue] = []
        let outcome = try await run(request) { name, args in
            XCTAssertEqual(name, "changeAttribute")
            changes.append(args)
            return .success(.object([
                "noteId": .string("main1"), "title": .string("Main"), "type": .string("code"), "mime": .string(""),
                "attributes": .array([.object(["type": .string("label"), "name": .string("status"), "value": .string("done")])]),
            ]))
        }
        XCTAssertEqual(outcome.text(.log), "done true\nrefused\n")
        XCTAssertEqual(changes, [
            .object(["noteId": .string("main1"), "type": .string("label"), "name": .string("status"), "value": .string("done")]),
            .object(["noteId": .string("main1"), "type": .string("relation"), "name": .string("target"), "isRemoved": .bool(true), "value": .string("abc")]),
        ])
    }

    func testFrontendScriptRemindersAndNotifications() async throws {
        let request = try Self.frontendRequest(main: """
        const made = await api.createReminder('main1', { startDate: '2027-01-02', startTime: '09:00' });
        api.log(await api.removeReminder(made));
        const card = await api.notifications.create({ title: 'Hi' });
        await api.notifications.update(card, { title: 'Bye' });
        await api.notifications.dismiss('card1');
        const work = api.notifications.createTransientNotification({ title: 'Working', progress: 0 });
        work.setProgress(0.5);
        work.setProgress(1);
        """)
        var calls: [(String, JSONValue)] = []
        let outcome = try await run(request) { name, args in
            calls.append((name, args))
            switch name {
            case "createReminder": return .success(.object(["definition": .string("reminder:main1@x")]))
            case "removeReminder": return .success(.bool(true))
            case "createNotification": return .success(.object(["id": .string("card1"), "revision": .string("r1")]))
            case "putTransientNotification": return .success(.string("token"))
            default: return .success(.null)
            }
        }
        XCTAssertEqual(outcome.end, .finished(returned: nil))
        XCTAssertEqual(outcome.text(.log), "true\n")
        XCTAssertEqual(calls.map(\.0).prefix(5), ["createReminder", "removeReminder", "createNotification", "updateNotification", "dismissNotification"])
        XCTAssertEqual(calls[1].1["definition"], .string("reminder:main1@x"))
        XCTAssertEqual(calls[3].1["revision"], .string("r1"))
        // The run waits for the last state of the notification, and quick changes go out as one.
        let sent = calls.filter { $0.0 == "putTransientNotification" }.map(\.1)
        XCTAssertLessThanOrEqual(sent.count, 2)
        XCTAssertEqual(sent.last?["notification"]?["progress"], .int(1))
    }

    func testFrontendScriptsRunInStrictModeOnlyWhereTriliumDoes() async throws {
        let sloppy = try await run(Self.frontendRequest(main: "undeclared = 5; api.log(undeclared);"))
        XCTAssertEqual(sloppy.text(.log), "5\n")
        let strict = try await run(Self.frontendRequest(main: "undeclared = 5; api.log(undeclared);", isStrict: true))
        guard case .failed(let message) = strict.end else { return XCTFail("expected failure") }
        XCTAssertTrue(message.contains("undeclared"), message)
    }

    func testFrontendScriptGetsAClearErrorForUnavailableApi() async throws {
        let request = try Self.frontendRequest(main: "api.addButtonToToolbar({ title: 'x' })")
        let outcome = try await run(request)
        guard case .failed(let message) = outcome.end else { return XCTFail("expected failure, got \(String(describing: outcome.end))") }
        XCTAssertTrue(message.contains("api.addButtonToToolbar isn't available in Trinote"), message)
    }

    func testFrontendRunOnBackendFailureReachesTheScript() async throws {
        let request = try Self.frontendRequest(main: """
        try { await api.runOnBackend(() => 1, []); } catch (e) { api.log('caught ' + e.message); }
        """)
        let outcome = try await run(request) { name, args in
            XCTAssertEqual(name, "runOnBackend")
            XCTAssertEqual(args["script"], .string("() => 1"))
            return .failure(APIError.rejected("scripting is off"))
        }
        XCTAssertEqual(outcome.text(.log), "caught scripting is off\n")
        XCTAssertEqual(outcome.end, .finished(returned: nil))
    }
}
