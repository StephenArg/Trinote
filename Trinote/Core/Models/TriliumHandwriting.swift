import Foundation

/// Trilium v0.108+ handwriting notes. A handwriting note is a `code` note of one media type, as a Markdown note is a
/// `code` note of a Markdown one (`isHandwritingNote` in Trilium's `packages/commons/src/lib/notes.ts`), so that an
/// app that doesn't know them shows code rather than turning the note into a file. Its content is JSON holding pen
/// strokes, images and text boxes (`packages/commons/src/lib/handwriting.ts`), which `InkDocument` reads and writes:
/// Trinote draws the note and writes on it itself, and never shows or edits the JSON as code.
enum TriliumHandwriting {
    /// Trilium's `HANDWRITING_MIME`.
    static let mime = "application/vnd.triliumnotes.handwriting+json"

    /// Trilium's default icon for a handwriting note (`NOTE_TYPE_ICONS.handwriting`).
    static let iconClass = "bx bx-pencil"

    static var displayName: String {
        String(localized: "Handwriting", comment: "Note type: Trilium handwriting note")
    }

    /// Whether a note with the server's `type` and `mime` is a handwriting note.
    static func isHandwriting(serverType: String?, mime: String?) -> Bool {
        guard serverType == NoteType.code.rawValue, let mime else { return false }
        return mime.trimmingCharacters(in: .whitespaces).lowercased() == Self.mime
    }

    static func isHandwriting(type: NoteType, mime: String?) -> Bool {
        isHandwriting(serverType: type.triliumStorageType, mime: mime)
    }

    /// Whether `content` is a handwriting note's JSON, which a note changed to Handwriting can show: an object with
    /// an `objects` list or a format version.
    static func isUsableJSON(_ content: String) -> Bool {
        guard let data = content.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        return root["objects"] is [Any] || root["version"] is NSNumber
    }

    /// The typed text of a handwriting note: its text boxes, one per line, in the order they were saved. The boxes are
    /// the `objects` whose `o` is `"text"`, each holding HTML. Strokes and images have no text.
    static func textBoxPlainText(json: String) -> String {
        guard let data = json.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let objects = root["objects"] as? [Any]
        else { return "" }
        var lines: [String] = []
        for case let object as [String: Any] in objects {
            guard object["o"] as? String == "text", let html = object["html"] as? String else { continue }
            let text = NotePlainText.fromHTML(html)
            if !text.isEmpty { lines.append(text) }
        }
        return lines.joined(separator: "\n")
    }
}

/// The picture Trilium keeps of a note that isn't text, as an attachment found by its title (Trilium's
/// `NOTE_TYPE_IMAGE_ATTACHMENTS`). Previews, embeds and image links show it; the app makes it, the user doesn't.
enum TriliumNotePicture {
    static let canvasTitle = "canvas-export.svg"
    static let handwritingTitle = "handwriting-export.svg"

    /// The picture's attachment title for a note of the server's `type` and `mime`, or `nil` when its type has none.
    static func attachmentTitle(serverType: String?, mime: String?) -> String? {
        if TriliumHandwriting.isHandwriting(serverType: serverType, mime: mime) { return handwritingTitle }
        switch serverType {
        case "canvas": return canvasTitle
        case "mermaid": return "mermaid-export.svg"
        case "mindMap": return "mindmap-export.svg"
        case "spreadsheet": return "spreadsheet-export.png"
        case "plugin": return "plugin-export.svg"
        default: return nil
        }
    }
}
