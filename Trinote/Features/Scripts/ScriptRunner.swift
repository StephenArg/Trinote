import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Run values

/// Where a piece of a run's output came from.
enum ScriptOutputStream: String, Sendable {
    /// Printed output (`print`, `console.log`).
    case stdout
    /// Errors and warnings (`console.error`, Python's stderr, `api.showError`).
    case stderr
    /// `api.log` lines of a Trilium script.
    case log
    /// `api.showMessage` of a Trilium frontend script.
    case message
}

/// What a running script reports, in order; `finished`, `failed` and `stopped` end the stream.
enum ScriptRunEvent: Sendable, Equatable {
    case output(ScriptOutputStream, String)
    /// The output reached the runner's limit; the rest isn't shown.
    case truncated
    /// A Trilium frontend script called `api.<name>`; answer with `ScriptRunner.reply`.
    case apiCall(callId: Int, name: String, args: JSONValue)
    /// `returned` is the script's result as text, when it had one.
    case finished(returned: String?)
    case failed(String)
    case stopped
}

/// What to run in the runner's worker.
struct ScriptRunRequest: Sendable, Equatable {
    /// `ScriptRunKind.workerLanguage`.
    var language: String
    var code: String
    /// Lines for `input()`, `io.read()` and `prompt()`.
    var input: String = ""
    /// A Trilium frontend bundle (`POST /api/script/bundle/:noteId`) as JSON.
    var bundleJSON: String?
    /// The frontend `api`'s notes and server options as JSON (`ScriptAPIBridge.context`).
    var contextJSON: String?
}

/// A started run: its id (for `stop` and `reply`) and its events.
struct ScriptRun: Sendable {
    let id: String
    let events: AsyncStream<ScriptRunEvent>
}

// MARK: - Hidden host

/// Invisible container that keeps `ScriptRunner`'s web view in the window hierarchy, so iOS doesn't treat its
/// page as hidden and slow its timers. The web view is only made when a script first runs.
struct ScriptRunnerHost: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        ScriptRunner.shared.attach(host: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        ScriptRunner.shared.attach(host: uiView)
    }
}

// MARK: - Runner

/// Runs JavaScript, Python (MicroPython), Lua and Trilium frontend scripts in `script-runner.html`, one fresh Web
/// Worker per run, so Stop ends any script and nothing from one run reaches the next.
///
/// The hidden web view is made by the first run and removed `idleTeardownDelay` after the last one or on a memory
/// warning, like `MermaidRenderer`'s. Each runtime's files (`vendor/script-runtimes`) are handed to the page the first
/// time a run needs them, as text and base64: the worker never fetches a `file://` address.
@MainActor
final class ScriptRunner: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = ScriptRunner()

    static let idleTeardownDelay: Duration = .seconds(120)

    /// The runtime files in `vendor/script-runtimes`, by the name the page asks for.
    private static let runtimeFiles: [String: (script: String, wasm: String?)] = [
        "micropython": ("micropython.js", "micropython.wasm"),
        "wasmoon": ("wasmoon.js", "wasmoon.wasm"),
        "dayjs": ("dayjs.min.js", nil),
    ]

    private weak var host: UIView?
    private var webView: WKWebView?
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private var runs: [String: AsyncStream<ScriptRunEvent>.Continuation] = [:]
    private var idleTeardownTask: Task<Void, Never>?
    private var memoryWarningObserver: NSObjectProtocol?

    private override init() {
        super.init()
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.runs.isEmpty else { return }
                self.tearDownWebView()
            }
        }
    }

    /// Whether any run is going.
    var hasRuns: Bool { !runs.isEmpty }

    func attach(host: UIView) {
        self.host = host
        if let webView, webView.superview !== host {
            place(webView, in: host)
        }
    }

    // MARK: Running

    /// Starts a run. Its events end with `finished`, `failed` or `stopped`; ending the stream early (cancelling the
    /// task that reads it) stops the script.
    func run(_ request: ScriptRunRequest) -> ScriptRun {
        let runId = UUID().uuidString
        let (events, continuation) = AsyncStream.makeStream(of: ScriptRunEvent.self, bufferingPolicy: .unbounded)
        runs[runId] = continuation
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        continuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { @MainActor in self?.stop(runId) }
        }
        Task { await self.start(runId, request) }
        return ScriptRun(id: runId, events: events)
    }

    /// Ends a run; a script on the device stops at once.
    func stop(_ runId: String) {
        guard runs[runId] != nil else { return }
        guard let webView, isReady else {
            end(runId, with: .stopped)
            return
        }
        webView.callAsyncJavaScript(
            "return window.trinoteRunner.stop(runId);",
            arguments: ["runId": runId],
            in: nil,
            in: .page
        ) { [weak self] result in
            // `false`: the page has no such run (not started yet, or already over).
            if case .success(let value) = result, (value as? Bool) == true { return }
            Task { @MainActor in self?.end(runId, with: .stopped) }
        }
    }

    /// Answers an `apiCall` of a Trilium frontend script.
    func reply(runId: String, callId: Int, result: Result<JSONValue, Error>) {
        guard runs[runId] != nil, let webView else { return }
        let ok: Bool
        let valueText: String
        switch result {
        case .success(let value):
            ok = true
            valueText = value.jsonText
        case .failure(let error):
            ok = false
            valueText = error.localizedDescription
        }
        webView.callAsyncJavaScript(
            "return window.trinoteRunner.reply(runId, callId, ok, valueText);",
            arguments: ["runId": runId, "callId": callId, "ok": ok, "valueText": valueText],
            in: nil,
            in: .page
        ) { result in
            if case .failure(let error) = result {
                Log.ui.error("[Script] reply failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func start(_ runId: String, _ request: ScriptRunRequest) async {
        guard let webView = ensureWebView() else {
            end(runId, with: .failed(Self.couldNotStartMessage))
            return
        }
        await waitUntilReady()
        guard runs[runId] != nil else { return }
        guard isReady, self.webView === webView else {
            end(runId, with: .failed(Self.couldNotStartMessage))
            return
        }
        do {
            let missing = try await webView.callAsyncJavaScript(
                "return window.trinoteRunner.missingRuntimes(language);",
                arguments: ["language": request.language],
                contentWorld: .page
            ) as? [String] ?? []
            for name in missing {
                try await install(runtime: name, in: webView)
            }
            guard runs[runId] != nil else { return }
            var requestArgument: [String: Any] = [
                "language": request.language,
                "code": request.code,
                "input": request.input,
            ]
            if let bundle = request.bundleJSON { requestArgument["bundleJSON"] = bundle }
            if let context = request.contextJSON { requestArgument["contextJSON"] = context }
            _ = try await webView.callAsyncJavaScript(
                "return window.trinoteRunner.start(runId, request);",
                arguments: ["runId": runId, "request": requestArgument],
                contentWorld: .page
            )
        } catch {
            Log.ui.error("[Script] start failed: \(error.localizedDescription, privacy: .public)")
            end(runId, with: .failed(Self.javaScriptErrorMessage(error)))
        }
    }

    private func install(runtime name: String, in webView: WKWebView) async throws {
        guard let files = Self.runtimeFiles[name] else {
            throw ScriptRunnerError.missingRuntime(name)
        }
        let folder = Bundle.main.bundleURL.appending(path: "vendor/script-runtimes", directoryHint: .isDirectory)
        let script = try String(contentsOf: folder.appending(path: files.script), encoding: .utf8)
        var arguments: [String: Any] = ["name": name, "script": script]
        if let wasm = files.wasm {
            arguments["wasm"] = try Data(contentsOf: folder.appending(path: wasm)).base64EncodedString()
        } else {
            arguments["wasm"] = NSNull()
        }
        _ = try await webView.callAsyncJavaScript(
            "return window.trinoteRunner.installRuntime(name, script, wasm);",
            arguments: arguments,
            contentWorld: .page
        )
    }

    private func end(_ runId: String, with event: ScriptRunEvent) {
        guard let continuation = runs.removeValue(forKey: runId) else { return }
        continuation.yield(event)
        continuation.finish()
        if runs.isEmpty { scheduleIdleTeardown() }
    }

    private func endAllRuns(with message: String) {
        for runId in Array(runs.keys) {
            end(runId, with: .failed(message))
        }
    }

    // MARK: Page messages

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "scriptRunner", let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return
        }
        if type == "ready" {
            isReady = true
            resumeReadyWaiters()
            return
        }
        guard let runId = body["runId"] as? String, let continuation = runs[runId] else { return }
        switch type {
        case "output":
            let stream = (body["stream"] as? String).flatMap(ScriptOutputStream.init(rawValue:)) ?? .stdout
            if let text = body["text"] as? String, !text.isEmpty {
                continuation.yield(.output(stream, text))
            }
        case "truncated":
            continuation.yield(.truncated)
        case "api":
            guard let callId = (body["callId"] as? NSNumber)?.intValue, let name = body["name"] as? String else { return }
            continuation.yield(.apiCall(callId: callId, name: name, args: JSONValue(foundation: body["args"])))
        case "done":
            end(runId, with: .finished(returned: body["value"] as? String))
        case "failed":
            end(runId, with: .failed((body["message"] as? String) ?? Self.genericFailureMessage))
        case "stopped":
            end(runId, with: .stopped)
        default:
            break
        }
    }

    // MARK: Web view

    private func place(_ webView: WKWebView, in host: UIView) {
        webView.removeFromSuperview()
        host.addSubview(webView)
        webView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            webView.widthAnchor.constraint(equalToConstant: 1),
            webView.heightAnchor.constraint(equalToConstant: 1),
            webView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            webView.topAnchor.constraint(equalTo: host.topAnchor),
        ])
    }

    private func ensureWebView() -> WKWebView? {
        if let webView { return webView }
        guard let url = Bundle.main.url(forResource: "script-runner", withExtension: "html") else {
            Log.ui.error("[Script] script-runner.html not found in bundle")
            return nil
        }
        let controller = WKUserContentController()
        controller.add(self, name: "scriptRunner")
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = self
        self.webView = webView
        // Without a host (unit tests), the page still runs outside any window.
        if let host { place(webView, in: host) }
        isReady = false
        webView.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        return webView
    }

    private func tearDownWebView() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        guard let webView else { return }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "scriptRunner")
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        self.webView = nil
        isReady = false
        resumeReadyWaiters()
    }

    private func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.idleTeardownDelay)
            guard !Task.isCancelled, let self, self.runs.isEmpty else { return }
            self.tearDownWebView()
        }
    }

    /// iOS ended the page's process, usually for memory (a script that kept allocating). Every run on it is gone.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.ui.error("[Script] web content process ended")
        tearDownWebView()
        endAllRuns(with: String(
            localized: "iOS stopped the script, probably because it used too much memory.",
            comment: "Run sheet: the script runner's process was ended by iOS"
        ))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Log.ui.error("[Script] didFail \(error.localizedDescription, privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Log.ui.error("[Script] didFailProvisionalNavigation \(error.localizedDescription, privacy: .public)")
    }

    private func waitUntilReady(timeoutSeconds: Int = 15) async {
        if isReady { return }
        let timeout = Task { @MainActor [weak self] in
            var secondsLeft = timeoutSeconds
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if UIApplication.shared.applicationState != .background { secondsLeft -= 1 }
            }
            self?.resumeReadyWaiters()
        }
        defer { timeout.cancel() }
        guard webView != nil, !isReady else { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    private func resumeReadyWaiters() {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Messages

    private static var couldNotStartMessage: String {
        String(localized: "The script runner couldn't start.", comment: "Run sheet: the hidden script runner page failed to load")
    }

    private static var genericFailureMessage: String {
        String(localized: "The script failed.", comment: "Run sheet: a script failed without an error message")
    }

    /// WebKit wraps a thrown JavaScript error; its own message is in the user info.
    private static func javaScriptErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String, !message.isEmpty {
            return message
        }
        return error.localizedDescription
    }
}

enum ScriptRunnerError: LocalizedError {
    case missingRuntime(String)

    var errorDescription: String? {
        switch self {
        case .missingRuntime(let name):
            String(localized: "The \(name) runtime is missing from the app.", comment: "Run sheet: a bundled script runtime file is missing; the placeholder is its name")
        }
    }
}

extension JSONValue {
    /// A value from `JSONSerialization` or a `WKScriptMessage` body.
    init(foundation value: Any?) {
        switch value {
        case nil, is NSNull:
            self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                let double = number.doubleValue
                if double == double.rounded(), abs(double) < 9_007_199_254_740_992 {
                    self = .int(Int(double))
                } else {
                    self = .double(double)
                }
            } else {
                self = .int(number.intValue)
            }
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            self = .array(array.map { JSONValue(foundation: $0) })
        case let object as [String: Any]:
            self = .object(object.mapValues { JSONValue(foundation: $0) })
        default:
            self = .string(String(describing: value!))
        }
    }
}
