import Foundation

/// How a code note runs when its Run button is tapped; `nil` from `forNote` means the note has no Run button.
///
/// Trilium's own scripts go through the server, as in Trilium: backend scripts and SQL consoles run there, and a
/// frontend script's bundle (the note plus its child-note modules) comes from there and runs in Trinote's runner.
/// Plain JavaScript, Python (MicroPython) and Lua run on the device, offline too.
enum ScriptRunKind: String, CaseIterable, Sendable {
    case triliumBackend
    case triliumFrontend
    case triliumSQL
    case javascript
    case python
    case lua

    /// The run kind of a code note with this media type, read the way Trilium reads it: parameters such as
    /// `env=backend` in any order and case.
    static func forNote(type: NoteType, mime: String) -> ScriptRunKind? {
        guard type == .code else { return nil }
        let parts = mime
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let base = parts.first, !base.isEmpty else { return nil }
        var parameters: [String: String] = [:]
        for part in parts.dropFirst() {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, parameters[pair[0]] == nil else { continue }
            parameters[pair[0]] = pair[1]
        }
        switch base {
        case "application/javascript", "application/x-javascript", "text/javascript":
            switch parameters["env"] {
            case "backend": return .triliumBackend
            case "frontend": return .triliumFrontend
            default: return .javascript
            }
        case "text/x-sqlite":
            return parameters["schema"] == "trilium" ? .triliumSQL : nil
        case "text/x-python":
            return .python
        case "text/x-lua":
            return .lua
        default:
            return nil
        }
    }

    static func forNote(_ note: NoteItem) -> ScriptRunKind? {
        forNote(type: note.type, mime: note.mime)
    }

    /// Trilium's own script kinds, which need the server: they never run offline.
    var needsServer: Bool {
        switch self {
        case .triliumBackend, .triliumFrontend, .triliumSQL: true
        case .javascript, .python, .lua: false
        }
    }

    /// Runs on the server itself, so it can't be stopped from here.
    var runsOnServer: Bool {
        self == .triliumBackend || self == .triliumSQL
    }

    /// Runs in the runner's web worker (on the device), so Stop ends it.
    var runsInWorker: Bool { !runsOnServer }

    /// The worker language the runner page uses.
    var workerLanguage: String? {
        switch self {
        case .javascript: "javascript"
        case .python: "python"
        case .lua: "lua"
        case .triliumFrontend: "trilium-frontend"
        case .triliumBackend, .triliumSQL: nil
        }
    }

    /// Reads input lines (Python `input()`, Lua `io.read()`, JavaScript `prompt()`).
    var readsInput: Bool {
        self == .javascript || self == .python || self == .lua
    }

    /// Shown in the run sheet's header.
    var displayName: String {
        switch self {
        case .triliumBackend: String(localized: "JavaScript (Trilium backend)", comment: "Run sheet: language of a Trilium backend script")
        case .triliumFrontend: String(localized: "JavaScript (Trilium frontend)", comment: "Run sheet: language of a Trilium frontend script")
        case .triliumSQL: String(localized: "SQLite (Trilium)", comment: "Run sheet: language of a Trilium SQL console note")
        case .javascript: "JavaScript"
        case .python: "Python"
        case .lua: "Lua"
        }
    }

    /// The Run button's title: Trilium's `#executeTitle`, else the value of `#executeButton`, else "Run".
    static func runTitle(for note: NoteItem) -> String {
        let attributes = note.attributes + note.inheritedAttributes
        func label(_ name: String) -> String? {
            attributes
                .first { $0.type == .label && $0.name == name }
                .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if let title = label("executeTitle"), !title.isEmpty { return title }
        if let title = label("executeButton"), !title.isEmpty { return title }
        return String(localized: "Run", comment: "Button that runs a script note")
    }
}
