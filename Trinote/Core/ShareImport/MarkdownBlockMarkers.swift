import Foundation

/// Trilium v0.108+ block markers in a Markdown note's source: `<a data-trilium-block-id="ID"></a>`, the Markdown form
/// of a text note's `data-trilium-block-id` attribute (`formatBlockMarker` and `BLOCK_MARKER_SOURCE` in Trilium's
/// `packages/commons/src/lib/block_reference.ts`). A link to a heading or paragraph of the note is `#root/…?block=ID`.
/// Trilium writes the marker at the end of the block's line, inside a table's first cell, or on a line of its own above
/// a block that has no line to end (a list, a fence, a quote).
///
/// The preview takes the markers out of the source and puts the id on the block each one marks, so they don't show as
/// text and a link lands on its block. The source itself is never changed.
enum MarkdownBlockMarkers {
    /// A marker taken out of the source.
    struct Mark: Equatable {
        /// The 0-based source line it was on.
        let line: Int
        let id: String
        /// On a line of its own: it marks the block that follows. Otherwise it marks the block its line is in.
        let isOwnLine: Bool
    }

    /// Trilium's `LENIENT_BLOCK_MARKER`: either quote or none, a self-closed tag, an opening tag alone.
    private static let markerSource =
        #"<a\s+data-trilium-block-id\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>=`]+))\s*/?>(?:\s*</a\s*>)?"#

    private static let marker = try! NSRegularExpression(pattern: markerSource, options: [.caseInsensitive])
    private static let markerWithLeadingSpace = try! NSRegularExpression(
        pattern: "[ \\t]*" + markerSource, options: [.caseInsensitive]
    )
    private static let sourceLine = try! NSRegularExpression(pattern: #" data-source-line="(\d+)""#)

    /// `text` without its markers and the spaces in front of each (Trilium's `stripBlockMarkers`).
    static func stripping(_ text: String) -> String {
        guard mayHoldMarker(text) else { return text }
        let ns = text as NSString
        return markerWithLeadingSpace.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: ns.length), withTemplate: ""
        )
    }

    /// Takes the markers out of `lines` and returns them. Fenced code keeps its text as written, since a marker
    /// there is code. A line left empty stays as an empty line, so the line numbers after it don't move.
    static func extract(from lines: inout [String]) -> [Mark] {
        var marks: [Mark] = []
        var fence: String?
        for index in lines.indices {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fenceCharacter = trimmed.first!
                fence = String(trimmed.prefix(while: { $0 == fenceCharacter }))
                continue
            }
            guard mayHoldMarker(line) else { continue }
            let ns = line as NSString
            let matches = markerWithLeadingSpace.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let stripped = markerWithLeadingSpace.stringByReplacingMatches(
                in: line, range: NSRange(location: 0, length: ns.length), withTemplate: ""
            )
            let isOwnLine = isBlank(afterBlockPrefixOf: stripped)
            for match in matches {
                let raw = (1...3).lazy
                    .map { match.range(at: $0) }
                    .first { $0.location != NSNotFound }
                    .map { ns.substring(with: $0) } ?? ""
                if let id = decodedId(raw) {
                    marks.append(Mark(line: index, id: id, isOwnLine: isOwnLine))
                }
            }
            // A marker line inside a quote keeps its `>`, so the quote isn't cut in two.
            lines[index] = stripped
        }
        return marks
    }

    /// Writes each mark's id on the block it marks, in HTML whose blocks carry `data-source-line`. A marker at the
    /// end of a line marks the innermost block that starts on or before its line; a marker on its own line marks the
    /// next block. A block takes one id, as in Trilium, where a second marker loses to the first.
    static func applying(_ marks: [Mark], to html: String) -> String {
        guard !marks.isEmpty else { return html }
        let ns = html as NSString
        // Each block's source line and where its mark ends, in document order.
        let blocks: [(line: Int, end: Int)] = sourceLine
            .matches(in: html, range: NSRange(location: 0, length: ns.length))
            .compactMap { match in
                Int(ns.substring(with: match.range(at: 1))).map { ($0, match.range.location + match.range.length) }
            }
        guard !blocks.isEmpty else { return html }

        var idByOffset: [Int: String] = [:]
        for mark in marks {
            let target: Int?
            if mark.isOwnLine {
                target = blocks.first { $0.line > mark.line }?.end
            } else {
                let line = blocks.lazy.map(\.line).filter { $0 <= mark.line }.max()
                target = line.flatMap { line in blocks.last { $0.line == line }?.end }
            }
            if let target, idByOffset[target] == nil {
                idByOffset[target] = mark.id
            }
        }

        let result = NSMutableString(string: html)
        for (offset, id) in idByOffset.sorted(by: { $0.key > $1.key }) {
            result.insert(" data-trilium-block-id=\"\(escapedAttribute(id))\"", at: offset)
        }
        return result as String
    }

    private static func mayHoldMarker(_ text: String) -> Bool {
        text.range(of: "data-trilium-block-id", options: .caseInsensitive) != nil
    }

    /// Whether nothing is left on a line once its quote and list markers are set aside: `> ` and `- ` in front of a
    /// marker still leave it on a line of its own.
    private static func isBlank(afterBlockPrefixOf line: String) -> Bool {
        line.trimmingCharacters(in: CharacterSet(charactersIn: " \t>")).isEmpty
    }

    /// Trilium's `decodeBlockMarkerId`: the value with its character references read, valid when it isn't empty and
    /// holds no colon (a colon joins the two ends of a range).
    private static func decodedId(_ raw: String) -> String? {
        let id = NotePlainText.fromHTML(raw.replacingOccurrences(of: "<", with: "&lt;"))
        guard !id.isEmpty, !id.contains(":") else { return nil }
        return id
    }

    private static func escapedAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
