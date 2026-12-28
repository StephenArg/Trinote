import XCTest
@testable import Trinote

final class NoteMapTests: XCTestCase {
    private func response(_ json: String) throws -> NoteMapResponse {
        try JSONDecoder().decode(NoteMapResponse.self, from: Data(json.utf8))
    }

    func testLinksAreGroupedAndSizesFollowThem() throws {
        let graph = NoteMapGraph(try response("""
        {"notes":[["a","A","text",null,"tn-icon bx bx-note"],["b","B","text","red"],["c",null,"code","nonsense","tn-icon bx bx-code"]],
         "links":[{"id":"1","sourceNoteId":"a","targetNoteId":"b","name":"internalLink"},
                  {"id":"2","sourceNoteId":"a","targetNoteId":"b","name":"author"},
                  {"id":"3","sourceNoteId":"a","targetNoteId":"b","name":"author"},
                  {"id":"4","sourceNoteId":"b","targetNoteId":"a","name":"author"},
                  {"id":"5","sourceNoteId":"b","targetNoteId":"gone","name":"author"}],
         "noteIdToDescendantCountMap":{"a":0}}
        """), kind: .linked, rootId: "a")
        XCTAssertEqual(graph.links, [
            .init(source: "a", target: "b", name: "internalLink, author"), .init(source: "b", target: "a", name: "author"),
        ])
        XCTAssertEqual(graph.relationNames, ["author", "internalLink"])
        XCTAssertEqual(graph.nodes.map(\.color), [nil, "#E74C3C", nil])
        XCTAssertEqual(graph.nodes.map(\.name), ["A", "B", ""])
        XCTAssertEqual(graph.nodes.map(\.icon), ["tn-icon bx bx-note", "bx bx-note", "tn-icon bx bx-code"])
        XCTAssertEqual(graph.nodes[0].size, 8)
        XCTAssertEqual(graph.nodes[1].size, 4 + 3.0.squareRoot(), accuracy: 0.001)
        XCTAssertEqual(graph.nodes[2].size, 4)
    }

    func testATreeIsSizedByWhatIsBelow() throws {
        let graph = NoteMapGraph(try response("""
        {"notes":[["r","R","text",null,"i"],["x","X","text",null,"i"],["y","Y","text",null,"i"]],
         "links":[{"sourceNoteId":"r","targetNoteId":"x"},{"sourceNoteId":"x","targetNoteId":"y"}],
         "noteIdToDescendantCountMap":{"r":20,"x":1,"y":0}}
        """), kind: .tree, rootId: "r")
        // 4 + 1 + round(log 20 / log 1.5), and half as much again for the root.
        XCTAssertEqual(graph.nodes.map(\.size), [18, 5, 4])
        XCTAssertEqual(graph.links.map(\.name), ["", ""])
        XCTAssertEqual(graph.relationNames, [])
    }

    private func label(_ name: String, _ value: String, _ id: String = "x") -> AttributeItem {
        AttributeItem(attributeId: id, noteId: "n", type: .label, name: name, value: value, position: 0, isInheritable: false)
    }

    func testSettingsAreLabels() {
        let own = [label("mapType", "tree", "1"), label("mapDepth", "9", "2"), label("mapExcludeRelation", "author", "3"), label("mapShowAllNotes", "", "4")]
        let old = NoteMapSettings(labels: own, defaultKind: .subtree)
        XCTAssertEqual(old.kind, .tree)
        XCTAssertEqual(old.depth, 2)
        XCTAssertTrue(old.showsAll)
        XCTAssertFalse(old.draws("author"))
        XCTAssertEqual(NoteMapSettings(labels: [label("mapType", "other")], defaultKind: .subtree).kind, .subtree)

        var new = old
        new.kind = .linked
        new.depth = 3
        new.setDraws("author", true)
        new.setDraws("internalLink", false)
        new.showsAll = false
        let edits = new.edits(from: old, own: own).map { edit in
            switch edit {
            case .add(let draft): "+\(draft.name)=\(draft.value)"
            case .update(let id, let draft): "\(id):\(draft.name)=\(draft.value)"
            case .delete(let id): "-\(id)"
            default: "?"
            }
        }
        XCTAssertEqual(edits, ["1:mapType=rootLinks", "2:mapDepth=3", "-3", "+mapExcludeRelation=internalLink", "-4"])
        XCTAssertEqual(new.edits(from: new, own: own).count, 0)

        var only = NoteMapSettings(labels: [label("mapIncludeRelation", "author")], defaultKind: .linked)
        XCTAssertFalse(only.draws("editor"))
        only.setDraws("editor", true)
        XCTAssertTrue(only.draws("editor"))
        XCTAssertEqual(only.included, ["author", "editor"])
    }
}
