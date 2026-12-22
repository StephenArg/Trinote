import Foundation

/// A note's body as the lines a widget shows (issue #49): Trilium's to-do lists with their ticks, headings, bullets and
/// numbered items, and paragraphs, from a text note's HTML or a Markdown note; a code note's first lines; a
/// handwriting note's text boxes. Other types have no text to show.
enum NoteWidgetText {
    /// The lines a widget can scroll through, a page at a time.
    static let maxLines = 200
    static let maxLineLength = 200

    /// The preview lines, or nil for a note whose type has no text to show.
    static func lines(noteType: String, mime: String, body: Data?) -> [NoteWidgetLine]? {
        let type = NoteType(serverType: noteType)
        if TriliumHandwriting.isHandwriting(serverType: noteType, mime: mime) {
            let text = body.flatMap { String(data: $0, encoding: .utf8) }.map(TriliumHandwriting.textBoxPlainText(json:)) ?? ""
            let lines = plainLines(text)
            return lines.isEmpty ? nil : lines
        }
        switch type {
        case .text:
            return fromHTML(body.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        case .code where CodeNoteLanguage.isMarkdownMime(mime), .markdown:
            return fromMarkdown(body.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        case .code, .mermaid:
            return plainLines(body.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        default:
            return nil
        }
    }

    // MARK: HTML

    private static let blockTags = "p|div|h[1-6]|li|ul|ol|br|blockquote|pre|tr|table|section|figure|figcaption|hr|aside|details|summary|dd|dt"
    static let blockTagPattern = try! NSRegularExpression(
        pattern: "<\\s*(/?)\\s*(\(blockTags))\\b([^>]*)>", options: [.caseInsensitive]
    )

    private struct ListLevel {
        let isTodo: Bool
        let isOrdered: Bool
        var count = 0
    }

    /// Trilium's stored HTML (CKEditor's markup): `ul.todo-list` items are to-dos, ticked when their checkbox is
    /// `checked`; other list items are bullets or numbered.
    static func fromHTML(_ html: String) -> [NoteWidgetLine] {
        var source = html
        for pattern in ["<style[^>]*>[\\s\\S]*?</style>", "<script[^>]*>[\\s\\S]*?</script>", "<!--[\\s\\S]*?-->"] {
            source = source.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        source = source.replacingOccurrences(of: "\"data:[^\"]*\"", with: "\"\"", options: .regularExpression)

        var lines: [NoteWidgetLine] = []
        var lists: [ListLevel] = []
        var buffer = ""
        var kind = NoteWidgetLine.Kind.paragraph
        var marker: String?
        var level = 0
        /// A to-do item's tick when its checkbox and its text are in blocks of their own (the editor's markup).
        var itemChecked: Bool?
        /// The to-do items so far, empty ones too (`NoteWidgetTodoEditor` counts them alike), and the current one's place.
        var todoCount = 0
        var itemTodoIndex: Int?

        func flush() {
            let raw = buffer
            buffer = ""
            if kind == .todo, raw.range(of: "<input", options: .caseInsensitive) != nil {
                itemChecked = isChecked(itemHTML: raw)
            }
            // The checkbox is the line's tick, not part of its text (plain text draws it as ☑/☐).
            let withoutCheckboxes = raw.replacingOccurrences(of: "<input[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
            let text = collapse(NotePlainText.fromHTML(withoutCheckboxes))
            guard !text.isEmpty, lines.count < maxLines else { return }
            let checked = kind == .todo ? (itemChecked ?? false) : nil
            lines.append(NoteWidgetLine(
                kind: kind, text: clip(text), isChecked: checked, level: level, marker: marker,
                todoIndex: kind == .todo ? itemTodoIndex : nil
            ))
            if kind == .todo || kind == .bullet {
                // Later lines of the same item continue it.
                kind = .paragraph
                marker = nil
                level += 1
            }
        }

        let ns = source as NSString
        var position = 0
        for match in blockTagPattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            buffer += ns.substring(with: NSRange(location: position, length: match.range.location - position))
            position = match.range.location + match.range.length
            let isClosing = ns.substring(with: match.range(at: 1)) == "/"
            let tag = ns.substring(with: match.range(at: 2)).lowercased()
            let attributes = ns.substring(with: match.range(at: 3))
            switch tag {
            case "ul", "ol":
                flush()
                if isClosing {
                    if !lists.isEmpty { lists.removeLast() }
                } else {
                    // Trilium's `ul.todo-list`, or the editor's `ul[data-type="taskList"]`.
                    let isTodo = tag == "ul"
                        && (attributes.range(of: "todo-list", options: .caseInsensitive) != nil
                            || attributes.range(of: "taskList", options: .caseInsensitive) != nil)
                    lists.append(ListLevel(isTodo: isTodo, isOrdered: tag == "ol"))
                }
                kind = .paragraph
                marker = nil
                level = max(lists.count - 1, 0)
            case "li":
                flush()
                itemChecked = nil
                itemTodoIndex = nil
                if isClosing {
                    kind = .paragraph
                    marker = nil
                    level = max(lists.count - 1, 0)
                } else {
                    level = max(lists.count - 1, 0)
                    if attributes.range(of: "data-checked=\"true\"", options: .caseInsensitive) != nil { itemChecked = true }
                    if var list = lists.popLast() {
                        list.count += 1
                        if list.isTodo {
                            kind = .todo
                            marker = nil
                            itemTodoIndex = todoCount
                            todoCount += 1
                        } else {
                            kind = .bullet
                            marker = list.isOrdered ? "\(list.count)." : nil
                        }
                        lists.append(list)
                    } else {
                        kind = .bullet
                        marker = nil
                    }
                }
            case let heading where heading.hasPrefix("h") && heading.count == 2:
                flush()
                kind = isClosing ? .paragraph : .heading
                marker = nil
            default:
                // A block boundary: the text so far is a line of its own, in the list item or heading it's in.
                flush()
            }
        }
        buffer += ns.substring(from: position)
        flush()
        return lines
    }

    /// Whether a to-do item's checkbox is ticked: Trilium writes `checked="checked"` on its `<input>`.
    static func isChecked(itemHTML: String) -> Bool {
        guard let input = itemHTML.range(of: "<input[^>]*>", options: [.regularExpression, .caseInsensitive]) else { return false }
        return itemHTML[input].range(of: "\\bchecked\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Markdown

    static let todoPattern = try! NSRegularExpression(pattern: "^(\\s*)[-*+]\\s+\\[([ xX])\\]\\s+(.*)$")
    private static let bulletPattern = try! NSRegularExpression(pattern: "^(\\s*)[-*+]\\s+(.*)$")
    private static let numberedPattern = try! NSRegularExpression(pattern: "^(\\s*)(\\d+)[.)]\\s+(.*)$")
    private static let headingPattern = try! NSRegularExpression(pattern: "^#{1,6}\\s+(.*?)\\s*#*\\s*$")

    static func fromMarkdown(_ markdown: String) -> [NoteWidgetLine] {
        var lines: [NoteWidgetLine] = []
        var inFence = false
        var todoCount = 0
        for rawLine in MarkdownBlockMarkers.stripping(markdown).components(separatedBy: .newlines) {
            guard lines.count < maxLines else { break }
            if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                let text = rawLine.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { lines.append(NoteWidgetLine(kind: .paragraph, text: clip(text))) }
                continue
            }
            let ns = rawLine as NSString
            let range = NSRange(location: 0, length: ns.length)
            func group(_ match: NSTextCheckingResult, _ index: Int) -> String { ns.substring(with: match.range(at: index)) }
            func indentLevel(_ indent: String) -> Int { indent.replacingOccurrences(of: "\t", with: "  ").count / 2 }
            if let match = todoPattern.firstMatch(in: rawLine, range: range) {
                let todoIndex = todoCount
                todoCount += 1
                let text = inline(group(match, 3))
                guard !text.isEmpty else { continue }
                lines.append(NoteWidgetLine(
                    kind: .todo, text: clip(text), isChecked: group(match, 2) != " ", level: indentLevel(group(match, 1)),
                    todoIndex: todoIndex
                ))
            } else if let match = headingPattern.firstMatch(in: rawLine, range: range) {
                let text = inline(group(match, 1))
                if !text.isEmpty { lines.append(NoteWidgetLine(kind: .heading, text: clip(text))) }
            } else if let match = bulletPattern.firstMatch(in: rawLine, range: range) {
                let text = inline(group(match, 2))
                if !text.isEmpty { lines.append(NoteWidgetLine(kind: .bullet, text: clip(text), level: indentLevel(group(match, 1)))) }
            } else if let match = numberedPattern.firstMatch(in: rawLine, range: range) {
                let text = inline(group(match, 3))
                if !text.isEmpty {
                    lines.append(NoteWidgetLine(kind: .bullet, text: clip(text), level: indentLevel(group(match, 1)), marker: group(match, 2) + "."))
                }
            } else {
                let text = inline(rawLine.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "^>\\s*", with: "", options: .regularExpression))
                if !text.isEmpty { lines.append(NoteWidgetLine(kind: .paragraph, text: clip(text))) }
            }
        }
        return lines
    }

    /// Markdown's inline marks taken out: links show their text, emphasis and code marks go.
    static func inline(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        for mark in ["**", "__", "~~", "`"] {
            result = result.replacingOccurrences(of: mark, with: "")
        }
        return collapse(result)
    }

    // MARK: Plain text

    static func plainLines(_ text: String) -> [NoteWidgetLine] {
        var lines: [NoteWidgetLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            lines.append(NoteWidgetLine(kind: .paragraph, text: clip(line)))
            if lines.count == maxLines { break }
        }
        return lines
    }

    static func collapse(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clip(_ text: String) -> String {
        text.count > maxLineLength ? String(text.prefix(maxLineLength - 1)) + "…" : text
    }
}
