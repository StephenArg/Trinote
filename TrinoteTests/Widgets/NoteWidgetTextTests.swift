import XCTest
@testable import Trinote

/// A note's body as a widget's lines (issue #49).
final class NoteWidgetTextTests: XCTestCase {
    private func html(_ body: String) -> [NoteWidgetLine] {
        NoteWidgetText.lines(noteType: "text", mime: "text/html", body: Data(body.utf8)) ?? []
    }

    func testTriliumToDoListKeepsItsTicks() {
        let lines = html("""
        <h2>Groceries</h2>
        <ul class="todo-list">
        <li><label class="todo-list__label"><input type="checkbox" checked="checked" disabled="disabled"><span class="todo-list__label__description">Milk</span></label></li>
        <li><label class="todo-list__label"><input type="checkbox" disabled="disabled"><span class="todo-list__label__description">Bread &amp; butter</span></label></li>
        </ul>
        """)
        XCTAssertEqual(lines, [
            NoteWidgetLine(kind: .heading, text: "Groceries"),
            NoteWidgetLine(kind: .todo, text: "Milk", isChecked: true, todoIndex: 0),
            NoteWidgetLine(kind: .todo, text: "Bread & butter", isChecked: false, todoIndex: 1),
        ])
    }

    func testEditorTaskListWithTheTextInItsOwnBlock() {
        let lines = html("""
        <ul data-type="taskList"><li data-checked="true"><label><input type="checkbox" checked></label><div><p>Eggs</p></div></li>\
        <li data-checked="false"><label><input type="checkbox"></label><div><p>Tea</p></div></li></ul>
        """)
        XCTAssertEqual(lines.map(\.text), ["Eggs", "Tea"])
        XCTAssertEqual(lines.map(\.isChecked), [true, false])
        XCTAssertEqual(lines.map(\.kind), [.todo, .todo])
    }

    func testParagraphsBulletsNumbersAndNesting() {
        let lines = html("<p>Intro <strong>bold</strong></p><ol><li>One</li><li>Two<ul><li>Inner</li></ul></li></ol><p>End</p>")
        XCTAssertEqual(lines, [
            NoteWidgetLine(kind: .paragraph, text: "Intro bold"),
            NoteWidgetLine(kind: .bullet, text: "One", level: 0, marker: "1."),
            NoteWidgetLine(kind: .bullet, text: "Two", level: 0, marker: "2."),
            NoteWidgetLine(kind: .bullet, text: "Inner", level: 1),
            NoteWidgetLine(kind: .paragraph, text: "End"),
        ])
    }

    func testLinesAreCapped() {
        let body = (1...(NoteWidgetText.maxLines + 50)).map { "<p>Line \($0)</p>" }.joined()
        XCTAssertEqual(html(body).count, NoteWidgetText.maxLines)
    }

    func testMarkdownCheckboxesHeadingsAndLists() {
        let markdown = "# Shopping\n\n- [x] Milk\n- [ ] **Bread**\n  - [ ] [Rye](https://example.com)\n1. First\n\nPlain text"
        let lines = NoteWidgetText.lines(noteType: "code", mime: "text/x-markdown", body: Data(markdown.utf8)) ?? []
        XCTAssertEqual(lines, [
            NoteWidgetLine(kind: .heading, text: "Shopping"),
            NoteWidgetLine(kind: .todo, text: "Milk", isChecked: true, todoIndex: 0),
            NoteWidgetLine(kind: .todo, text: "Bread", isChecked: false, todoIndex: 1),
            NoteWidgetLine(kind: .todo, text: "Rye", isChecked: false, level: 1, todoIndex: 2),
            NoteWidgetLine(kind: .bullet, text: "First", marker: "1."),
            NoteWidgetLine(kind: .paragraph, text: "Plain text"),
        ])
    }

    func testCodeNoteShowsItsFirstLines() {
        let lines = NoteWidgetText.lines(noteType: "code", mime: "text/plain", body: Data("a\n\n  b  \n".utf8)) ?? []
        XCTAssertEqual(lines.map(\.text), ["a", "b"])
    }

    func testHandwritingShowsItsTextBoxesAndOtherTypesHaveNoText() {
        let json = #"{"version":2,"objects":[{"o":"text","x":0,"y":0,"w":100,"html":"<p>Call Anna</p>"}]}"#
        let lines = NoteWidgetText.lines(noteType: "code", mime: TriliumHandwriting.mime, body: Data(json.utf8))
        XCTAssertEqual(lines?.map(\.text), ["Call Anna"])
        XCTAssertNil(NoteWidgetText.lines(noteType: "code", mime: TriliumHandwriting.mime, body: Data(#"{"objects":[]}"#.utf8)))
        XCTAssertNil(NoteWidgetText.lines(noteType: "canvas", mime: "application/json", body: Data("{}".utf8)))
        XCTAssertNil(NoteWidgetText.lines(noteType: "image", mime: "image/png", body: Data()))
    }
}
