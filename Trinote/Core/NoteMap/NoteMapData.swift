import Foundation

/// What a note map draws, by the value of its `#mapType` label.
enum NoteMapKind: String, Sendable {
    /// The notes within a number of links of the root (Trilium v0.109+).
    case linked = "rootLinks"
    /// The notes under the root and the links between them.
    case subtree = "link"
    /// The notes under the root as a tree.
    case tree
}

/// The answer of `POST /api/note-map/:id/rootLinks`, `/link` and `/tree`.
struct NoteMapResponse: Decodable, Sendable {
    struct Link: Decodable, Sendable {
        let sourceNoteId: String
        let targetNoteId: String
        /// The relation's; a tree's links have none.
        let name: String?
    }

    /// Id, title, type, colour and (v0.105+) icon class.
    let notes: [[String?]]
    let links: [Link]
    let noteIdToDescendantCountMap: [String: Int]?
}

/// A note map as the page draws it (`note-map.html`).
struct NoteMapGraph: Encodable, Equatable, Sendable {
    struct Node: Encodable, Equatable, Sendable {
        let id: String
        let name: String
        /// `#rrggbb`, where the note has a colour.
        let color: String?
        let icon: String
        let size: Double
    }

    struct Link: Encodable, Equatable, Sendable {
        let source: String
        let target: String
        let name: String
    }

    let rootId: String
    let kind: String
    let nodes: [Node]
    let links: [Link]

    /// Trilium asks before it draws a larger map.
    static let noteLimit = 4000

    /// The names of the relations drawn, sorted.
    var relationNames: [String] {
        Set(links.flatMap { $0.name.components(separatedBy: ", ") }).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    init(_ response: NoteMapResponse, kind: NoteMapKind, rootId: String) {
        self.rootId = rootId
        self.kind = kind.rawValue

        var pointedAt: [String: Int] = [:]
        for link in response.links { pointedAt[link.targetNoteId, default: 0] += 1 }
        func size(_ id: String) -> Double {
            let size: Double = if kind == .tree {
                // More for more notes below, ever more slowly.
                (response.noteIdToDescendantCountMap?[id] ?? 0) > 0
                    ? 5 + (log(Double(response.noteIdToDescendantCountMap?[id] ?? 0)) / log(1.5)).rounded() : 4
            } else {
                4 + min(Double(pointedAt[id] ?? 0).squareRoot(), 15)
            }
            return id == rootId ? max(8, size * 1.5) : size
        }

        var known = Set<String>()
        nodes = response.notes.compactMap { fields in
            guard let first = fields.first, let id = first, known.insert(id).inserted else { return nil }
            func field(_ index: Int) -> String? { fields.indices.contains(index) ? fields[index]?.nilIfEmpty : nil }
            return Node(
                id: id, name: field(1) ?? "", color: field(3).flatMap(TriliumNoteColorMapper.hex(for:)), icon: field(4) ?? "bx bx-note", size: size(id)
            )
        }

        // One line for all the relations from a note to another.
        var order: [[String]] = [], names: [[String]: [String]] = [:]
        for link in response.links where known.contains(link.sourceNoteId) && known.contains(link.targetNoteId) {
            let ends = [link.sourceNoteId, link.targetNoteId]
            if names[ends] == nil { order.append(ends) }
            if names[ends]?.contains(link.name ?? "") != true { names[ends, default: []].append(link.name ?? "") }
        }
        links = order.map { Link(source: $0[0], target: $0[1], name: (names[$0] ?? []).joined(separator: ", ")) }
    }
}

/// How a note map is set up. A note of the type Note Map keeps it in its labels.
struct NoteMapSettings: Equatable, Sendable {
    var kind = NoteMapKind.linked
    /// How many links away from the root notes may be, 1 to 5.
    var depth = Self.defaultDepth
    /// The relations left out.
    var excluded: [String] = []
    /// The only relations drawn; empty means all.
    var included: [String] = []
    /// Draws the map whatever its size.
    var showsAll = false

    static let defaultDepth = 2
    static let depths = 1...5

    /// `labels` are all that reach the note, its own first.
    init(labels: [AttributeItem], defaultKind: NoteMapKind) {
        func value(_ name: String) -> String? { labels.first { $0.type == .label && $0.name == name }?.value }
        func values(_ name: String) -> [String] { labels.filter { $0.type == .label && $0.name == name }.map(\.value).filter { !$0.isEmpty } }
        kind = value("mapType").flatMap(NoteMapKind.init) ?? defaultKind
        depth = value("mapDepth").flatMap { Int($0) }.flatMap { Self.depths.contains($0) ? $0 : nil } ?? Self.defaultDepth
        excluded = values("mapExcludeRelation")
        included = values("mapIncludeRelation")
        showsAll = CollectionNoteModels.isTruthyLabel(value("mapShowAllNotes"))
    }

    func draws(_ relation: String) -> Bool { !excluded.contains(relation) && (included.isEmpty || included.contains(relation)) }

    mutating func setDraws(_ relation: String, _ isDrawn: Bool) {
        if isDrawn {
            excluded.removeAll { $0 == relation }
            if !included.isEmpty, !included.contains(relation) { included.append(relation) }
        } else if !excluded.contains(relation) {
            excluded.append(relation)
        }
    }

    /// What changes in the note's own labels to go from `old` to this.
    func edits(from old: NoteMapSettings, own: [AttributeItem]) -> [OwnedAttributeEdit] {
        var edits: [OwnedAttributeEdit] = []
        func owned(_ name: String) -> [AttributeItem] { own.filter { $0.type == .label && $0.name == name } }
        func set(_ name: String, _ value: String?) {
            let existing = owned(name)
            guard let value else {
                edits += existing.map { .delete(attributeId: $0.attributeId) }
                return
            }
            let draft = AttributeDraft(type: .label, name: name, value: value, isInheritable: existing.first?.isInheritable ?? false)
            if let first = existing.first {
                if first.value != value { edits.append(.update(attributeId: first.attributeId, draft)) }
            } else {
                edits.append(.add(draft))
            }
        }
        func setAll(_ name: String, _ values: [String]) {
            let existing = owned(name)
            edits += existing.filter { !values.contains($0.value) }.map { .delete(attributeId: $0.attributeId) }
            edits += values.filter { value in !existing.contains { $0.value == value } }.map { .add(AttributeDraft(type: .label, name: name, value: $0)) }
        }
        if kind != old.kind { set("mapType", kind.rawValue) }
        if depth != old.depth { set("mapDepth", String(depth)) }
        if excluded != old.excluded { setAll("mapExcludeRelation", excluded) }
        if included != old.included { setAll("mapIncludeRelation", included) }
        if showsAll != old.showsAll { set("mapShowAllNotes", showsAll ? "" : nil) }
        return edits
    }
}
