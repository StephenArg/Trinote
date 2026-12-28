import Foundation

/// What Trilium asks before it imports files, with its defaults.
struct NoteImportOptions: Equatable, Sendable {
    /// Turns off scripts a Trilium export carries.
    var safeImport = true
    var unpacksArchives = true
    var compressesImages = true
    var textAsTextNotes = true
    var codeAsCodeNotes = true
    var spreadsheetsAsSpreadsheets = true
    var drawingsAsHandwriting = true
    var replacesUnderscores = true
    var archiveSource = NoteImportArchiveSource.any

    /// The form fields of `POST /api/notes/:id/notes-import`. `isLast` ends the server's task.
    func formFields(taskId: String, isLast: Bool, fileExtension: String) -> [(name: String, value: String)] {
        var fields: [(String, Bool)] = [
            ("last", isLast),
            ("safeImport", safeImport),
            ("shrinkImages", compressesImages),
            ("textImportedAsText", textAsTextNotes),
            ("codeImportedAsCode", codeAsCodeNotes),
            ("spreadsheetImportedAsSpreadsheet", spreadsheetsAsSpreadsheets),
            ("drawingImportedAsHandwriting", drawingsAsHandwriting),
            ("explodeArchives", unpacksArchives),
        ]
        fields.append(("replaceUnderscoresWithSpaces", replacesUnderscores))
        var result = [(name: "taskId", value: taskId)] + fields.map { (name: $0.0, value: $0.1 ? "true" : "false") }
        // The format goes before the extension on the server, so it would send any other file to that importer too.
        if fileExtension.lowercased() == "zip", unpacksArchives { result.append((name: "format", value: archiveSource.rawValue)) }
        return result
    }
}

/// Which app made a ZIP file. Only the exports named here need saying so; the rest Trilium tells apart by itself.
enum NoteImportArchiveSource: String, CaseIterable, Identifiable, Sendable {
    /// A Trilium export, or folders of files. An Obsidian vault in it is recognised.
    case any = "auto"
    case notion, obsidian, keep, anytype

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: String(localized: "Trilium or Other", comment: "Import: a ZIP file that Trilium or no particular app made")
        case .notion: "Notion"
        case .obsidian: "Obsidian"
        case .keep: "Google Keep"
        case .anytype: "Anytype"
        }
    }

    /// How to make the file in that app.
    var instructions: String {
        switch self {
        case .any:
            String(localized: "The notes keep the folders of the ZIP file.", comment: "Import: footer for a ZIP file of Trilium or other apps")
        case .notion:
            String(localized: "In Notion, export your workspace or a page as HTML, with subpages.", comment: "Import: how to make the Notion file")
        case .obsidian:
            String(localized: "Compress the folder of your Obsidian vault to a ZIP file.", comment: "Import: how to make the Obsidian file")
        case .keep:
            String(localized: "In Google Takeout, export your Keep data as a ZIP file.", comment: "Import: how to make the Google Keep file")
        case .anytype:
            String(localized: "In Anytype, export your space as Any-Block with JSON. Only pages and their text are imported.", comment: "Import: how to make the Anytype file")
        }
    }
}

/// What Trilium's import does with a file, by its name.
enum NoteImportFileKind: Equatable {
    /// Notes written out by Trilium or another app: as a plain file they are of no use.
    case notes
    /// Can become a note that can be read and edited, but is a useful file too.
    case convertible
    /// Always a file note, image note or attachment.
    case other

    static func of(fileName: String, serverInfo: AppInfoResponse?) -> NoteImportFileKind {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "enex", "opml", "excalidraw", "mermaid", "mmd", "triliumsheet", "triliummind", "triliumrelmap", "triliumchat", "triliumink":
            return .notes
        case "sdocx":
            return TriliumServerCompatibility.usesV0109(serverInfo) ? .notes : .other
        case "rnote", "xopp":
            return TriliumServerCompatibility.supportsHandwriting(serverInfo) ? .notes : .other
        case "zip", "html", "htm", "mdx", "csv", "xlsx":
            return .convertible
        case "c", "cc", "clj", "cpp", "cs", "css", "erl", "ex", "exs", "feature", "go", "groovy", "h", "hpp", "hrl", "hs", "http", "ini",
             "java", "js", "json", "kt", "lhs", "lua", "m", "mjs", "nim", "p", "pas", "php", "py", "rb", "rs", "scala", "sh", "sql", "swift",
             "tex", "ts", "xml", "yaml", "yml":
            return .convertible
        default:
            return .other
        }
    }
}
