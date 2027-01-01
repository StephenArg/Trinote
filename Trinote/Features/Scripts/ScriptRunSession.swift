import Foundation
import Observation

/// What a Trilium frontend script asks the person while it runs (Trilium's info, confirm and prompt dialogs).
enum ScriptDialog: Equatable, Sendable {
    case alert(message: String)
    case confirm(message: String)
    case prompt(title: String?, message: String, defaultValue: String)
}

/// What a run needs from the note screen.
@MainActor
struct ScriptRunEnvironment {
    var client: @MainActor () -> (any TriliumClientProtocol)?
    var isOnline: @MainActor () -> Bool
    /// The text to run on the device: the editor's while editing, else the note as shown.
    var source: @MainActor () -> String
    /// The note's id on the server (a note made offline gets its server id when it's uploaded).
    var serverNoteId: @MainActor () -> String
    /// Makes sure the server has the note as shown here before it runs it; a reason when it can't yet.
    var prepareServerCopy: @MainActor () async -> String?
    /// Trilium runs frontend scripts in strict mode since v0.109.
    var isServerV0109: @MainActor () -> Bool = { false }
    /// Trilium's note path (`root/…/noteId`), for `api.getActiveContextNotePath`.
    var notePath: @MainActor () -> String?
    /// A pull, so what a script changed on the server shows here.
    var sync: @MainActor () async -> Void
}

/// One press of Run: prepares, runs, and collects what the script printed, returned or failed with, for the run sheet.
@MainActor
@Observable
final class ScriptRunSession: Identifiable {
    enum State: Equatable {
        case preparing
        case running
        case finished
        case failed
        case stopped
        /// Nothing ran (offline, scripting turned off on the server, changes not uploaded yet): `notice` says why.
        case notRun
    }

    /// A stretch of output from one stream.
    struct Piece: Identifiable, Equatable {
        let id: Int
        let stream: ScriptOutputStream
        var text: String
    }

    struct PendingDialog: Identifiable {
        let id = UUID()
        let dialog: ScriptDialog
        fileprivate let answer: DialogAnswer
    }

    /// Resumes the script's waiting call once, whichever of the alert's buttons or a closing sheet answers first.
    final class DialogAnswer {
        private var continuation: CheckedContinuation<String?, Never>?

        fileprivate init(_ continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }

        func send(_ value: String?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    struct OpenTarget: Equatable {
        let noteId: String
        let title: String?
    }

    let id = UUID()
    let kind: ScriptRunKind
    let note: NoteItem

    private(set) var state: State = .preparing
    private(set) var pieces: [Piece] = []
    /// Bumped by every change to `pieces`, so the console view can append just what's new.
    private(set) var outputRevision = 0
    /// What the script returned, as text.
    private(set) var returned: String?
    /// Why the script failed: its error message or traceback.
    private(set) var failure: String?
    /// Why nothing ran.
    private(set) var notice: String?
    /// A likely cause of a failure the error doesn't name (curly quotes typed by iOS).
    private(set) var hint: String?
    private(set) var sqlResults: [SQLConsoleResult] = []
    private(set) var truncated = false
    private(set) var startedAt: Date?
    private(set) var endedAt: Date?
    /// A note the script asked to open (`api.activateNote`), opened when it finishes.
    private(set) var openTarget: OpenTarget?
    var dialog: PendingDialog?
    /// Lines for `input()`, `io.read()` and `prompt()`; kept per note while the app runs.
    var input: String {
        didSet { Self.rememberedInput[note.noteId] = input }
    }

    /// Opens a note: the run sheet calls it once it has gone, after a successful run that asked for one.
    @ObservationIgnored var onOpenNote: ((String) -> Void)?

    /// The note to open now that the sheet is closed, if the run finished and asked for one.
    var noteToOpenAfterClosing: String? {
        state == .finished ? openTarget?.noteId : nil
    }

    @ObservationIgnored private let environment: ScriptRunEnvironment
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runId: String?
    @ObservationIgnored private var logToken: UUID?
    @ObservationIgnored private var nextPieceId = 0
    @ObservationIgnored private var changedServerNotes = false

    private static var rememberedInput: [String: String] = [:]

    /// How long a backend run keeps listening after the server answers: `api.log` lines come over the WebSocket in
    /// 100 ms batches and can arrive after the reply.
    static let lateLogWindow: Duration = .milliseconds(1500)

    init(kind: ScriptRunKind, note: NoteItem, environment: ScriptRunEnvironment) {
        self.kind = kind
        self.note = note
        self.environment = environment
        self.input = Self.rememberedInput[note.noteId] ?? ""
    }

    var isRunning: Bool { state == .preparing || state == .running }

    /// Stop ends scripts that run on this device; the server can't be asked to stop one.
    var canStop: Bool { isRunning && kind.runsInWorker }

    var duration: TimeInterval? {
        guard let startedAt else { return nil }
        return (endedAt ?? .now).timeIntervalSince(startedAt)
    }

    // MARK: Running

    func start() {
        task?.cancel()
        if let runId { ScriptRunner.shared.stop(runId) }
        answerDialog(nil)
        stopListeningForLog()
        state = .preparing
        pieces = []
        outputRevision += 1
        returned = nil
        failure = nil
        notice = nil
        hint = nil
        sqlResults = []
        truncated = false
        startedAt = .now
        endedAt = nil
        openTarget = nil
        runId = nil
        changedServerNotes = false
        task = Task { [weak self] in await self?.perform() }
    }

    func stop() {
        guard canStop else { return }
        if let runId {
            ScriptRunner.shared.stop(runId)
        } else {
            task?.cancel()
            end(.stopped)
        }
    }

    /// The sheet closed: a script on the device stops, and a dialog it waits on is answered with Cancel.
    func close() {
        if isRunning, kind.runsInWorker, let runId { ScriptRunner.shared.stop(runId) }
        task?.cancel()
        answerDialog(nil)
        stopListeningForLog()
    }

    private func perform() async {
        guard kind.needsServer else {
            await runInWorker(ScriptRunRequest(language: kind.workerLanguage ?? "javascript", code: environment.source(), input: input), bridge: nil)
            return
        }
        guard environment.isOnline(), let client = environment.client() else {
            endWithoutRunning(Self.needsServerMessage)
            return
        }
        if let problem = await environment.prepareServerCopy() {
            endWithoutRunning(problem)
            return
        }
        guard !Task.isCancelled else { return }
        let options = try? await client.getOptions()
        let noteId = environment.serverNoteId()
        switch kind {
        case .triliumBackend:
            if options?.values["backendScriptingEnabled"] == "false" {
                endWithoutRunning(Self.backendScriptingOffMessage)
                return
            }
            await runBackend(noteId: noteId, client: client)
        case .triliumSQL:
            if options?.values["sqlConsoleEnabled"] == "false" {
                endWithoutRunning(Self.sqlConsoleOffMessage)
                return
            }
            await runSQL(noteId: noteId, client: client)
        case .triliumFrontend:
            await runFrontend(noteId: noteId, client: client, options: options)
        case .javascript, .python, .lua:
            break
        }
        if changedServerNotes {
            let sync = environment.sync
            Task { await sync() }
        }
    }

    private func runBackend(noteId: String, client: any TriliumClientProtocol) async {
        state = .running
        listenForLog(noteId: noteId)
        do {
            let result = try await client.runBackendScript(noteId: noteId)
            returned = result.flatMap(Self.text(for:))
            changedServerNotes = true
            try? await Task.sleep(for: Self.lateLogWindow)
            end(.finished)
        } catch {
            guard !Task.isCancelled else { return }
            failure = Self.message(for: error)
            changedServerNotes = true
            try? await Task.sleep(for: Self.lateLogWindow)
            end(.failed)
        }
    }

    private func runSQL(noteId: String, client: any TriliumClientProtocol) async {
        state = .running
        do {
            sqlResults = try await client.executeSQLConsole(noteId: noteId)
            changedServerNotes = sqlResults.contains { if case .statement = $0 { true } else { false } }
            end(.finished)
        } catch {
            guard !Task.isCancelled else { return }
            failure = Self.message(for: error)
            end(.failed)
        }
    }

    private func runFrontend(noteId: String, client: any TriliumClientProtocol, options: TriliumOptionsResponse?) async {
        do {
            guard let bundle = try await client.getScriptBundle(noteId: noteId) else {
                endWithoutRunning(Self.notAFrontendScriptMessage)
                return
            }
            let bridge = ScriptAPIBridge(client: client, startNoteId: noteId, isStrict: environment.isServerV0109(), sync: environment.sync)
            let context = await bridge.context(for: bundle, startNote: note, options: options, notePath: environment.notePath())
            guard !Task.isCancelled else { return }
            let bundleText = String(decoding: try JSONEncoder().encode(bundle), as: UTF8.self)
            await runInWorker(
                ScriptRunRequest(language: "trilium-frontend", code: "", bundleJSON: bundleText, contextJSON: context.jsonText),
                bridge: bridge
            )
        } catch {
            guard !Task.isCancelled else { return }
            failure = Self.message(for: error)
            end(.failed)
        }
    }

    private func runInWorker(_ request: ScriptRunRequest, bridge: ScriptAPIBridge?) async {
        let run = ScriptRunner.shared.run(request)
        runId = run.id
        state = .running
        for await event in run.events {
            switch event {
            case .output(let stream, let text):
                append(stream, text)
            case .truncated:
                truncated = true
            case .apiCall(let callId, let name, let args):
                guard let bridge else {
                    ScriptRunner.shared.reply(runId: run.id, callId: callId, result: .failure(ScriptAPIError(message: "api.\(name)")))
                    continue
                }
                // Answered alongside the event loop, so output keeps arriving while a call waits (on a dialog, say).
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let result = await bridge.handle(name: name, args: args, session: self)
                    ScriptRunner.shared.reply(runId: run.id, callId: callId, result: result)
                }
            case .finished(let value):
                returned = value
                end(.finished)
            case .failed(let message):
                failure = message
                end(.failed)
            case .stopped:
                end(.stopped)
            }
        }
        // The stream ended without a last word: the task reading it was cancelled.
        if isRunning { end(.stopped) }
    }

    private func end(_ final: State) {
        guard isRunning else { return }
        state = final
        endedAt = .now
        if final == .failed, Self.hasCurlyPunctuation(environment.source()) {
            hint = Self.curlyPunctuationHint
        }
        stopListeningForLog()
        answerDialog(nil)
    }

    private func endWithoutRunning(_ reason: String) {
        notice = reason
        end(.notRun)
    }

    private func append(_ stream: ScriptOutputStream, _ text: String) {
        guard !text.isEmpty else { return }
        if var last = pieces.last, last.stream == stream {
            last.text += text
            pieces[pieces.count - 1] = last
        } else {
            nextPieceId += 1
            pieces.append(Piece(id: nextPieceId, stream: stream, text: text))
        }
        outputRevision += 1
    }

    // MARK: Backend api.log lines

    private func listenForLog(noteId: String) {
        stopListeningForLog()
        logToken = ScriptLogCenter.shared.listen(noteId: noteId) { [weak self] lines in
            self?.append(.log, lines.joined(separator: "\n") + "\n")
        }
    }

    private func stopListeningForLog() {
        if let logToken { ScriptLogCenter.shared.stopListening(logToken) }
        logToken = nil
    }

    // MARK: Called by the api bridge

    /// Shows a dialog and waits for the answer: the text typed (prompt), a non-nil value for OK (confirm, alert), or
    /// `nil` for Cancel.
    @discardableResult
    func ask(_ dialog: ScriptDialog) async -> String? {
        await withCheckedContinuation { continuation in
            answerDialog(nil)
            self.dialog = PendingDialog(dialog: dialog, answer: DialogAnswer(continuation))
        }
    }

    func answerDialog(_ value: String?) {
        guard let dialog else { return }
        self.dialog = nil
        dialog.answer.send(value)
    }

    func openWhenFinished(noteId: String, title: String?) {
        openTarget = OpenTarget(noteId: noteId, title: title)
        let name = title?.isEmpty == false ? title! : noteId
        append(.message, String(localized: "Opens “\(name)” when the script ends.", comment: "Run sheet: a frontend script asked to open a note; the placeholder is its title") + "\n")
    }

    /// The script changed notes on the server; a pull follows the run.
    func serverChangedNotes() {
        changedServerNotes = true
    }

    // MARK: Copy

    /// Everything the run sheet shows, as plain text.
    var transcript: String {
        var parts: [String] = []
        let output = pieces.map(\.text).joined()
        if !output.isEmpty { parts.append(output.hasSuffix("\n") ? String(output.dropLast()) : output) }
        for result in sqlResults { parts.append(Self.tabSeparated(result)) }
        if let returned { parts.append(returned) }
        if let failure { parts.append(failure) }
        if let notice { parts.append(notice) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Text

    /// A returned value as the run sheet shows it: text as it is, anything else as JSON.
    nonisolated static func text(for value: JSONValue) -> String? {
        switch value {
        case .null: return nil
        case .string(let text): return text
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(value) else { return value.jsonText }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// A SQL cell as text: `NULL` for null, numbers and text as they are.
    nonisolated static func cellText(_ value: JSONValue) -> String {
        switch value {
        case .null: return "NULL"
        case .string(let text): return text
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        case .bool(let flag): return flag ? "true" : "false"
        default: return value.jsonText
        }
    }

    nonisolated static func tabSeparated(_ result: SQLConsoleResult) -> String {
        switch result {
        case .rows(let columns, let rows):
            let clean = { (text: String) in text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            let lines = [columns.map(clean).joined(separator: "\t")]
                + rows.map { $0.map { clean(cellText($0)) }.joined(separator: "\t") }
            return lines.joined(separator: "\n")
        case .statement(let value):
            return text(for: value) ?? ""
        }
    }

    /// What a failed call says to the person: the server's or the script's own message where there is one.
    nonisolated static func message(for error: Error) -> String {
        switch error as? APIError {
        case .serverError(_, let message?)?: return message
        case .rejected(let message)?: return message
        default: return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    static var needsServerMessage: String {
        String(localized: "Trilium scripts run through your Trilium server, which can’t be reached right now.", comment: "Run sheet: a Trilium script can't run offline")
    }

    nonisolated static var backendScriptingOffMessage: String {
        String(localized: "Backend scripting is turned off on this server. To turn it on, set backendScriptingEnabled=true under [Security] in Trilium’s config.ini (or TRILIUM_SECURITY_BACKEND_SCRIPTING_ENABLED=true), then restart Trilium.", comment: "Run sheet: the server refuses backend scripts")
    }

    static var sqlConsoleOffMessage: String {
        String(localized: "The SQL console is turned off on this server. To turn it on, set sqlConsoleEnabled=true under [Security] in Trilium’s config.ini (or TRILIUM_SECURITY_SQL_CONSOLE_ENABLED=true), then restart Trilium.", comment: "Run sheet: the server refuses SQL console notes")
    }

    static var notAFrontendScriptMessage: String {
        String(localized: "The server sent no script for this note.", comment: "Run sheet: the server returned no frontend bundle")
    }

    static var changesNotUploadedMessage: String {
        String(localized: "Your latest changes haven’t reached the server yet, so it would run the older version. Try again in a moment.", comment: "Run sheet: the note's edits are still queued for upload")
    }

    /// Curly quotes or a long dash: what iOS's Smart Punctuation types in place of `"`, `'` and `--`.
    nonisolated static func hasCurlyPunctuation(_ code: String) -> Bool {
        code.unicodeScalars.contains { [0x201C, 0x201D, 0x2018, 0x2019, 0x2014].contains($0.value) }
    }

    static var curlyPunctuationHint: String {
        String(localized: "The code has curly quotes or long dashes (“ ” ‘ ’ —). If iOS typed them in place of straight quotes and hyphens, replace them with \" ' and --.", comment: "Run sheet: hint after a failed run whose code holds smart punctuation")
    }

    static var notOnServerYetMessage: String {
        String(localized: "This note hasn’t reached the server yet. Try again in a moment.", comment: "Run sheet: the note was made offline and isn't uploaded yet")
    }
}
