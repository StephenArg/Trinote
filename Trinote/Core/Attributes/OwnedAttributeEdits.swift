import Foundation

/// An attribute as the Attributes sheet edits it: what `PUT /api/notes/:id/attributes` takes for one row.
struct AttributeDraft: Equatable, Sendable {
    var type: AttributeItem.AttributeKind
    var name: String
    var value: String
    var isInheritable: Bool

    init(type: AttributeItem.AttributeKind, name: String, value: String = "", isInheritable: Bool = false) {
        self.type = type
        self.name = name
        self.value = value
        self.isInheritable = isInheritable
    }

    init(_ attribute: AttributeItem) {
        self.init(type: attribute.type, name: attribute.name, value: attribute.value, isInheritable: attribute.isInheritable)
    }

    var update: OwnedAttributeUpdate {
        OwnedAttributeUpdate(type: type.rawValue, name: name, value: value, isInheritable: isInheritable)
    }
}

/// One change to a note's own attributes.
enum OwnedAttributeEdit: Equatable, Sendable {
    case add(AttributeDraft)
    case update(attributeId: String, AttributeDraft)
    case delete(attributeId: String)
    /// To `index` among the attributes the sheet lists (auto-link ones aren't listed).
    case move(attributeId: String, toIndex: Int)
    /// Several changes saved as one list, applied in order (the reminder form's `#reminder` and `#notificationGroup`).
    indirect case batch([OwnedAttributeEdit])

    /// The names of the attributes the edit adds, changes or removes, read from the note's attributes before it.
    func touchedNames(in current: [AttributeItem]) -> [String] {
        switch self {
        case .add(let draft):
            return [draft.name]
        case .update(let attributeId, let draft):
            return [draft.name] + current.filter { $0.attributeId == attributeId }.map(\.name)
        case .delete(let attributeId):
            return current.filter { $0.attributeId == attributeId }.map(\.name)
        case .move:
            return []
        case .batch(let edits):
            return edits.flatMap { $0.touchedNames(in: current) }
        }
    }
}

/// Desktop's attribute editor saves the note's whole list of own attributes. The app does the same, but applies each
/// change to a copy of the list fetched just before saving, by attribute id, so an attribute added or changed on
/// another device in the meantime isn't lost.
enum OwnedAttributeEdits {
    enum Failure: Error, Equatable {
        /// The attribute being changed is gone (deleted or re-created on another device).
        case changedElsewhere
    }

    /// The list to send for `edit`, from the note's current own attributes. Attributes Trilium keeps in step with the
    /// content (`internalLink`, …) and the reminder code's own labels (`reminder:state`, …) are left out: the server
    /// keeps them whatever the list says.
    static func apply(_ edit: OwnedAttributeEdit, to current: [AttributeItem]) throws -> [OwnedAttributeUpdate] {
        var rows: [Row] = editable(current).map { ($0.attributeId, AttributeDraft($0)) }
        try apply(edit, to: &rows)
        return rows.map(\.draft.update)
    }

    private typealias Row = (id: String?, draft: AttributeDraft)

    private static func apply(_ edit: OwnedAttributeEdit, to rows: inout [Row]) throws {
        switch edit {
        case .add(let draft):
            rows.append((nil, draft))
        case .update(let attributeId, let draft):
            guard let index = rows.firstIndex(where: { $0.id == attributeId }) else { throw Failure.changedElsewhere }
            rows[index].draft = draft
        case .delete(let attributeId):
            guard let index = rows.firstIndex(where: { $0.id == attributeId }) else { throw Failure.changedElsewhere }
            rows.remove(at: index)
        case .move(let attributeId, let toIndex):
            guard let index = rows.firstIndex(where: { $0.id == attributeId }) else { throw Failure.changedElsewhere }
            let row = rows.remove(at: index)
            rows.insert(row, at: min(max(toIndex, 0), rows.count))
        case .batch(let edits):
            for edit in edits {
                try apply(edit, to: &rows)
            }
        }
    }

    /// The attributes the sheet lists and edits, in position order.
    static func editable(_ attributes: [AttributeItem]) -> [AttributeItem] {
        attributes
            .filter { !AttributeNames.isManagedByTrilium(type: $0.type, name: $0.name) }
            .sorted { $0.position < $1.position }
    }
}
