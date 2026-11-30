import Foundation
import PDFKit

/// A place inside a note that "Link to Block" can point a link at: a heading or paragraph of a text note, an anchor,
/// a heading of a Markdown note, or a page of a PDF. Each becomes the link parameters Trilium reads
/// (`LINK_TARGET_PARAMS`): `?block=`, `?bookmark=`, `?page=`.
struct NoteLinkTarget: Identifiable, Equatable {
    enum Source: Equatable {
        /// A heading or paragraph of a text note. It gets a block id when it has none.
        case block(NoteBlock)
        /// A named anchor of a text note: `<a id="name"></a>`.
        case anchor(String)
        /// A target the server listed (Trilium v0.108+), such as a heading of a Markdown note. `index` is its place
        /// among the targets of its `kind`; without `params` the server gives it a reference when it's picked.
        case listed(kind: String, index: Int, params: [String: String]?)
        /// A page of a PDF, counted from 1.
        case page(Int)
    }

    /// Which part of the list a target belongs in.
    enum Group: Int, CaseIterable {
        case blocks, outline, anchors, pages

        /// The part's heading, shown when a note's targets fall into more than one part.
        var title: String {
            switch self {
            case .blocks: return String(localized: "Headings and Paragraphs", comment: "Link to Block: a group of targets")
            case .outline: return String(localized: "Outline", comment: "Link to Block: the headings of a PDF or Markdown note")
            case .anchors: return String(localized: "Anchors", comment: "Link to Block: the named anchors of a note")
            case .pages: return String(localized: "Pages", comment: "Link to Block: the pages of a PDF")
            }
        }
    }

    let id: Int
    let text: String
    /// A heading's depth, which indents it; `nil` for anything that isn't a heading.
    let headingLevel: Int?
    let group: Group
    let source: Source

    /// The link parameters of a target that needs nothing written first, or `nil` when it does (a block without an
    /// id, a listed heading without a reference).
    var readyLinkParams: [String: String]? {
        switch source {
        case .block(let block): return block.blockId.map { ["block": $0] }
        case .anchor(let name): return ["bookmark": name]
        case .listed(_, _, let params): return params
        case .page(let page): return ["page": String(page)]
        }
    }
}

enum NoteLinkTargets {
    /// The headings and paragraphs of a text note, then its anchors.
    static func text(blocks: [NoteBlock], anchors: [String]) -> [NoteLinkTarget] {
        var targets = blocks.enumerated().map { index, block in
            NoteLinkTarget(id: index, text: block.text, headingLevel: block.headingLevel, group: .blocks, source: .block(block))
        }
        for name in anchors {
            targets.append(NoteLinkTarget(id: targets.count, text: name, headingLevel: nil, group: .anchors, source: .anchor(name)))
        }
        return targets
    }

    /// What the server listed for a note (a Markdown note's headings and anchors), in its order. A target's index
    /// counts the targets of its own kind, as `POST /api/notes/:noteId/references` takes it.
    static func listed(_ response: NoteReferencesResponse) -> [NoteLinkTarget] {
        var countByKind: [String: Int] = [:]
        var targets: [NoteLinkTarget] = []
        for target in response.targets {
            let index = countByKind[target.kind, default: 0]
            countByKind[target.kind] = index + 1
            let isAnchor = target.kind == "anchor"
            // An anchor that can't be linked as it is has no reference to be given either.
            if isAnchor, target.params == nil { continue }
            targets.append(NoteLinkTarget(
                id: targets.count,
                text: target.title,
                headingLevel: isAnchor ? nil : (target.level ?? 1),
                group: isAnchor ? .anchors : .outline,
                source: .listed(kind: target.kind, index: index, params: target.params)
            ))
        }
        return targets
    }

    /// The outline entries of a PDF that lead to a page, then every page.
    static func pdf(_ document: PDFDocument) -> [NoteLinkTarget] {
        var targets: [NoteLinkTarget] = []
        if let root = document.outlineRoot {
            appendOutline(of: root, level: 1, in: document, to: &targets)
        }
        for index in 0..<document.pageCount {
            let title = String(format: String(localized: "Page %lld", comment: "Link to Block: a page of a PDF, and the text of a link to it"), index + 1)
            targets.append(NoteLinkTarget(id: targets.count, text: title, headingLevel: nil, group: .pages, source: .page(index + 1)))
        }
        return targets
    }

    /// Outlines beyond this many entries are cut off: the pages below them still reach everything.
    private static let maxOutlineEntries = 2000

    private static func appendOutline(of parent: PDFOutline, level: Int, in document: PDFDocument, to targets: inout [NoteLinkTarget]) {
        for index in 0..<parent.numberOfChildren {
            guard targets.count < maxOutlineEntries, let entry = parent.child(at: index) else { return }
            let title = (entry.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, let page = entry.destination?.page {
                let pageIndex = document.index(for: page)
                if pageIndex != NSNotFound {
                    targets.append(NoteLinkTarget(
                        id: targets.count, text: title, headingLevel: min(level, 6), group: .outline, source: .page(pageIndex + 1)
                    ))
                }
            }
            appendOutline(of: entry, level: level + 1, in: document, to: &targets)
        }
    }
}

/// The named anchors of a text note's stored HTML: `<a>` elements with an `id` or a `name` and no `href`, which is
/// what Trilium's bookmarks are saved as and what a `?bookmark=` link lands on.
enum NoteAnchorOutline {
    private static let anchorTag = try! NSRegularExpression(pattern: #"<a\b([^>]*)>"#, options: [.caseInsensitive])
    private static let attribute = try! NSRegularExpression(
        pattern: #"(?:^|\s)(href|id|name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: [.caseInsensitive]
    )

    /// Each name once, sorted as Trilium lists them.
    static func names(in html: String) -> [String] {
        guard html.range(of: "<a", options: .caseInsensitive) != nil else { return [] }
        let ns = html as NSString
        var names = Set<String>()
        for tag in anchorTag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let attributes = ns.substring(with: tag.range(at: 1))
            let inner = attributes as NSString
            var values: [String: String] = [:]
            for match in attribute.matches(in: attributes, range: NSRange(location: 0, length: inner.length)) {
                let key = inner.substring(with: match.range(at: 1)).lowercased()
                let value = (2...4).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map { inner.substring(with: $0) } ?? ""
                if values[key] == nil { values[key] = value }
            }
            guard values["href"] == nil else { continue }
            let raw = values["id"].flatMap { $0.isEmpty ? nil : $0 } ?? values["name"] ?? ""
            let name = NotePlainText.fromHTML(raw.replacingOccurrences(of: "<", with: "&lt;"))
            if !name.isEmpty { names.insert(name) }
        }
        return names.sorted { $0.localizedCompare($1) == .orderedAscending }
    }
}
