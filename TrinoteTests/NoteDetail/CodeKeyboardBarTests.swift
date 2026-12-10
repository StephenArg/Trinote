import SwiftUI
import UIKit
import XCTest
@testable import Trinote

@MainActor
final class CodeKeyboardBarTests: XCTestCase {
    // MARK: Indent unit

    func testTheIndentFollowsTheNote() {
        XCTAssertEqual(CodeIndentation.unit(for: "for x in y:\n\tprint(x)"), "\t")
        XCTAssertEqual(CodeIndentation.unit(for: "if a {\n  b()\n    c()\n}"), "  ")
        XCTAssertEqual(CodeIndentation.unit(for: "def f():\n    return 1"), "    ")
        XCTAssertEqual(CodeIndentation.unit(for: "print(1)"), "    ", "nothing indented yet: 4 spaces")
        XCTAssertEqual(CodeIndentation.unit(for: "a\n   \nb"), "    ", "a line of only spaces doesn't count")
        XCTAssertEqual(CodeIndentation.unit(for: "a\n b"), "    ", "a 1-space indent isn't an indent unit")
    }

    // MARK: Indent

    func testIndentAtTheCursorReachesTheNextStop() {
        let text = "for x in what:\n  print(x)"
        // Cursor after the 2 leading spaces of line 2: 2 more reach the 4-space stop.
        let cursor = (text as NSString).range(of: "print").location
        let edit = CodeIndentation.indent(text, selection: NSRange(location: cursor, length: 0), unit: "    ")
        XCTAssertEqual(edit.range, NSRange(location: cursor, length: 0))
        XCTAssertEqual(edit.replacement, "  ")
        XCTAssertEqual(edit.selection, NSRange(location: cursor + 2, length: 0))
    }

    func testIndentInsideALineInsertsAWholeUnit() {
        let text = "x = 1"
        let edit = CodeIndentation.indent(text, selection: NSRange(location: 1, length: 0), unit: "\t")
        XCTAssertEqual(edit.replacement, "\t")
        XCTAssertEqual(edit.selection, NSRange(location: 2, length: 0))
    }

    func testIndentWithASelectionMovesEveryLineInButEmptyOnes() {
        let text = "a\nb\n\nc\nd"
        // From the end of "b" to the start of "d": b, the empty line and c, not d.
        let start = 2
        let end = (text as NSString).range(of: "d").location
        let edit = CodeIndentation.indent(text, selection: NSRange(location: start + 1, length: end - start - 1), unit: "  ")
        XCTAssertEqual(edit.range, NSRange(location: 2, length: 4))
        XCTAssertEqual(edit.replacement, "  b\n\n  c")
        XCTAssertEqual(apply(edit, to: text), "a\n  b\n\n  c\nd")
        XCTAssertEqual(edit.selection, NSRange(location: 2, length: 8))
    }

    // MARK: Outdent

    func testOutdentTakesOneLevelOffTheCursorsLine() {
        let text = "if a:\n        b()"
        let cursor = (text as NSString).range(of: "b()").location + 1
        let edit = try! XCTUnwrap(CodeIndentation.outdent(text, selection: NSRange(location: cursor, length: 0), unit: "    "))
        XCTAssertEqual(apply(edit, to: text), "if a:\n    b()")
        XCTAssertEqual(edit.selection, NSRange(location: cursor - 4, length: 0), "the cursor stays after the b")
    }

    func testOutdentInsideTheIndentPutsTheCursorAtTheLineStart() {
        let text = "a\n  b"
        let edit = try! XCTUnwrap(CodeIndentation.outdent(text, selection: NSRange(location: 3, length: 0), unit: "    "))
        XCTAssertEqual(apply(edit, to: text), "a\nb")
        XCTAssertEqual(edit.selection, NSRange(location: 2, length: 0))
    }

    func testOutdentRemovesATabOrSpacesFromEverySelectedLine() {
        let text = "\ta\n    b\nc"
        let edit = try! XCTUnwrap(CodeIndentation.outdent(text, selection: NSRange(location: 0, length: (text as NSString).length), unit: "\t"))
        XCTAssertEqual(apply(edit, to: text), "a\nb\nc")
    }

    func testOutdentWithNothingToTakeChangesNothing() {
        XCTAssertNil(CodeIndentation.outdent("a\nb", selection: NSRange(location: 2, length: 0), unit: "    "))
    }

    private func apply(_ edit: CodeIndentation.Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    // MARK: A real editor

    @Observable
    final class Box {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private struct Editor: View {
        @Bindable var box: Box
        var body: some View {
            TextEditor(text: $box.text).codeEditorKeyboard(true)
        }
    }

    func testTheEditorTypesStraightQuotesAndTheBarTypesIntoTheNote() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let box = Box("for x in what:\nprint(x)")
        window.rootViewController = UIHostingController(rootView: Editor(box: box))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var textView: UITextView?
        var accessory: CodeKeyboardAccessoryView?
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 50_000_000)
            textView = allViews(in: window).compactMap { $0 as? UITextView }.first
            accessory = textView?.inputAccessoryView as? CodeKeyboardAccessoryView
            if accessory != nil { break }
        }
        let tv = try XCTUnwrap(textView, "the editor's text view")
        let bar = try XCTUnwrap(accessory, "the bar is the text view's accessory")
        XCTAssertEqual(tv.smartQuotesType, .no)
        XCTAssertEqual(tv.smartDashesType, .no)
        XCTAssertEqual(tv.autocorrectionType, .no)
        XCTAssertEqual(tv.autocapitalizationType, .none)
        XCTAssertEqual(tv.spellCheckingType, .no)

        // Indent the second line from its start, then type a symbol at the end.
        tv.selectedRange = NSRange(location: ("for x in what:\n" as NSString).length, length: 0)
        bar.press(.indent)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.text, "for x in what:\n    print(x)", "the note's text follows the bar")

        tv.selectedRange = NSRange(location: (box.text as NSString).length, length: 0)
        bar.press(.text("#"))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.text, "for x in what:\n    print(x)#")

        // Outdent a selection of both lines through the replace path.
        tv.selectedRange = NSRange(location: 0, length: (box.text as NSString).length)
        bar.press(.outdent)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.text, "for x in what:\nprint(x)#")
    }

    private func allViews(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { allViews(in: $0) }
    }
}
