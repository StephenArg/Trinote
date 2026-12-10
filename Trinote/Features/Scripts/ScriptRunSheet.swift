import SwiftUI
import UIKit

/// The Run button's sheet: what the script printed, returned or failed with, SQL results as tables, Stop / Run Again,
/// and the Input lines on-device scripts read.
struct ScriptRunSheet: View {
    @Bindable var session: ScriptRunSession
    @Environment(\.dismiss) private var dismiss
    @State private var showInput = false
    @State private var promptText = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusHeader
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                Divider()
                if let notice = session.notice {
                    noticeView(notice)
                } else if session.kind == .triliumSQL, session.state == .finished {
                    SQLResultsView(results: session.sqlResults)
                } else {
                    ScriptConsoleView(session: session, revision: session.outputRevision, state: session.state)
                }
                if session.kind.readsInput {
                    Divider()
                    inputSection
                }
                if let footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                }
            }
            .navigationTitle(session.note.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onDisappear {
            session.close()
            if let noteId = session.noteToOpenAfterClosing { session.onOpenNote?(noteId) }
        }
        .alert(
            dialogTitle,
            isPresented: Binding(
                get: { session.dialog != nil },
                set: { if !$0 { session.answerDialog(nil) } }
            ),
            presenting: session.dialog
        ) { pending in
            dialogButtons(pending.dialog)
        } message: { pending in
            Text(dialogMessage(pending.dialog))
        }
        .onChange(of: session.dialog?.id) { _, _ in
            if case .prompt(_, _, let defaultValue)? = session.dialog?.dialog {
                promptText = defaultValue
            }
        }
        .onChange(of: session.openTarget == nil || session.state != .finished) { _, keepOpen in
            // A frontend script that opened a note: the note opens (ScriptRunSession) and the sheet goes.
            if !keepOpen { dismiss() }
        }
    }

    // MARK: Header

    private var statusHeader: some View {
        HStack(spacing: 8) {
            statusIcon
            VStack(alignment: .leading, spacing: 2) {
                if session.isRunning {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text(statusText).font(.subheadline.weight(.medium))
                    }
                } else {
                    Text(statusText).font(.subheadline.weight(.medium))
                }
                Text(session.kind.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch session.state {
        case .preparing, .running:
            ProgressView().controlSize(.small)
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .stopped:
            Image(systemName: "stop.circle.fill").foregroundStyle(.secondary)
        case .notRun:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private var statusText: String {
        let time = Self.durationText(session.duration ?? 0)
        switch session.state {
        case .preparing:
            return session.kind.needsServer
                ? String(localized: "Contacting the server…", comment: "Run sheet status: getting ready to run a Trilium script")
                : String(localized: "Starting…", comment: "Run sheet status: the runtime is loading")
        case .running:
            return session.kind.runsOnServer
                ? String(localized: "Running on the server… \(time)", comment: "Run sheet status: a backend script or SQL is running; the placeholder is the time so far")
                : String(localized: "Running… \(time)", comment: "Run sheet status: a script is running on the device; the placeholder is the time so far")
        case .finished:
            return String(localized: "Finished in \(time)", comment: "Run sheet status; the placeholder is how long the run took")
        case .failed:
            return String(localized: "Failed after \(time)", comment: "Run sheet status; the placeholder is how long the run took")
        case .stopped:
            return String(localized: "Stopped after \(time)", comment: "Run sheet status; the placeholder is how long the run took")
        case .notRun:
            return String(localized: "Didn’t run", comment: "Run sheet status: nothing was run")
        }
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        Duration.milliseconds(Int64((seconds * 1000).rounded())).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2, fractionalPart: .show(length: 1))
        )
    }

    private var footnote: String? {
        switch session.kind {
        case .python:
            String(localized: "Python runs as MicroPython: the core language and a small standard library, without pip packages.", comment: "Run sheet footnote for Python notes")
        case .triliumFrontend:
            String(localized: "Runs on this device with your server’s notes. Scripts that build Trilium widgets or change its layout can’t run here.", comment: "Run sheet footnote for Trilium frontend scripts")
        default:
            nil
        }
    }

    private func noticeView(_ notice: String) -> some View {
        ScrollView {
            Text(notice)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Input

    private var inputSection: some View {
        DisclosureGroup(isExpanded: $showInput) {
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $session.input)
                    .font(.system(.callout, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .frame(height: 88)
                Text(inputHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text(String(localized: "Input", comment: "Run sheet: section with the lines a script reads"))
                if !session.input.isEmpty {
                    Text(String(localized: "\(Self.lineCount(session.input)) lines", comment: "Run sheet: how many input lines are set"))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var inputHint: String {
        switch session.kind {
        case .python: String(localized: "One line per input() call. Tap Run Again to use them.", comment: "Run sheet input hint for Python")
        case .lua: String(localized: "One line per io.read() call. Tap Run Again to use them.", comment: "Run sheet input hint for Lua")
        default: String(localized: "One line per prompt() call. Tap Run Again to use them.", comment: "Run sheet input hint for JavaScript")
        }
    }

    private static func lineCount(_ text: String) -> Int {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return text.hasSuffix("\n") ? lines.count - 1 : lines.count
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", comment: "Close the run sheet")) { dismiss() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                UIPasteboard.general.string = session.transcript
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(
                    copied ? String(localized: "Copied", comment: "Run sheet: output copied") : String(localized: "Copy Output", comment: "Run sheet: copy everything shown"),
                    systemImage: copied ? "checkmark" : "doc.on.doc"
                )
            }
            .disabled(session.transcript.isEmpty)
            if session.canStop {
                Button(role: .destructive) {
                    session.stop()
                } label: {
                    Label(String(localized: "Stop", comment: "Run sheet: stop the running script"), systemImage: "stop.fill")
                }
            } else {
                Button {
                    session.start()
                } label: {
                    Label(String(localized: "Run Again", comment: "Run sheet: run the script once more"), systemImage: "arrow.clockwise")
                }
                .disabled(session.isRunning)
            }
        }
    }

    // MARK: Dialogs (Trilium frontend api)

    private var dialogTitle: String {
        switch session.dialog?.dialog {
        case .prompt(let title?, _, _)? where !title.isEmpty: title
        case .confirm?: String(localized: "Confirm", comment: "Title of a frontend script's confirm dialog")
        case .prompt?: String(localized: "Prompt", comment: "Title of a frontend script's prompt dialog")
        default: session.note.title
        }
    }

    private func dialogMessage(_ dialog: ScriptDialog) -> String {
        switch dialog {
        case .alert(let message), .confirm(let message): message
        case .prompt(_, let message, _): message
        }
    }

    @ViewBuilder
    private func dialogButtons(_ dialog: ScriptDialog) -> some View {
        switch dialog {
        case .alert:
            Button(String(localized: "OK", comment: "OK")) { session.answerDialog("ok") }
        case .confirm:
            Button(String(localized: "Cancel", comment: "Cancel"), role: .cancel) { session.answerDialog(nil) }
            Button(String(localized: "OK", comment: "OK")) { session.answerDialog("ok") }
        case .prompt:
            TextField("", text: $promptText)
            Button(String(localized: "Cancel", comment: "Cancel"), role: .cancel) { session.answerDialog(nil) }
            Button(String(localized: "OK", comment: "OK")) { session.answerDialog(promptText) }
        }
    }
}

// MARK: - Console

/// The run's output as one selectable monospaced text: printed output, errors in red, `api.log` lines dimmed, then
/// what the script returned or failed with. Only what's new is appended, so long output stays cheap.
private struct ScriptConsoleView: UIViewRepresentable {
    let session: ScriptRunSession
    /// Read so SwiftUI updates this view when output arrives or the run ends.
    let revision: Int
    let state: ScriptRunSession.State

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.adjustsFontForContentSizeCategory = true
        view.dataDetectorTypes = []
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.apply(session: session, to: view)
    }

    @MainActor
    final class Coordinator {
        private var sessionId: UUID?
        private var revision = -1
        /// How much of each piece is already in the text view.
        private var shownPieces: [(id: Int, length: Int)] = []
        private var outputLength = 0
        private var trailer = ""

        private static var font: UIFont {
            UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
        }

        private static func attributes(_ color: UIColor) -> [NSAttributedString.Key: Any] {
            [.font: font, .foregroundColor: color]
        }

        /// Advice under the output reads as text, not as console output.
        private static var hintAttributes: [NSAttributedString.Key: Any] {
            [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel]
        }

        private static func color(for stream: ScriptOutputStream) -> UIColor {
            switch stream {
            case .stdout: .label
            case .stderr: .systemRed
            case .log: .secondaryLabel
            case .message: .systemIndigo
            }
        }

        func apply(session: ScriptRunSession, to view: UITextView) {
            let storage = view.textStorage
            let wasAtBottom = view.contentOffset.y + view.bounds.height >= view.contentSize.height - 24
            if sessionId != session.id || session.pieces.count < shownPieces.count {
                sessionId = session.id
                storage.setAttributedString(NSAttributedString())
                shownPieces = []
                outputLength = 0
                trailer = ""
            }
            storage.beginEditing()
            // Take the old trailer off before appending output.
            if !trailer.isEmpty {
                storage.deleteCharacters(in: NSRange(location: outputLength, length: storage.length - outputLength))
                trailer = ""
            }
            for (index, piece) in session.pieces.enumerated() {
                let text = piece.text as NSString
                if index < shownPieces.count, shownPieces[index].id == piece.id {
                    let shown = shownPieces[index].length
                    guard text.length > shown else { continue }
                    let added = text.substring(from: shown)
                    storage.append(NSAttributedString(string: added, attributes: Self.attributes(Self.color(for: piece.stream))))
                    shownPieces[index].length = text.length
                } else {
                    storage.append(NSAttributedString(string: piece.text, attributes: Self.attributes(Self.color(for: piece.stream))))
                    shownPieces.append((piece.id, text.length))
                }
            }
            outputLength = storage.length
            let tail = Self.trailer(for: session, afterOutput: outputLength > 0)
            if tail.length > 0 {
                storage.append(tail)
                trailer = tail.string
            }
            storage.endEditing()
            if storage.length == 0 {
                view.attributedText = NSAttributedString(
                    string: session.isRunning ? "" : String(localized: "No output.", comment: "Run sheet: the script printed nothing"),
                    attributes: Self.attributes(.tertiaryLabel)
                )
                trailer = view.attributedText.string
                outputLength = 0
            }
            if wasAtBottom, session.isRunning || revision != session.outputRevision {
                let end = NSRange(location: max(0, storage.length - 1), length: storage.length > 0 ? 1 : 0)
                view.scrollRangeToVisible(end)
            }
            revision = session.outputRevision
        }

        private static func trailer(for session: ScriptRunSession, afterOutput: Bool) -> NSAttributedString {
            let text = NSMutableAttributedString()
            let gap = afterOutput ? "\n" : ""
            if session.truncated {
                text.append(NSAttributedString(
                    string: gap + String(localized: "Output cut short: the script printed too much to show.", comment: "Run sheet: output limit reached") + "\n",
                    attributes: attributes(.secondaryLabel)
                ))
            }
            if let returned = session.returned {
                let label = String(localized: "Returned", comment: "Run sheet: label before a script's return value")
                text.append(NSAttributedString(string: (text.length > 0 || !afterOutput ? "" : gap) + label + "\n", attributes: [
                    .font: UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold)),
                    .foregroundColor: UIColor.secondaryLabel,
                ]))
                text.append(NSAttributedString(string: returned + "\n", attributes: attributes(.label)))
            }
            if let failure = session.failure {
                let lead = afterOutput || text.length > 0 ? "\n" : ""
                text.append(NSAttributedString(string: lead + failure + "\n", attributes: attributes(.systemRed)))
            }
            if let hint = session.hint {
                let lead = afterOutput || text.length > 0 ? "\n" : ""
                text.append(NSAttributedString(string: lead + hint + "\n", attributes: hintAttributes))
            }
            if session.state == .stopped {
                let lead = afterOutput || text.length > 0 ? "\n" : ""
                text.append(NSAttributedString(
                    string: lead + String(localized: "Stopped.", comment: "Run sheet: the script was stopped") + "\n",
                    attributes: attributes(.secondaryLabel)
                ))
            }
            return text
        }
    }
}

// MARK: - SQL results

private struct SQLResultsView: View {
    let results: [SQLConsoleResult]

    /// Rows drawn per result; Copy Output has all of them.
    static let shownRowLimit = 1000

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if results.isEmpty {
                    Text(String(localized: "No results.", comment: "Run sheet: a SQL console note gave no results"))
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                    VStack(alignment: .leading, spacing: 8) {
                        if results.count > 1 {
                            Text(String(localized: "Statement \(index + 1)", comment: "Run sheet: heading of one SQL statement's result"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        resultView(result)
                    }
                }
            }
            .padding()
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func resultView(_ result: SQLConsoleResult) -> some View {
        switch result {
        case .rows(let columns, let rows):
            if rows.isEmpty {
                Text(String(localized: "No rows", comment: "Run sheet: a SQL select returned nothing"))
                    .foregroundStyle(.secondary)
            } else {
                SQLTable(columns: columns, rows: Array(rows.prefix(Self.shownRowLimit)))
                Text(rows.count > Self.shownRowLimit
                     ? String(localized: "Showing \(Self.shownRowLimit) of \(rows.count) rows", comment: "Run sheet: SQL rows shown of all")
                     : String(localized: "\(rows.count) rows", comment: "Run sheet: number of SQL rows"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .statement(let value):
            Text(statementText(value))
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private func statementText(_ value: JSONValue) -> String {
        if let changes = value["changes"]?.intValue {
            var text = String(localized: "Rows changed: \(changes)", comment: "Run sheet: SQL statement result")
            if let rowId = value["lastInsertRowid"]?.intValue, rowId > 0 {
                text += " · " + String(localized: "Last row id: \(rowId)", comment: "Run sheet: SQL insert result")
            }
            return text
        }
        return ScriptRunSession.text(for: value) ?? String(localized: "Done", comment: "Run sheet: SQL statement ran with nothing to report")
    }
}

private struct SQLTable: View {
    let columns: [String]
    let rows: [[JSONValue]]

    private var widths: [CGFloat] {
        columns.indices.map { column in
            let longest = rows.prefix(200).reduce(columns[column].count) { longest, row in
                max(longest, column < row.count ? ScriptRunSession.cellText(row[column]).count : 0)
            }
            return CGFloat(min(max(longest, 4), 40)) * 7.8 + 16
        }
    }

    var body: some View {
        let widths = widths
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                row(columns, widths: widths, header: true)
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                    row(cells.map(ScriptRunSession.cellText), widths: widths, header: false)
                        .background(index.isMultiple(of: 2) ? Color.clear : Color(.secondarySystemBackground))
                }
            }
            .textSelection(.enabled)
        }
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(.separator)))
    }

    private func row(_ cells: [String], widths: [CGFloat], header: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                Text(cell)
                    .font(.system(.caption, design: .monospaced).weight(header ? .semibold : .regular))
                    .foregroundStyle(cell == "NULL" && !header ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: index < widths.count ? widths[index] : 80, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
            }
        }
    }
}

// MARK: - Run button row (editor)

/// The Run button above a script note's editor: runs what's typed (Trilium scripts save it first).
struct ScriptRunButtonRow: View {
    let title: String
    let isRunning: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: action) {
                Label(title, systemImage: "play.fill")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isRunning)
            .accessibilityHint(String(localized: "Runs the script and shows its output", comment: "Accessibility hint for the Run button"))
        }
    }
}
