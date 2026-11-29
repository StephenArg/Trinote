import XCTest
import SwiftData
@testable import Trinote

final class TreeLogicTests: XCTestCase {

    // MARK: - NoteItem

    func testNoteItemFromResponse() {
        let response = TestFixtures.noteResponse(id: "n1", title: "Hello", childNoteIds: ["c1"], childBranchIds: ["b1"])
        let item = NoteItem(from: response)
        XCTAssertEqual(item.noteId, "n1")
        XCTAssertEqual(item.title, "Hello")
        XCTAssertEqual(item.type, .text)
        XCTAssertTrue(item.hasChildren)
        XCTAssertFalse(item.isRoot)
    }

    /// Desktop-style geo map: Trilium `type=book` with `#viewType=geoMap` on the note.
    func testSemanticGeoMapBookWithViewTypeLabel() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "gm1", type: "label", name: "viewType", value: "geoMap",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "a2", noteId: "gm1", type: "label", name: "collection", value: "",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "gm1", title: "Map", type: "book", mime: "text/html", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isSemanticGeoMap)
        XCTAssertFalse(item.isTriliumCollectionNote)
        XCTAssertEqual(item.viewTypeLabelValue, "geoMap")
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.geoMap.displayName)
        XCTAssertEqual(item.iconFallbackNoteType.iconName, NoteType.geoMap.iconName)
    }

    func testSemanticGeoMapViewTypeCaseInsensitive() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "gm2", type: "label", name: "viewType", value: "GEOMAP",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "gm2", title: "M", type: "book", attributes: attrs)
        XCTAssertTrue(NoteItem(from: response).isSemanticGeoMap)
    }

    /// Desktop default: `book` + `~template` → `_template_geo_map` without `#viewType` (matches Trilium’s built-in geographic map template).
    func testSemanticGeoMapBookWithTemplateRelationOnly() {
        let attrs = [
            AttributeResponse(
                attributeId: "t1", noteId: "gm3", type: "relation", name: "template", value: "_template_geo_map",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "h1", noteId: "gm3", type: "label", name: "hidePromotedAttributes", value: "",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "gm3", title: "Trilium", type: "book", mime: "", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertEqual(item.templateRelationValue, "_template_geo_map")
        XCTAssertNil(item.viewTypeLabelValue)
        XCTAssertTrue(item.isSemanticGeoMap)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.geoMap.displayName)
    }

    /// Server may store the type as `file` when a template is applied; the `~template` relation is the reliable signal.
    func testSemanticGeoMapFileTypeWithTemplateRelation() {
        let attrs = [
            AttributeResponse(
                attributeId: "t1", noteId: "gm4", type: "relation", name: "template", value: "_template_geo_map",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "gm4", title: "Map", type: "file", mime: "application/json", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isSemanticGeoMap)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.geoMap.displayName)
    }

    /// Calendar journal root is `book` + `#calendarRoot`; must not be classified as geo map.
    func testCalendarRootBookIsNotSemanticGeoMapEvenWithViewType() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "cal1", type: "label", name: "calendarRoot", value: "",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "a2", noteId: "cal1", type: "label", name: "viewType", value: "calendar",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "cal1", title: "Journal", type: "book", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isCalendarRoot)
        XCTAssertFalse(item.isSemanticGeoMap)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.book.displayName)
    }

    func testFlattenOmitsCalendarRootDescendantsWhenHidingChildren() {
        let yearNote = NoteItem(
            noteId: "year2026", title: "2026", type: .book, mime: "text/html",
            isProtected: false, dateCreated: "", dateModified: "",
            parentNoteIds: ["journal"], childNoteIds: [], parentBranchIds: ["b-year"], childBranchIds: [],
            attributes: []
        )
        let yearNode = TreeNode(
            branch: BranchItem(branchId: "b-year", noteId: "year2026", parentNoteId: "journal", prefix: nil, notePosition: 10, isExpanded: true),
            note: yearNote
        )
        let journalNote = NoteItem(
            noteId: "journal", title: "Journal", type: .book, mime: "text/html",
            isProtected: false, dateCreated: "", dateModified: "",
            parentNoteIds: ["root"], childNoteIds: ["year2026"], parentBranchIds: ["b-journal"], childBranchIds: ["b-year"],
            attributes: [
                AttributeItem(
                    attributeId: "cal", noteId: "journal", type: .label, name: "calendarRoot",
                    value: "", position: 0, isInheritable: false
                )
            ]
        )
        let journalNode = TreeNode(
            branch: BranchItem(branchId: "b-journal", noteId: "journal", parentNoteId: "root", prefix: nil, notePosition: 10, isExpanded: true),
            note: journalNote,
            children: [yearNode]
        )
        let otherNote = NoteItem(
            noteId: "other", title: "Other", type: .text, mime: "text/html",
            isProtected: false, dateCreated: "", dateModified: "",
            parentNoteIds: ["root"], childNoteIds: [], parentBranchIds: ["b-other"], childBranchIds: [],
            attributes: []
        )
        let otherNode = TreeNode(
            branch: BranchItem(branchId: "b-other", noteId: "other", parentNoteId: "root", prefix: nil, notePosition: 20, isExpanded: false),
            note: otherNote
        )

        let hidden = TreeViewModel.flatten([journalNode, otherNode], hideCalendarRootChildren: true)
        XCTAssertEqual(hidden.map { $0.node.note.noteId }, ["journal", "other"])

        let shown = TreeViewModel.flatten([journalNode, otherNode], hideCalendarRootChildren: false)
        XCTAssertEqual(shown.map { $0.node.note.noteId }, ["journal", "year2026", "other"])
    }

    /// A note cloned under two expanded parents lists the same child branch twice. Rows of an animated `List` need
    /// unique ids, so a row's id is its path of branch ids.
    func testFlattenGivesRowsUnderExpandedClonesDistinctIds() {
        func note(_ id: String) -> NoteItem {
            NoteItem(
                noteId: id, title: id, type: .text, mime: "text/html",
                isProtected: false, dateCreated: "", dateModified: "",
                parentNoteIds: [], childNoteIds: [], parentBranchIds: [], childBranchIds: [],
                attributes: []
            )
        }
        let child = TreeNode(
            branch: BranchItem(branchId: "bc", noteId: "c", parentNoteId: "p", prefix: nil, notePosition: 0, isExpanded: false),
            note: note("c")
        )
        let firstClone = TreeNode(
            branch: BranchItem(branchId: "b1", noteId: "p", parentNoteId: "root", prefix: nil, notePosition: 0, isExpanded: true),
            note: note("p"),
            children: [child]
        )
        let secondClone = TreeNode(
            branch: BranchItem(branchId: "b2", noteId: "p", parentNoteId: "other", prefix: nil, notePosition: 1, isExpanded: true),
            note: note("p"),
            children: [child]
        )
        let rows = TreeViewModel.flatten([firstClone, secondClone])
        XCTAssertEqual(rows.map(\.id), ["b1", "b1/bc", "b2", "b2/bc"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(rows.map(\.depth), [0, 1, 0, 1])
    }

    // MARK: - Drag reorder

    /// A (open: A1, A2 (open: A2x), A3), B
    private func dragRows() -> [FlatTreeNode] {
        func row(_ id: String, _ depth: Int) -> FlatTreeNode {
            let note = NoteItem(
                noteId: id, title: id, type: .text, mime: "text/html",
                isProtected: false, dateCreated: "", dateModified: "",
                parentNoteIds: [], childNoteIds: [], parentBranchIds: ["b-\(id)"], childBranchIds: [],
                attributes: []
            )
            let branch = BranchItem(branchId: "b-\(id)", noteId: id, parentNoteId: "p", prefix: nil, notePosition: 0, isExpanded: true)
            return FlatTreeNode(node: TreeNode(branch: branch, note: note), depth: depth)
        }
        return [row("A", 0), row("A1", 1), row("A2", 1), row("A2x", 2), row("A3", 1), row("B", 0)]
    }

    func testDraggingANestedNoteReordersItAmongItsSiblings() {
        let rows = dragRows()
        typealias Move = TreeViewModel.SiblingMove
        // A3 above A1.
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 4, to: 1), Move(parentIndex: 0, fromSibling: 2, toSibling: 0))
        // A1 below A2 (dropped before A3), and to the end of A's rows.
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 1, to: 4), Move(parentIndex: 0, fromSibling: 0, toSibling: 1))
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 1, to: 5), Move(parentIndex: 0, fromSibling: 0, toSibling: 2))
        // Dropped between A2 and its open child: after A2.
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 1, to: 3), Move(parentIndex: 0, fromSibling: 0, toSibling: 1))
        // A3 dropped just above itself (inside A2's rows): no change, so the caller puts the row back.
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 4, to: 3), Move(parentIndex: 0, fromSibling: 2, toSibling: 2))
    }

    func testDroppingOutsideTheParentIsNotAReorder() {
        let rows = dragRows()
        XCTAssertNil(TreeViewModel.siblingMove(in: rows, from: 1, to: 0), "above its own parent")
        XCTAssertNil(TreeViewModel.siblingMove(in: rows, from: 1, to: 6), "below the next top-level note")
        XCTAssertNil(TreeViewModel.siblingMove(in: rows, from: 3, to: 1), "into another level of the same parent")
    }

    func testDraggingTopLevelNotesSkipsOverOpenSubtrees() {
        let rows = dragRows()
        typealias Move = TreeViewModel.SiblingMove
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 5, to: 0), Move(parentIndex: nil, fromSibling: 1, toSibling: 0))
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 0, to: 6), Move(parentIndex: nil, fromSibling: 0, toSibling: 1))
        XCTAssertEqual(TreeViewModel.siblingMove(in: rows, from: 5, to: 3), Move(parentIndex: nil, fromSibling: 1, toSibling: 1), "dropped inside A's rows: stays after A")
    }

    func testShowsExpandChevronTreatsCalendarRootAsLeafWhenHidingChildren() {
        XCTAssertFalse(
            TreeViewModel.showsExpandChevron(hasChildren: true, isCalendarRoot: true, hideCalendarRootChildren: true)
        )
        XCTAssertTrue(
            TreeViewModel.showsExpandChevron(hasChildren: true, isCalendarRoot: true, hideCalendarRootChildren: false)
        )
        XCTAssertTrue(
            TreeViewModel.showsExpandChevron(hasChildren: true, isCalendarRoot: false, hideCalendarRootChildren: true)
        )
        XCTAssertFalse(
            TreeViewModel.showsExpandChevron(hasChildren: false, isCalendarRoot: true, hideCalendarRootChildren: false)
        )
    }

    func testNativeGeoMapTypeIsSemanticGeoMap() {
        let response = TestFixtures.noteResponse(id: "g1", title: "G", type: "geoMap", mime: "application/json")
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isSemanticGeoMap)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.geoMap.displayName)
    }

    func testRootNoteDetection() {
        let response = TestFixtures.noteResponse(id: "root", title: "Root", parentNoteIds: [], childNoteIds: ["c1"])
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isRoot)
    }

    func testClonedNoteHasMultipleParents() {
        let response = TestFixtures.noteResponse(
            id: "cloned",
            title: "Cloned",
            parentNoteIds: ["p1", "p2"]
        )
        let item = NoteItem(from: response)
        XCTAssertEqual(item.parentNoteIds.count, 2)
        XCTAssertEqual(item.parentBranchIds.count, 2)
    }

    // MARK: - TreeNode

    func testTreeNodeTitleNoPrefix() {
        let node = makeNode(branchPrefix: nil, noteTitle: "My Note")
        XCTAssertEqual(node.title, "My Note")
    }

    func testTreeNodeTitleWithPrefix() {
        let node = makeNode(branchPrefix: "01", noteTitle: "Introduction")
        XCTAssertEqual(node.title, "01 - Introduction")
    }

    func testTreeNodeTitleEmptyPrefix() {
        let node = makeNode(branchPrefix: "", noteTitle: "Chapter")
        XCTAssertEqual(node.title, "Chapter")
    }

    /// `TreeNode` hashes `branch.branchId` and `note` so rows refresh when metadata changes (see `DomainModels.swift`).
    func testTreeNodeHashIncludesBranchAndNote() {
        let node1 = makeNode(branchId: "b1", noteTitle: "Note A")
        let node2 = makeNode(branchId: "b1", noteTitle: "Note B (different title)")
        XCTAssertNotEqual(node1.hashValue, node2.hashValue, "Different note payload should change hash")

        let node3 = makeNode(branchId: "b1", noteTitle: "Note A")
        XCTAssertEqual(node1.hashValue, node3.hashValue)

        let node4 = makeNode(branchId: "b2", noteTitle: "Note A")
        XCTAssertNotEqual(node1.hashValue, node4.hashValue)
    }

    // MARK: - BranchItem

    func testBranchItemFromResponse() {
        let response = TestFixtures.branchResponse(branchId: "b1", noteId: "n1", parentNoteId: "root", prefix: "01", notePosition: 100)
        let item = BranchItem(from: response)
        XCTAssertEqual(item.branchId, "b1")
        XCTAssertEqual(item.noteId, "n1")
        XCTAssertEqual(item.parentNoteId, "root")
        XCTAssertEqual(item.prefix, "01")
        XCTAssertEqual(item.notePosition, 100)
    }

    // MARK: - NoteType

    func testNoteTypeEditable() {
        XCTAssertTrue(NoteType.text.isEditable)
        XCTAssertTrue(NoteType.code.isEditable)
        XCTAssertFalse(NoteType.image.isEditable)
        XCTAssertTrue(NoteType.canvas.isEditable)
    }

    func testNoteTypeAdvanced() {
        XCTAssertTrue(NoteType.canvas.isAdvanced)
        XCTAssertTrue(NoteType.collection.isAdvanced)
        XCTAssertTrue(NoteType.noteMap.isAdvanced)
        XCTAssertFalse(NoteType.text.isAdvanced)
    }

    func testNoteTypeCreationParameters() {
        XCTAssertEqual(NoteType.text.creationMime, "text/html")
        XCTAssertEqual(NoteType.text.creationInitialContent, "")
        XCTAssertEqual(NoteType.code.creationMime, "text/plain")
        XCTAssertEqual(NoteType.canvas.creationMime, "application/json")
        XCTAssertEqual(NoteType.canvas.creationInitialContent, NoteType.emptyCanvasNoteJSON)
        XCTAssertTrue(NoteType.emptyCanvasNoteJSON.contains("\"type\":\"excalidraw\""))
        XCTAssertEqual(NoteType.calendar.triliumStorageType, "book")
        XCTAssertEqual(NoteType.collection.triliumStorageType, "collection")
        let calAttrs = NoteType.calendar.creationInitialAttributes
        XCTAssertEqual(calAttrs.count, 6)
        let byName = Dictionary(uniqueKeysWithValues: calAttrs.map { ($0.name, $0) })
        XCTAssertEqual(byName["calendarRoot"]?.type, "label")
        XCTAssertEqual(byName["sorted"]?.type, "label")
        XCTAssertEqual(byName["iconClass"], NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-calendar"))
        XCTAssertEqual(byName["template"], NoteCreationAttribute(type: "relation", name: "template", value: "Calendar"))
        XCTAssertEqual(byName["calendar:view"], NoteCreationAttribute(type: "label", name: "calendar:view", value: "dayGridMonth"))
        XCTAssertEqual(byName["viewType"], NoteCreationAttribute(type: "label", name: "viewType", value: "calendar"))

        let geoAttrs = NoteType.geoMap.creationInitialAttributes
        XCTAssertEqual(geoAttrs.count, 9)
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "collection", value: "")))
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "viewType", value: "geoMap")))
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-map-alt")))
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "subtreeHidden", value: "false")))
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "relation", name: "template", value: "Geo Map")))
        XCTAssertEqual(geoAttrs.filter { $0.name == "hidePromotedAttributes" }.count, 2)
        let geoSchema = "promoted,alias=Geolocation,single,text"
        XCTAssertEqual(geoAttrs.filter { $0.name == "label:geolocation" && !$0.isInheritable }.count, 1)
        XCTAssertEqual(geoAttrs.filter { $0.name == "label:geolocation" && $0.isInheritable }.count, 1)
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "label:geolocation", value: geoSchema)))
        XCTAssertTrue(geoAttrs.contains(NoteCreationAttribute(type: "label", name: "label:geolocation", value: geoSchema, isInheritable: true)))
    }

    func testNoteTypeFromRawValue() {
        XCTAssertEqual(NoteType(rawValue: "text"), .text)
        XCTAssertEqual(NoteType(rawValue: "noteMap"), .noteMap)
        XCTAssertEqual(NoteType(rawValue: "collection"), .collection)
        XCTAssertNil(NoteType(rawValue: "unknown_type"))
    }

    /// Trilium Next `type: collection` maps to `NoteType.collection`.
    func testExplicitCollectionTypeNoteItem() {
        let response = TestFixtures.noteResponse(id: "col1", title: "Kanban", type: "collection", mime: "text/html")
        let item = NoteItem(from: response)
        XCTAssertEqual(item.type, .collection)
        XCTAssertTrue(item.isTriliumCollectionNote)
        XCTAssertEqual(
            item.uiNoteTypeDisplayName,
            String(localized: "Collection", comment: "Note type: Trilium collection container")
        )
        XCTAssertEqual(item.iconFallbackNoteType.iconName, NoteType.collection.iconName)
    }

    /// List/Grid collections: Trilium often uses `~template=_template_list_view` with **no** `#collection` label.
    func testBookWithListViewTemplateRelationIsTriliumCollectionNote() {
        let attrs = [
            AttributeResponse(
                attributeId: "t1", noteId: "list1", type: "relation", name: "template", value: "_template_list_view",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "list1", title: "List Collection", type: "book", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertEqual(item.templateRelationValue, "_template_list_view")
        XCTAssertTrue(
            !item.attributes.contains { $0.type == .label && $0.name.caseInsensitiveCompare("collection") == .orderedSame },
            "List collections often omit the #collection label"
        )
        XCTAssertTrue(item.isTriliumCollectionNote)
        XCTAssertEqual(
            item.uiNoteTypeDisplayName,
            String(localized: "Collection", comment: "Note type: Trilium collection container")
        )
    }

    /// Legacy `book` + `#collection` (non-geo) is a Trilium Collection container.
    func testBookWithCollectionLabelIsTriliumCollectionNote() {
        let attrs = [
            AttributeResponse(
                attributeId: "c1", noteId: "coll2", type: "label", name: "collection", value: "",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "v1", noteId: "coll2", type: "label", name: "viewType", value: "list",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "coll2", title: "List", type: "book", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isTriliumCollectionNote)
        XCTAssertFalse(item.isSemanticGeoMap)
        XCTAssertEqual(
            item.uiNoteTypeDisplayName,
            String(localized: "Collection", comment: "Note type: Trilium collection container")
        )
        XCTAssertEqual(item.iconFallbackNoteType.iconName, NoteType.collection.iconName)
    }

    /// `type: collection` + `#viewType=geoMap` is still a semantic geo map, not a generic collection.
    func testSemanticGeoMapCollectionApiTypeWithViewType() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "gm5", type: "label", name: "viewType", value: "geoMap",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "a2", noteId: "gm5", type: "label", name: "collection", value: "",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "gm5", title: "Map", type: "collection", mime: "text/html", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isSemanticGeoMap)
        XCTAssertFalse(item.isTriliumCollectionNote)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.geoMap.displayName)
    }

    /// Desktop Kanban: `book` + `#viewType=board`.
    func testSemanticKanbanBookWithViewTypeLabel() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "kb1", type: "label", name: "viewType", value: "board",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "a2", noteId: "kb1", type: "label", name: "collection", value: "",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let response = TestFixtures.noteResponse(id: "kb1", title: "Board", type: "book", attributes: attrs)
        let item = NoteItem(from: response)
        XCTAssertTrue(item.isSemanticKanban)
        XCTAssertFalse(item.isSemanticPresentation)
        XCTAssertFalse(item.isTriliumCollectionNote)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.kanban.displayName)
        XCTAssertEqual(item.iconFallbackNoteType.iconName, NoteType.kanban.iconName)
    }

    func testSemanticKanbanViewTypeCaseInsensitive() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "kb2", type: "label", name: "viewType", value: "BOARD",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        XCTAssertTrue(NoteItem(from: TestFixtures.noteResponse(id: "kb2", title: "B", type: "book", attributes: attrs)).isSemanticKanban)
    }

    func testSemanticKanbanTemplateRelation() {
        let attrs = [
            AttributeResponse(
                attributeId: "t1", noteId: "kb3", type: "relation", name: "template", value: "_template_board",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        let item = NoteItem(from: TestFixtures.noteResponse(id: "kb3", title: "Kanban", type: "book", attributes: attrs))
        XCTAssertTrue(item.isSemanticKanban)
        XCTAssertFalse(item.isTriliumCollectionNote)
    }

    /// Desktop Presentation: `book` + `#viewType=presentation`.
    func testSemanticPresentationBookWithViewTypeLabel() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "pr1", type: "label", name: "viewType", value: "presentation",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "a2", noteId: "pr1", type: "label", name: "collection", value: "",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let item = NoteItem(from: TestFixtures.noteResponse(id: "pr1", title: "Deck", type: "book", attributes: attrs))
        XCTAssertTrue(item.isSemanticPresentation)
        XCTAssertFalse(item.isSemanticKanban)
        XCTAssertFalse(item.isTriliumCollectionNote)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.presentation.displayName)
        XCTAssertEqual(item.iconFallbackNoteType.iconName, NoteType.presentation.iconName)
    }

    func testSemanticPresentationTemplateRelation() {
        let attrs = [
            AttributeResponse(
                attributeId: "t1", noteId: "pr2", type: "relation", name: "template", value: "_template_presentation",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
        ]
        let item = NoteItem(from: TestFixtures.noteResponse(id: "pr2", title: "Slides", type: "book", attributes: attrs))
        XCTAssertTrue(item.isSemanticPresentation)
        XCTAssertFalse(item.isTriliumCollectionNote)
    }

    func testKanbanAndPresentationCreationParameters() {
        XCTAssertEqual(NoteType.kanban.triliumStorageType, "book")
        XCTAssertEqual(NoteType.presentation.triliumStorageType, "book")
        XCTAssertEqual(NoteType.kanban.creationMime, "")
        XCTAssertEqual(NoteType.presentation.creationMime, "")
        XCTAssertTrue(NoteType.kanban.isRenderable)
        XCTAssertTrue(NoteType.presentation.isRenderable)
        XCTAssertTrue(NoteType.kanban.isAdvanced)
        XCTAssertTrue(NoteType.presentation.isAdvanced)

        let kanbanAttrs = NoteType.kanban.creationInitialAttributes
        XCTAssertTrue(kanbanAttrs.contains(NoteCreationAttribute(type: "relation", name: "template", value: "_template_board")))
        XCTAssertTrue(kanbanAttrs.contains(NoteCreationAttribute(type: "label", name: "viewType", value: "board")))

        let presentationAttrs = NoteType.presentation.creationInitialAttributes
        XCTAssertTrue(presentationAttrs.contains(NoteCreationAttribute(type: "relation", name: "template", value: "_template_presentation")))
        XCTAssertTrue(presentationAttrs.contains(NoteCreationAttribute(type: "label", name: "viewType", value: "presentation")))
    }

    /// `#viewType=presentation` must win even if a board template relation is also present.
    func testPresentationViewTypeWinsOverBoardTemplateRelation() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "pr3", type: "label", name: "viewType", value: "presentation",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "t1", noteId: "pr3", type: "relation", name: "template", value: "_template_board",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let item = NoteItem(from: TestFixtures.noteResponse(id: "pr3", title: "Deck", type: "book", attributes: attrs))
        XCTAssertTrue(item.isSemanticPresentation)
        XCTAssertFalse(item.isSemanticKanban)
        XCTAssertEqual(item.uiNoteTypeDisplayName, NoteType.presentation.displayName)
    }

    /// Non-board `#viewType` must not fall through to a board template relation.
    func testListViewTypeIsNotKanbanEvenWithBoardTemplateRelation() {
        let attrs = [
            AttributeResponse(
                attributeId: "a1", noteId: "list2", type: "label", name: "viewType", value: "list",
                position: 0, isInheritable: false, utcDateModified: nil
            ),
            AttributeResponse(
                attributeId: "t1", noteId: "list2", type: "relation", name: "template", value: "_template_board",
                position: 10, isInheritable: false, utcDateModified: nil
            ),
        ]
        let item = NoteItem(from: TestFixtures.noteResponse(id: "list2", title: "List", type: "book", attributes: attrs))
        XCTAssertFalse(item.isSemanticKanban)
        XCTAssertFalse(item.isSemanticPresentation)
    }

    // MARK: - AttachmentItem

    func testAttachmentImageDetection() {
        let image = AttachmentItem(attachmentId: "a1", ownerId: "n1", role: "file", mime: "image/jpeg", title: "photo.jpg", position: 0, contentLength: 100)
        let doc = AttachmentItem(attachmentId: "a2", ownerId: "n1", role: "file", mime: "application/pdf", title: "doc.pdf", position: 0, contentLength: 200)
        XCTAssertTrue(image.isImage)
        XCTAssertFalse(doc.isImage)
    }

    func testAttachmentHumanReadableSize() {
        let response = TestFixtures.attachmentResponse()
        let item = AttachmentItem(from: response)
        XCTAssertFalse(item.humanReadableSize.isEmpty)
    }

    // MARK: - AttributeItem

    func testAttributeItemMapping() {
        let response = TestFixtures.attributeResponse(type: "relation", name: "template", value: "note123")
        let item = AttributeItem(from: response)
        XCTAssertEqual(item.type, .relation)
        XCTAssertEqual(item.name, "template")
        XCTAssertEqual(item.value, "note123")
    }

    // MARK: - TreeChildBatchLoader

    func testTreeChildBatchLoader_fetchesParentAndChildrenInOneBatch() async throws {
        let mock = MockTriliumClient()
        let parent = NoteItem(
            from: TestFixtures.noteResponse(
                id: "parent",
                title: "Parent",
                childNoteIds: ["c1", "c2", "c3"],
                childBranchIds: ["b1", "b2", "b3"]
            )
        )
        await mock.setNoteResult(
            "parent",
            .success(
                TestFixtures.noteResponse(
                    id: "parent",
                    title: "Parent",
                    childNoteIds: ["c1", "c2", "c3"],
                    childBranchIds: ["b1", "b2", "b3"]
                )
            )
        )
        await mock.setNoteResult("c1", .success(TestFixtures.noteResponse(id: "c1", title: "Child 1", parentNoteIds: ["parent"])))
        await mock.setNoteResult("c2", .success(TestFixtures.noteResponse(id: "c2", title: "Child 2", parentNoteIds: ["parent"])))
        await mock.setNoteResult("c3", .success(TestFixtures.noteResponse(id: "c3", title: "Child 3", parentNoteIds: ["parent"])))
        await mock.setBranchResult("b1", .success(TestFixtures.branchResponse(branchId: "b1", noteId: "c1", parentNoteId: "parent")))
        await mock.setBranchResult("b2", .success(TestFixtures.branchResponse(branchId: "b2", noteId: "c2", parentNoteId: "parent")))
        await mock.setBranchResult("b3", .success(TestFixtures.branchResponse(branchId: "b3", noteId: "c3", parentNoteId: "parent")))

        var branchCache: [String: BranchItem] = [:]
        var noteCache: [String: NoteItem] = [:]

        try await TreeChildBatchLoader.populateCachesIfNeeded(
            parentNote: parent,
            client: mock,
            branchCache: &branchCache,
            noteCache: &noteCache
        )

        let batchCalls = await mock.fullSyncFetchTreeBatchCalls
        let branchCalls = await mock.getBranchCalls
        XCTAssertEqual(batchCalls.count, 1)
        XCTAssertEqual(batchCalls.first, ["parent", "c1", "c2", "c3"])
        XCTAssertTrue(branchCalls.isEmpty)
        XCTAssertEqual(Set(branchCache.keys), ["b1", "b2", "b3"])
        XCTAssertEqual(Set(noteCache.keys), ["parent", "c1", "c2", "c3"])
    }

    func testTreeChildBatchLoader_chunksALargeFolderWithTheParentInTheFirstChunk() async throws {
        let mock = MockTriliumClient()
        let childIds = (0..<450).map { "c\($0)" }
        let parent = NoteItem(
            from: TestFixtures.noteResponse(
                id: "parent",
                title: "Parent",
                childNoteIds: childIds,
                childBranchIds: childIds.map { "b_\($0)" }
            )
        )
        var branchCache: [String: BranchItem] = [:]
        var noteCache: [String: NoteItem] = [:]

        try await TreeChildBatchLoader.populateCachesIfNeeded(
            parentNote: parent,
            client: mock,
            branchCache: &branchCache,
            noteCache: &noteCache
        )

        let batchCalls = await mock.fullSyncFetchTreeBatchCalls
        XCTAssertEqual(batchCalls.map(\.count), [200, 200, 51])
        XCTAssertEqual(batchCalls.first?.first, "parent")
        XCTAssertEqual(batchCalls.flatMap { $0 }.filter { $0 != "parent" }, childIds)
    }

    func testTreeChildBatchLoader_skipsWhenFullyCached() async throws {
        let mock = MockTriliumClient()
        let parent = NoteItem(
            from: TestFixtures.noteResponse(
                id: "parent",
                title: "Parent",
                childNoteIds: ["c1"],
                childBranchIds: ["b1"]
            )
        )
        var branchCache: [String: BranchItem] = [
            "b1": BranchItem(from: TestFixtures.branchResponse(branchId: "b1", noteId: "c1", parentNoteId: "parent")),
        ]
        var noteCache: [String: NoteItem] = [
            "c1": NoteItem(from: TestFixtures.noteResponse(id: "c1", title: "Child 1", parentNoteIds: ["parent"])),
        ]

        try await TreeChildBatchLoader.populateCachesIfNeeded(
            parentNote: parent,
            client: mock,
            branchCache: &branchCache,
            noteCache: &noteCache
        )

        let batchCalls = await mock.fullSyncFetchTreeBatchCalls
        XCTAssertTrue(batchCalls.isEmpty)
    }

    // MARK: - TreePathReveal

    func testTreePathRevealNoteC3ExpandsC1AndC2() {
        let path = ["C1", "C2", "C3"]
        let result = TreePathReveal.ancestorsToExpandAndRevealNoteId(pathFromTreeChildrenToTarget: path)
        XCTAssertEqual(result.expandNoteIds, ["C1", "C2"])
        XCTAssertEqual(result.revealNoteId, "C3")
    }

    func testTreePathRevealNoteC5StopsAtC3() {
        let path = ["C1", "C2", "C3", "C4", "C5"]
        let result = TreePathReveal.ancestorsToExpandAndRevealNoteId(pathFromTreeChildrenToTarget: path)
        XCTAssertEqual(result.expandNoteIds, ["C1", "C2"])
        XCTAssertEqual(result.revealNoteId, "C3")
    }

    func testTreePathRevealNoteC1ExpandsNothing() {
        let path = ["C1"]
        let result = TreePathReveal.ancestorsToExpandAndRevealNoteId(pathFromTreeChildrenToTarget: path)
        XCTAssertEqual(result.expandNoteIds, [])
        XCTAssertEqual(result.revealNoteId, "C1")
    }

    func testTreePathRevealNoteC2ExpandsC1Only() {
        let path = ["C1", "C2"]
        let result = TreePathReveal.ancestorsToExpandAndRevealNoteId(pathFromTreeChildrenToTarget: path)
        XCTAssertEqual(result.expandNoteIds, ["C1"])
        XCTAssertEqual(result.revealNoteId, "C2")
    }

    func testTreePathRevealEmptyPath() {
        let result = TreePathReveal.ancestorsToExpandAndRevealNoteId(pathFromTreeChildrenToTarget: [])
        XCTAssertEqual(result.expandNoteIds, [])
        XCTAssertNil(result.revealNoteId)
    }

    // MARK: - APIError

    func testAPIErrorIsAuthError() {
        XCTAssertTrue(APIError.unauthorized.isAuthError)
        XCTAssertTrue(APIError.noToken.isAuthError)
        XCTAssertFalse(APIError.timeout.isAuthError)
    }

    func testAPIErrorIsNetworkError() {
        XCTAssertTrue(APIError.networkUnavailable.isNetworkError)
        XCTAssertTrue(APIError.timeout.isNetworkError)
        XCTAssertTrue(APIError.connectionRefused.isNetworkError)
        XCTAssertTrue(APIError.certificateError.isNetworkError)
        XCTAssertFalse(APIError.unauthorized.isNetworkError)
        // A proxy or Cloudflare answering for a server that is down.
        for code in [502, 503, 504, 521, 530] {
            XCTAssertTrue(APIError.serverError(statusCode: code, message: nil).isNetworkError, "\(code)")
        }
        XCTAssertFalse(APIError.serverError(statusCode: 500, message: nil).isNetworkError)
        XCTAssertFalse(APIError.serverError(statusCode: 403, message: nil).isNetworkError)
    }

    func testAPIErrorFromNSError() {
        XCTAssertTrue(APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)).isNetworkError)

        if case .networkUnavailable = APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)) {} else {
            XCTFail("Expected networkUnavailable")
        }

        if case .certificateError = APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)) {} else {
            XCTFail("Expected certificateError")
        }

        if case .cancelled = APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) {} else {
            XCTFail("Expected cancelled")
        }

        // A connection dropped mid-request and a failed DNS lookup both mean the server can't be reached.
        XCTAssertTrue(APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)).isNetworkError)
        XCTAssertTrue(APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed)).isNetworkError)
        // A TLS handshake with whatever answers at the address while a VPN is off.
        if case .certificateError = APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)) {} else {
            XCTFail("Expected certificateError")
        }
        if case .networkUnavailable = APIError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorInternationalRoamingOff)) {} else {
            XCTFail("Expected networkUnavailable")
        }
    }

    func testOnlyTriliumRefusingTheSessionCountsAsReachingItInASessionCheck() {
        XCTAssertFalse(APIError.unauthorized.isServerOutOfReach, "Trilium answered: signed out")
        XCTAssertFalse(APIError.noToken.isServerOutOfReach)
        XCTAssertFalse(APIError.cancelled.isServerOutOfReach)
        XCTAssertTrue(APIError.timeout.isServerOutOfReach)
        XCTAssertTrue(APIError.connectionRefused.isServerOutOfReach)
        XCTAssertTrue(APIError.serverError(statusCode: 502, message: nil).isServerOutOfReach)
        XCTAssertTrue(APIError.serverError(statusCode: 500, message: nil).isServerOutOfReach)
        XCTAssertTrue(APIError.notFound("/api/app-info").isServerOutOfReach, "another server at the address")
        XCTAssertTrue(APIError.decodingFailed("HTML").isServerOutOfReach, "a captive portal's page")
        XCTAssertTrue(APIError.unknown("TLS").isServerOutOfReach)
    }

    // MARK: - Helpers

    private func makeNode(branchId: String = "b1", branchPrefix: String? = nil, noteTitle: String = "Test") -> TreeNode {
        let branch = BranchItem(branchId: branchId, noteId: "n1", parentNoteId: "root", prefix: branchPrefix, notePosition: 10, isExpanded: false)
        let note = NoteItem(
            noteId: "n1", title: noteTitle, type: .text, mime: "text/html",
            isProtected: false, dateCreated: "", dateModified: "",
            parentNoteIds: ["root"], childNoteIds: [], parentBranchIds: [], childBranchIds: [],
            attributes: []
        )
        return TreeNode(branch: branch, note: note)
    }

    // MARK: - Multi-note delete in one request

    func testOneRequestDeleteSendsOnlyNotesThePreviewConfirmed() {
        let split = TreeViewModel.splitForOneRequest(
            noteIds: ["a", "b", "stale", "ol_new", "clonedUnderA"],
            // "clonedUnderA" has no usable branch of its own, but the preview counts it as a subnote of "a".
            branchIdByNoteId: ["a": "root_a", "b": "root_b", "stale": "gone_stale"],
            previewed: ["a", "a1", "b", "clonedUnderA"]
        )
        XCTAssertEqual(split.sending, ["a", "b"])
        XCTAssertEqual(split.notSent, ["stale", "ol_new"], "unconfirmed notes go one by one; subnotes of sent notes go with them")
    }

    // MARK: - Tree rows from the offline cache

    @MainActor
    func testCachedTreeRowsCarryAttributesAndChildListsFromBatchedQueries() async throws {
        // `AppState` reads the app's shared store, which the test host creates at launch.
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        let schema = Schema([
            ServerProfile.self, CachedNote.self, CachedBranch.self, CachedAttribute.self,
            CacheExcludedRootNote.self, CachedImageData.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let persistence = PersistenceManager(container: container)
        let profileId = "tree-cache-test"
        func cache(_ id: String, parent: String?, position: Int = 10, attributes: [AttributeResponse] = []) throws {
            try persistence.cacheNote(
                from: TestFixtures.noteResponse(id: id, title: id.uppercased(), parentNoteIds: parent.map { [$0] } ?? [], attributes: attributes),
                serverProfileId: profileId
            )
            for attribute in attributes {
                try persistence.cacheAttributeBatch(from: attribute, serverProfileId: profileId)
            }
            if let parent {
                try persistence.cacheBranch(
                    from: TestFixtures.branchResponse(branchId: "\(parent)_\(id)", noteId: id, parentNoteId: parent, notePosition: position),
                    serverProfileId: profileId
                )
            }
        }
        try cache("root", parent: nil)
        try cache("a", parent: "root", position: 20, attributes: [
            TestFixtures.attributeResponse(attributeId: "a_icon", noteId: "a", name: "iconClass", value: "bx bx-star"),
        ])
        try cache("b", parent: "root", position: 10)
        try cache("a2", parent: "a", position: 20)
        try cache("a1", parent: "a", position: 10)
        try persistence.commitBatch()

        let appState = AppState()
        appState.activeProfile = ServerProfile(id: profileId, name: "Test", baseURL: "https://example.test")
        let vm = TreeViewModel(appState: appState, persistence: persistence)
        vm.reloadFromCache()

        XCTAssertEqual(vm.rootChildren.map(\.note.noteId), ["b", "a"])
        let a = try XCTUnwrap(vm.rootChildren.last?.note)
        XCTAssertEqual(a.childNoteIds, ["a1", "a2"])
        XCTAssertEqual(a.childBranchIds, ["a_a1", "a_a2"])
        XCTAssertEqual(a.attributes.map(\.value), ["bx bx-star"])
        XCTAssertEqual(vm.rootChildren.first?.note.childNoteIds, [])
        XCTAssertEqual(vm.childNoteSummariesForDetailNavigation(parentNoteId: "a")?.map(\.noteId), ["a1", "a2"])
        XCTAssertNil(vm.childNoteSummariesForDetailNavigation(parentNoteId: "b"), "a leaf has no sub-notes")

        try persistence.deleteCachedBranch(branchId: "root_b", serverProfileId: profileId)
        vm.pruneDeletedNodes()
        XCTAssertEqual(vm.rootChildren.map(\.note.noteId), ["a"])
    }

    // MARK: - Today's journal note

    func testTodayIsTheDeviceTimeZonesDate() throws {
        // 2026-09-28 02:30 UTC is still the 27th in New York and already the 28th in Tokyo.
        let instant = Date(timeIntervalSince1970: 1_790_562_600)
        XCTAssertEqual(TodaysJournalNote.localISODay(instant, timeZone: try XCTUnwrap(TimeZone(identifier: "UTC"))), "2026-09-28")
        XCTAssertEqual(TodaysJournalNote.localISODay(instant, timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York"))), "2026-09-27")
        XCTAssertEqual(TodaysJournalNote.localISODay(instant, timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))), "2026-09-28")
    }

    @MainActor
    func testTodaysJournalNoteAsksTheServerWhenOnline() async throws {
        let appState = AppState()
        let mock = MockTriliumClient()
        appState.client = mock
        try await Task.sleep(nanoseconds: 300_000_000)
        try XCTSkipUnless(appState.isOnline, "the network monitor reports offline")

        let now = Date()
        let note = try await TreeViewModel(appState: appState).todaysJournalNote(now: now)
        XCTAssertEqual(note, NoteNavItem(noteId: "day1", title: "27 - Sunday"))
        let calls = await mock.getOrCreateDayNoteCalls
        XCTAssertEqual(calls, [TodaysJournalNote.localISODay(now)])
    }

    // MARK: - Error banner after a sync

    @MainActor
    func testFinishedSyncReplacesATimeoutErrorWithTheLiveTree() async throws {
        let appState = AppState()
        let mock = MockTriliumClient()
        await mock.setNoteResult("root", .success(TestFixtures.noteResponse(
            id: "root", title: "root", parentNoteIds: [], childNoteIds: ["c1"], childBranchIds: ["root_c1"]
        )))
        await mock.setNoteResult("c1", .success(TestFixtures.noteResponse(id: "c1", title: "Child", parentNoteIds: ["root"])))
        await mock.setBranchResult("root_c1", .success(TestFixtures.branchResponse(branchId: "root_c1", noteId: "c1", parentNoteId: "root")))
        appState.client = mock
        try await Task.sleep(nanoseconds: 300_000_000)
        try XCTSkipUnless(appState.isOnline, "the network monitor reports offline")

        // The banner shows over the cached rows kept after the failed load.
        let vm = TreeViewModel(appState: appState)
        vm.rootChildren = [makeNode(noteTitle: "Cached")]
        vm.error = APIError.timeout.localizedDescription
        await vm.reloadAfterSyncIfShowingError()

        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.rootChildren.map(\.note.noteId), ["c1"])
    }

    @MainActor
    func testFinishedSyncLeavesATreeWithoutAnErrorAlone() async throws {
        let appState = AppState()
        let mock = MockTriliumClient()
        appState.client = mock

        await TreeViewModel(appState: appState).reloadAfterSyncIfShowingError()

        let calls = await mock.getNoteCalls
        XCTAssertEqual(calls, [])
    }
}

final class NoteDeleteConfirmationCopyTests: XCTestCase {
    func testSingleNoteMessageIncludesTitle() {
        let message = NoteDeleteConfirmationCopy.singleNoteMessage(title: "Meeting")
        XCTAssertTrue(message.contains("Meeting"))
        XCTAssertFalse(message.localizedCaseInsensitiveContains("permanently"))
    }

    func testBulkMessageIncludesCount() {
        let message = NoteDeleteConfirmationCopy.bulkMessage(count: 3)
        XCTAssertTrue(message.contains("3"))
        XCTAssertFalse(message.localizedCaseInsensitiveContains("permanently"))
    }
}
