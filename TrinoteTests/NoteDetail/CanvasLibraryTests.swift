import XCTest
@testable import Trinote

final class CanvasLibraryTests: XCTestCase {
    private func saved(_ id: String, _ json: String) throws -> CanvasLibrary.Saved {
        try XCTUnwrap(CanvasLibrary.Saved(attachmentId: id, content: Data(json.utf8)))
    }

    func testItemsAreTitledAsInTrilium() throws {
        XCTAssertEqual(try saved("a", #"{"id":"x1","name":"Star","elements":[]}"#).title, "x1Star")
        XCTAssertEqual(try saved("a", #"{"id":"x1","elements":[]}"#).title, "x1undefined")
        XCTAssertNil(CanvasLibrary.Saved(attachmentId: "a", content: Data("[]".utf8)))
        XCTAssertNil(CanvasLibrary.Saved(attachmentId: "a", content: Data(#"{"name":"Star"}"#.utf8)))
    }

    func testChanges() throws {
        let known = [
            try saved("a", #"{"id":"1","name":"Star","elements":[]}"#),
            try saved("b", #"{"id":"2","elements":[]}"#),
            try saved("c", #"{"id":"3","name":"Gone","elements":[]}"#)
        ]
        let star = CanvasLibrary.Item(title: "1Star", json: "{}")
        let named = CanvasLibrary.Item(title: "2Named", json: "{}")
        let new = CanvasLibrary.Item(title: "4undefined", json: "{}")
        XCTAssertEqual(
            CanvasLibrary.changes(from: known, to: [star, named, new, new]),
            CanvasLibrary.Changes(added: [named, new], removedAttachmentIds: ["b", "c"])
        )
        XCTAssertTrue(CanvasLibrary.changes(from: known, to: known.map { CanvasLibrary.Item(title: $0.title, json: $0.json) }).isEmpty)
    }

    func testCatalog() throws {
        let list = #"""
        [{"name":"Old","description":"Boxes","authors":[{"name":"Ada","url":"https://example.com"}],"source":"ada/Old Shapes.excalidrawlib","preview":"ada/old.png","created":"2021-01-01","updated":"2021-01-01"},
         {"broken":true},
         {"name":"New","source":"bo/new.excalidrawlib","updated":"2024-05-01"}]
        """#
        let libraries = try PublicCanvasLibrary.decodeList(Data(list.utf8))
        XCTAssertEqual(libraries.map(\.name), ["New", "Old"], "the latest updated first; an unreadable entry is skipped")
        XCTAssertEqual(libraries.last?.statsKey, "ada-old shapes")
        XCTAssertEqual(libraries.last?.fileURL?.absoluteString, "https://libraries.excalidraw.com/libraries/ada/Old%20Shapes.excalidrawlib")
        XCTAssertNil(libraries.first?.previewURL)
        XCTAssertEqual(PublicCanvasLibrary.matching("ada box", in: libraries).map(\.name), ["Old"])
        XCTAssertEqual(PublicCanvasLibrary.matching("ada new", in: libraries), [])
        XCTAssertEqual(PublicCanvasLibrary.decodeDownloads(Data(#"{"bo-new":{"total":12,"week":1},"x":3}"#.utf8)), ["bo-new": 12])
    }

    func testAPathCannotLeaveTheSite() throws {
        let library = try XCTUnwrap(PublicCanvasLibrary.decodeList(Data(#"[{"name":"x","source":"../../x"}]"#.utf8)).first)
        XCTAssertNil(library.fileURL)
    }

    func testLanguages() {
        XCTAssertEqual(CanvasLanguage.code(for: "zh-Hant"), "zh-TW")
        XCTAssertEqual(CanvasLanguage.code(for: "en"), "en")
        XCTAssertEqual(CanvasLanguage.code(for: "xx"), "en")
    }
}
