import XCTest
@testable import Trinote

final class ScriptRunKindTests: XCTestCase {

    func testTriliumScriptsAreReadFromTheirMediaTypeParameters() {
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "application/javascript;env=backend"), .triliumBackend)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "application/javascript;env=frontend"), .triliumFrontend)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "Application/JavaScript; ENV=Backend"), .triliumBackend)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "application/javascript;charset=utf-8;env=frontend"), .triliumFrontend)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "text/x-sqlite;schema=trilium"), .triliumSQL)
    }

    func testPlainLanguagesRunOnTheDevice() {
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "text/javascript"), .javascript)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "application/javascript"), .javascript)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "application/x-javascript"), .javascript)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "text/x-python"), .python)
        XCTAssertEqual(ScriptRunKind.forNote(type: .code, mime: "text/x-lua"), .lua)
        XCTAssertFalse(ScriptRunKind.javascript.needsServer)
        XCTAssertTrue(ScriptRunKind.triliumFrontend.needsServer)
        XCTAssertTrue(ScriptRunKind.triliumFrontend.runsInWorker)
        XCTAssertTrue(ScriptRunKind.triliumBackend.runsOnServer)
    }

    func testOtherNotesHaveNoRunButton() {
        XCTAssertNil(ScriptRunKind.forNote(type: .code, mime: "text/x-sqlite"))
        XCTAssertNil(ScriptRunKind.forNote(type: .code, mime: "text/x-sh"))
        XCTAssertNil(ScriptRunKind.forNote(type: .code, mime: "text/x-ruby"))
        XCTAssertNil(ScriptRunKind.forNote(type: .code, mime: "application/typescript"))
        XCTAssertNil(ScriptRunKind.forNote(type: .code, mime: ""))
        XCTAssertNil(ScriptRunKind.forNote(type: .text, mime: "application/javascript;env=backend"))
        XCTAssertNil(ScriptRunKind.forNote(type: .markdown, mime: "text/x-markdown"))
    }

    func testRunTitleFollowsTriliumsExecuteLabels() {
        func note(_ labels: [(String, String)], inherited: [(String, String)] = []) -> NoteItem {
            func items(_ pairs: [(String, String)]) -> [AttributeItem] {
                pairs.enumerated().map { index, pair in
                    AttributeItem(attributeId: "a\(index)\(pair.0)", noteId: "n1", type: .label, name: pair.0, value: pair.1, position: index, isInheritable: false)
                }
            }
            var item = NoteItem(
                noteId: "n1", title: "Script", type: .code, mime: "application/javascript;env=backend", isProtected: false,
                dateCreated: "", dateModified: "", parentNoteIds: [], childNoteIds: [], parentBranchIds: [], childBranchIds: [],
                attributes: items(labels)
            )
            item.inheritedAttributes = items(inherited)
            return item
        }
        XCTAssertEqual(ScriptRunKind.runTitle(for: note([("executeTitle", "Rebuild index"), ("executeButton", "Go")])), "Rebuild index")
        XCTAssertEqual(ScriptRunKind.runTitle(for: note([("executeButton", "Go")])), "Go")
        XCTAssertEqual(ScriptRunKind.runTitle(for: note([], inherited: [("executeTitle", "From template")])), "From template")
        XCTAssertEqual(ScriptRunKind.runTitle(for: note([("executeButton", "")])), "Run")
        XCTAssertEqual(ScriptRunKind.runTitle(for: note([])), "Run")
    }

    func testNotePathEndsAtItsLastNote() {
        XCTAssertEqual(ScriptAPIBridge.noteId(fromPath: "root/abc/def"), "def")
        XCTAssertEqual(ScriptAPIBridge.noteId(fromPath: "#root/abc?ntxId=x"), "abc")
        XCTAssertEqual(ScriptAPIBridge.noteId(fromPath: "xyz"), "xyz")
        XCTAssertNil(ScriptAPIBridge.noteId(fromPath: "  "))
    }
}
