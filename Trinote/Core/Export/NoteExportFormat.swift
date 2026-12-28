import Foundation

/// What a note can be exported as (Trilium's Export menu): with everything under it, or alone.
enum NoteExportFormat: String, CaseIterable, Identifiable {
    case subtreeHTML, subtreeMarkdown, subtreeShare, subtreeOPML
    case html, markdown, docx, original, xlsx, pdf, png, svg

    var id: String { rawValue }

    /// Whether the notes under the note go into the file too.
    var isSubtree: Bool {
        switch self {
        case .subtreeHTML, .subtreeMarkdown, .subtreeShare, .subtreeOPML: true
        default: false
        }
    }

    /// The type and format of the server's export route, for the formats it makes.
    var serverRoute: (type: String, format: String)? {
        switch self {
        case .subtreeHTML: ("subtree", "html")
        case .subtreeMarkdown: ("subtree", "markdown")
        case .subtreeShare: ("subtree", "share")
        case .subtreeOPML: ("subtree", "opml")
        case .html: ("single", "html")
        case .markdown: ("single", "markdown")
        case .docx: ("single", "docx")
        case .original, .xlsx, .pdf, .png, .svg: nil
        }
    }

    var fileExtension: String? {
        switch self {
        case .subtreeHTML, .subtreeMarkdown, .subtreeShare: "zip"
        case .subtreeOPML: "opml"
        case .html: "html"
        case .markdown: "md"
        case .docx: "docx"
        case .xlsx: "xlsx"
        case .pdf: "pdf"
        case .png: "png"
        case .svg: "svg"
        case .original: nil
        }
    }

    var systemImage: String {
        switch self {
        case .subtreeHTML, .html: "chevron.left.forwardslash.chevron.right"
        case .subtreeMarkdown, .markdown: "number"
        case .subtreeShare: "globe"
        case .subtreeOPML: "list.bullet.indent"
        case .docx: "doc.richtext"
        case .original: "arrow.down.doc"
        case .xlsx: "tablecells"
        case .pdf: "doc.text"
        case .png: "photo"
        case .svg: "scribble.variable"
        }
    }

    var title: String {
        switch self {
        case .subtreeHTML, .html: "HTML"
        case .subtreeMarkdown, .markdown: "Markdown"
        case .subtreeShare: String(localized: "Static Website", comment: "Export format: a website that looks like Trilium's shared notes (Trilium's wording)")
        case .subtreeOPML: String(localized: "OPML Outline", comment: "Export format: one outline file (Trilium's wording)")
        case .docx: "Word"
        case .original: String(localized: "Original File", comment: "Export: the note's own file, as it is stored")
        case .xlsx: "Excel"
        case .pdf: "PDF"
        case .png: "PNG"
        case .svg: "SVG"
        }
    }

    /// What the name leaves out about the export.
    var detail: String? {
        switch self {
        case .subtreeShare: String(localized: "A website that looks like shared notes, ready for any web server.", comment: "Export format Static Website, explained (Trilium's wording)")
        case .subtreeOPML: String(localized: "One file with the titles and text. Pictures, code and attachments are left out.", comment: "Export format OPML Outline, explained (Trilium's wording)")
        case .html: String(localized: "One file with the note’s pictures and attachments in it.", comment: "Export format HTML of one note, explained (Trilium's wording)")
        case .docx: String(localized: "Diagrams and embedded notes are left out.", comment: "Export format Word, explained (Trilium's wording)")
        default: nil
        }
    }

    /// Trilium's Word export came with v0.108.
    static let docxMinAppVersion = "0.108.0"

    /// The formats Trilium offers for `note`; empty for a saved search, whose rows aren't its children.
    static func formats(for note: NoteItem, serverInfo: AppInfoResponse?) -> [NoteExportFormat] {
        guard note.type != .search else { return [] }
        var formats: [NoteExportFormat] = []
        if !note.childNoteIds.isEmpty { formats += [.subtreeHTML, .subtreeMarkdown, .subtreeShare, .subtreeOPML] }
        guard note.noteId != "root" else { return formats }
        switch note.type {
        case .text:
            formats += [.html, .markdown]
            if TriliumServerCompatibility.isAppVersion(serverInfo?.appVersion ?? "", atLeast: docxMinAppVersion) { formats.append(.docx) }
        case _ where note.isHandwriting:
            formats += [.pdf, .png, .svg, .original]
        case .canvas, .mermaid, .mindMap:
            formats += [.png, .svg, .original]
        case .spreadsheet:
            if TriliumServerCompatibility.supportsSpreadsheetXlsxExport(serverInfo) { formats.append(.xlsx) }
            formats.append(.original)
        case .code, .markdown, .file, .image, .relationMap, .llmChat:
            formats.append(.original)
        case .unsupported where note.isPluginNote:
            formats.append(.original)
        default:
            break
        }
        return formats
    }

    /// Whether Trinote makes the file itself, from what is on the device.
    func isMadeOnDevice(for note: NoteItem) -> Bool {
        note.isHandwriting && [.pdf, .png, .svg].contains(self)
    }
}
