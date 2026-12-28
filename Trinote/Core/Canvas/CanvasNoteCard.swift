import Foundation

/// A link on a canvas. Trilium links shapes to notes with a note path without its `#` (`root/<noteId>`), and shows a
/// note on the canvas with an Excalidraw embeddable that has such a link.
enum CanvasLink: Equatable {
    case note(String)
    case other(URL)

    init?(_ link: String) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        if path.hasPrefix("root/") {
            let end = path.firstIndex { $0 == "?" || $0 == "#" } ?? path.endIndex
            guard let noteId = path[..<end].split(separator: "/").last, noteId != "root" || path.contains("root/root") else { return nil }
            self = .note(String(noteId))
            return
        }
        guard let url = URL(string: trimmed), url.scheme != nil else { return nil }
        self = .other(url)
    }
}

/// What a canvas shows of a note put on it: the title, and the note's content or a line that says why there is none.
struct CanvasNoteCard: Equatable, Sendable {
    let noteId: String
    let title: String
    /// The note's icon as Trilium writes it (`bx bx-note`).
    let iconClass: String
    /// A whole page with the content, for a sandboxed frame.
    var page: String?
    var message: String?

    var javaScriptValue: [String: Any] {
        var value: [String: Any] = ["noteId": noteId, "title": title, "icon": iconClass]
        if let page { value["body"] = page }
        if let message { value["message"] = message }
        return value
    }

    /// The page for a note's rendered content (`IncludeNoteResolver.previewBody`). Nothing in it can run or be
    /// followed: tapping a card opens the note.
    static func page(kind: String, html: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><style>
        * { box-sizing: border-box; }
        body { margin: 0; padding: 10px 12px; font: 15px/1.45 -apple-system, system-ui, sans-serif; overflow-wrap: break-word; }
        a { color: #3478c6; pointer-events: none; }
        img, svg { max-width: 100%; height: auto; }
        img { display: block; margin: 0 auto; }
        p, ul, ol, pre, table, blockquote { margin: 0 0 0.6em; }
        h1, h2, h3, h4, h5, h6 { margin: 0.5em 0 0.3em; line-height: 1.25; }
        pre { font: 13px/1.4 ui-monospace, Menlo, monospace; white-space: pre-wrap; }
        table { border-collapse: collapse; }
        td, th { border: 1px solid rgba(128, 128, 128, 0.4); padding: 3px 6px; }
        blockquote { margin-inline-start: 0; padding-inline-start: 10px; border-inline-start: 3px solid rgba(128, 128, 128, 0.4); }
        .type-image, .type-canvas { padding: 6px; }
        .trinote-svg-light { background: #fff; }
        @media (prefers-color-scheme: dark) {
          a { color: #7db4f0; }
          .type-canvas img:not(.trinote-svg-own-dark) { filter: invert(0.88) hue-rotate(180deg); }
        }
        \(TriliumInlineIconStyles.css(forHTML: html))
        </style></head><body class="type-\(kind)">\(html)</body></html>
        """
    }

    /// The script that both canvas pages and the exported picture's page draw the cards with.
    static let script: String = {
        guard let url = Bundle.main.url(forResource: "canvas-note-cards", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return script
    }()

    /// The styles for the icons in the cards' titles.
    static func iconStyles(for cards: [CanvasNoteCard]) -> String {
        TriliumInlineIconStyles.css(forHTML: cards.map { "<span class=\"tn-icon \($0.iconClass)\"></span>" }.joined())
    }
}

/// The picture of an image note, as the canvas editor takes it.
struct CanvasNotePicture: Equatable, Sendable {
    let mime: String
    let data: Data

    var javaScriptValue: [String: Any] {
        ["dataURL": "data:\(mime);base64,\(data.base64EncodedString())", "mimeType": mime, "extension": fileExtension]
    }

    private var fileExtension: String {
        switch mime {
        case "image/jpeg": "jpg"
        case "image/svg+xml": "svg"
        default: mime.split(separator: "/").last.map(String.init) ?? "png"
        }
    }
}
