import UIKit
import WebKit
import XCTest
@testable import Trinote

/// Code blocks, Sort and pasted note links in the shipped `editor.html`.
@MainActor
final class CodeBlockEditorTests: XCTestCase {
    private final class Recorder: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var continuation: CheckedContinuation<Void, Never>?
        var requests: [[String: Any]] = []
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "editorRequest", let body = message.body as? [String: Any] { requests.append(body) }
        }
    }

    private var window: UIWindow!
    private var webView: WKWebView!
    private let recorder = Recorder()

    override func setUp() async throws {
        try await super.setUp()
        let url = try XCTUnwrap(Bundle.main.url(forResource: "editor", withExtension: "html"))
        let controller = WKUserContentController()
        for name in ["editorReady", "contentChanged", "pickImage", "editorScroll", "editorTypingActivity", "tableToolsVisible",
                     "requestSave", "editorRequest", "debugLog", "pasteImageRequest", "insertToolsAtTopChanged"] {
            controller.add(recorder, name: name)
        }
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        webView.navigationDelegate = recorder
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = webView.frame
        window.addSubview(webView)
        window.isHidden = false
        await withCheckedContinuation { continuation in
            recorder.continuation = continuation
            webView.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        }
        try await wait(for: "typeof window.editorBridge === 'object' && typeof editor === 'object'")
        var display = CodeDisplayConfig()
        display.options.tabWidth = 4
        try await call("editorBridge.setCodeDisplay(\(display.editorJSON));")
    }

    override func tearDown() async throws {
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        window?.isHidden = true
        window = nil
        webView = nil
        try await super.tearDown()
    }

    @discardableResult
    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
    }

    private func wait(for condition: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let done = try await call("return !!(\(condition));") as? Bool, done { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never became true: \(condition)", file: file, line: line)
    }

    private func load(_ html: String) async throws {
        try await call("editorBridge.setContent(html);", ["html": html])
    }

    private func content() async throws -> String {
        let html = try await call("return editorBridge.getContent();")
        return try XCTUnwrap(html as? String)
    }

    private static let python = "<p>before</p><pre><code class=\"language-text-x-python\">def f(x):\n    return \"a\"  # note</code></pre><p>after</p>"
    private static let hasColours = "document.querySelector('.tn-code code span[class]')"
    /// Position of the first code block.
    private static let blockPos = "(function() { var at = -1; editor.state.doc.descendants(function(n, p) { if (at < 0 && n.type.name === 'codeBlock') at = p; }); return at; })()"

    // MARK: Colours

    func testCodeIsColouredWithoutChangingTheNote() async throws {
        try await load(Self.python)
        let before = try await content()
        let steps = "return editor.state.plugins.map(function(p) { var h = p.getState && p.getState(editor.state); return h && h.done ? h.done.eventCount : 0; }).reduce(function(a, b) { return a + b; }, 0);"
        let stepsBefore = try await call(steps) as? Int
        try await wait(for: Self.hasColours)
        let after = try await content()
        XCTAssertEqual(after, before)
        XCTAssertTrue(after.contains("<pre><code class=\"language-text-x-python\">def f(x):\n    return \"a\"  # note</code></pre>"), after)
        let stepsAfter = try await call(steps) as? Int
        XCTAssertEqual(stepsAfter, stepsBefore, "colouring isn't an edit")
        let keyword = try await call("return Array.from(document.querySelectorAll('.tn-code code span')).some(function(s) { return s.textContent === 'def'; });") as? Bool
        XCTAssertEqual(keyword, true)
    }

    func testColoursFollowTyping() async throws {
        try await load(Self.python)
        try await wait(for: Self.hasColours)
        try await call("editor.commands.insertContentAt(\(Self.blockPos) + 1, 'import os\\n');")
        try await wait(for: "Array.from(document.querySelectorAll('.tn-code code span')).some(function(s) { return s.textContent === 'import'; })")
        let html = try await content()
        XCTAssertTrue(html.contains(">import os\ndef f(x):"), html)
        // The text on the page is what the document holds.
        let same = try await call("return document.querySelector('.tn-code code').textContent.trimEnd() === editor.state.doc.nodeAt(\(Self.blockPos)).textContent;") as? Bool
        XCTAssertEqual(same, true)
    }

    func testABlockTurnedIntoTextLosesItsColours() async throws {
        try await load(Self.python)
        try await wait(for: Self.hasColours)
        try await call("editor.chain().setTextSelection(\(Self.blockPos) + 2).setNode('paragraph').run();")
        let left = try await call("return document.querySelectorAll('.tiptap p span[class]').length;") as? Int
        XCTAssertEqual(left, 0)
    }

    // MARK: Typing

    /// Puts the caret `offset` characters into the first code block (from its end when negative).
    private func putCaret(at offset: Int) async throws {
        try await call("""
        const at = \(Self.blockPos), size = editor.state.doc.nodeAt(at).content.size;
        editor.commands.setTextSelection(at + 1 + (offset < 0 ? size + 1 + offset : offset));
        """, ["offset": offset])
    }

    /// Return as the page gets it; whether the page may still act on it itself.
    @discardableResult
    private func pressReturn(shift: Bool = false) async throws -> Bool {
        let result = try await call("""
        const event = new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, shiftKey: shift, bubbles: true, cancelable: true });
        return editor.view.dom.dispatchEvent(event);
        """, ["shift": shift])
        return try XCTUnwrap(result as? Bool)
    }

    private func type(_ text: String) async throws {
        try await call("""
        const { from, to } = editor.state.selection;
        if (!editor.view.someProp('handleTextInput', (f) => f(editor.view, from, to, text))) editor.view.dispatch(editor.state.tr.insertText(text));
        """, ["text": text])
    }

    func testReturnAddsALineInTheSameBlock() async throws {
        try await load("<pre><code class=\"language-text-x-python\">def f(x):\n    return x</code></pre>")
        // At the end, with the line's indentation.
        try await putCaret(at: -1)
        let pageMayAct = try await pressReturn()
        XCTAssertFalse(pageMayAct, "the page would split the block")
        try await type("y = 1")
        // In the middle of a line.
        try await putCaret(at: 4)
        try await pressReturn()
        let html = try await content()
        XCTAssertEqual(html, "<pre><code class=\"language-text-x-python\">def \nf(x):\n    return x\n    y = 1</code></pre>")
        // A moment later nothing else has happened: ProseMirror carries out a Return of its own after 200 ms.
        try await Task.sleep(for: .milliseconds(400))
        let later = try await content()
        XCTAssertEqual(later, html)
        let blocks = try await call("return document.querySelectorAll('.tn-code, .tn-code pre, .tn-code code').length;") as? Int
        XCTAssertEqual(blocks, 3)
    }

    func testReturnInACodeBlockInAList() async throws {
        try await load("<ul><li>Step<pre><code class=\"language-text-plain\">a</code></pre></li></ul>")
        try await putCaret(at: -1)
        try await pressReturn()
        try await type("b")
        let html = try await content()
        XCTAssertEqual(html, "<ul><li><p>Step</p><pre><code class=\"language-text-plain\">a\nb</code></pre></li></ul>")
    }

    func testTheThirdReturnLeavesTheBlock() async throws {
        try await load("<pre><code class=\"language-text-plain\">  a</code></pre>")
        try await putCaret(at: -1)
        for _ in 0..<3 { try await pressReturn() }
        try await type("after")
        let html = try await content()
        XCTAssertEqual(html, "<pre><code class=\"language-text-plain\">  a</code></pre><p>after</p>")
        // Shift+Return never does.
        try await load("<pre><code class=\"language-text-plain\">a</code></pre>")
        try await putCaret(at: -1)
        for _ in 0..<3 { try await pressReturn(shift: true) }
        try await type("b")
        let kept = try await content()
        XCTAssertEqual(kept, "<pre><code class=\"language-text-plain\">a\n\n\nb</code></pre>")
    }

    func testLineBreaksWithoutAKey() async throws {
        try await load("<pre><code class=\"language-text-plain\">a</code></pre>")
        try await putCaret(at: -1)
        let mayAct = try await call("""
        const send = (inputType, data) => editor.view.dom.dispatchEvent(new InputEvent('beforeinput', { inputType, data, bubbles: true, cancelable: true }));
        return [send('insertParagraph', null), send('insertText', 'b\\nc'), send('insertText', 'd')];
        """) as? [Bool]
        XCTAssertEqual(mayAct, [false, false, true])
        let html = try await content()
        XCTAssertEqual(html, "<pre><code class=\"language-text-plain\">a\nb\nc</code></pre>")
    }

    /// The page as iOS leaves it when it breaks a line by itself, and text that lands beside the `<code>`.
    func testTextBesideTheCodeIsNeverLost() async throws {
        try await load("<p>x</p><pre><code class=\"language-text-plain\">one two</code></pre>")
        try await call("""
        const code = document.querySelector('.tn-code code'), second = code.cloneNode(false);
        code.firstChild.data = 'one';
        second.append(' two');
        code.after(second);
        """)
        try await wait(for: "editorBridge.getContent().indexOf('one\\n two') > 0")
        let split = try await content()
        XCTAssertEqual(split, "<p>x</p><pre><code class=\"language-text-plain\">one\n two</code></pre>")
        for (place, expected) in [("after", "ab"), ("before", "ba")] {
            try await load("<pre><code class=\"language-text-plain\">a</code></pre>")
            try await call("document.querySelector('.tn-code code').\(place)('b');")
            try await wait(for: "editor.state.doc.textContent.length === 2")
            let html = try await content()
            XCTAssertEqual(html, "<pre><code class=\"language-text-plain\">\(expected)</code></pre>")
            let shown = try await call("return document.querySelector('.tn-code pre').textContent;") as? String
            XCTAssertEqual(shown, expected)
        }
        // One that a note has without a language stays without.
        try await load("<pre><code>a</code></pre>")
        try await putCaret(at: -1)
        try await type("b")
        let plain = try await content()
        XCTAssertEqual(plain, "<pre><code>ab</code></pre>")
        // An empty block whose `<code>` the page threw away.
        try await load("<pre><code class=\"language-text-plain\"></code></pre>")
        try await call("const pre = document.querySelector('.tn-code pre'); pre.replaceChildren('typed');")
        try await wait(for: "editor.state.doc.textContent === 'typed'")
        let typed = try await content()
        XCTAssertEqual(typed, "<pre><code class=\"language-text-plain\">typed</code></pre>")
    }

    func testCurlyQuotesAndDashesArePlainInCode() async throws {
        try await load("<pre><code class=\"language-text-plain\">a</code></pre><p>b</p>")
        try await putCaret(at: -1)
        try await type(" “x” ‘y’ — z")
        try await call("editor.commands.focus('end');")
        try await type(" “x”")
        let html = try await content()
        XCTAssertEqual(html, "<pre><code class=\"language-text-plain\">a \"x\" 'y' -- z</code></pre><p>b “x”</p>")
    }

    func testTheButtonMakesOneBlockOfSeveralParagraphsAndBack() async throws {
        try await load("<p>zero</p><p>one</p><p><strong>two</strong> 2</p><p></p><p>four</p>")
        try await call("""
        const at = []; editor.state.doc.forEach((node, pos) => at.push(pos));
        editor.commands.setTextSelection({ from: at[1] + 1, to: at[4] + 2 });
        trinoteCodeBlocks.toggle();
        """)
        let on = try await content()
        XCTAssertTrue(on.hasPrefix("<p>zero</p><pre><code class=\"language-text-x-trilium-auto\">one"), on)
        XCTAssertTrue(on.hasSuffix(">one\ntwo 2\n\nfour</code></pre>"), on)
        // The caret stays where it is in the text.
        try await putCaret(at: 6)
        try await call("trinoteCodeBlocks.toggle(); editor.commands.insertContent('|');")
        let off = try await content()
        XCTAssertEqual(off, "<p>zero</p><p>one</p><p>tw|o 2</p><p></p><p>four</p>")
    }

    func testATapBelowALastCodeBlockGoesOnUnderIt() async throws {
        try await load("<p>x</p><pre><code class=\"language-text-plain\">a</code></pre>")
        for _ in 0..<2 {
            try await call("""
            const box = document.querySelector('.tiptap').lastElementChild.getBoundingClientRect();
            document.getElementById('editor-container').dispatchEvent(new MouseEvent('click', { clientX: 40, clientY: box.bottom + 60, bubbles: true, cancelable: true }));
            """)
        }
        let children = try await call("return editor.state.doc.childCount;") as? Int
        XCTAssertEqual(children, 3, "one paragraph, however often it is tapped")
        let isBelow = try await call("return editor.state.selection.$from.parent.type.name;") as? String
        XCTAssertEqual(isBelow, "paragraph")
    }

    // MARK: Settings

    func testTheMenuReportsTheBlocksSettings() async throws {
        try await load("<pre data-box-size=\"resizable\" data-code-line-numbers=\"true\" data-code-tab-width=\"2\" data-code-wrap-lines=\"false\" data-position=\"left\" style=\"--include-note-height:12em;--include-note-width:50%;\"><code class=\"language-text-x-python\">x = 1</code></pre>")
        try await call("document.querySelector('.tn-code__menu').click();")
        let deadline = Date().addingTimeInterval(5)
        while recorder.requests.last?["action"] as? String != "codeBlockMenu", Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        let request = try XCTUnwrap(recorder.requests.last)
        XCTAssertEqual(request["language"] as? String, "text-x-python")
        XCTAssertEqual(request["text"] as? String, "x = 1")
        let settings = CodeBlockSettings(editorValues: try XCTUnwrap(request["settings"] as? [String: Any]))
        XCTAssertEqual(settings.showsLineNumbers, true)
        XCTAssertEqual(settings.wrapsLines, false)
        XCTAssertEqual(settings.tabWidth, 2)
        XCTAssertTrue(settings.isFixedSize)
        XCTAssertEqual(settings.position, .left)
        XCTAssertEqual(settings.width, 50)
        XCTAssertEqual(settings.height, 12)

        // Written back unchanged, nothing changes.
        let before = try await content()
        try await call("editorBridge.setCodeBlockSettings(pos, values);", ["pos": request["pos"]!, "values": settings.editorValues])
        let after = try await content()
        XCTAssertEqual(after, before)
    }

    func testSettingsAreWrittenAsTriliumsAttributes() async throws {
        try await load(Self.python)
        let plain = try await content()
        var settings = CodeBlockSettings()
        settings.showsLineNumbers = true
        settings.wrapsLines = false
        settings.tabWidth = 8
        settings.isFixedSize = true
        settings.setHeight(15)
        settings.setWidth(60)
        settings.setPosition(.wrapRight)
        try await call("editorBridge.setCodeBlockSettings(\(Self.blockPos), values);", ["values": settings.editorValues])
        let html = try await content()
        for part in ["data-code-line-numbers=\"true\"", "data-code-wrap-lines=\"false\"", "data-code-tab-width=\"8\"", "data-box-size=\"resizable\"",
                     "data-editable=\"true\"", "data-position=\"wrap-right\"", "--include-note-height:15em", "--include-note-width:60%"] {
            XCTAssertTrue(html.replacingOccurrences(of: ": ", with: ":").contains(part), "\(part) missing: \(html)")
        }
        let numbers = try await call("return document.querySelector('.tn-code__gutter').textContent;") as? String
        XCTAssertEqual(numbers, "12")
        // Trilium's defaults again: the block has no attributes left.
        try await call("editorBridge.setCodeBlockSettings(\(Self.blockPos), values);", ["values": CodeBlockSettings().editorValues])
        let back = try await content()
        XCTAssertEqual(back, plain)
    }

    func testChoosingALanguage() async throws {
        try await load(Self.python)
        let label = try await call("return document.querySelector('.tn-code__menu').textContent;") as? String
        XCTAssertEqual(label?.hasPrefix("Python"), true, label ?? "")
        try await call("editorBridge.setCodeBlockLanguage(\(Self.blockPos), 'text-x-ruby');")
        var html = try await content()
        XCTAssertTrue(html.contains("<code class=\"language-text-x-ruby\">"), html)
        try await call("editorBridge.setCodeBlockLanguage(\(Self.blockPos), '');")
        html = try await content()
        XCTAssertTrue(html.contains("<code class=\"language-text-x-trilium-auto\">"), html)
    }

    func testUnknownSizesAreKept() {
        let values: [String: Any] = ["boxSize": "resizable", "width": "300px", "height": "200px", "position": "inline"]
        var settings = CodeBlockSettings(editorValues: values)
        XCTAssertEqual(settings.editorValues["width"], "300px")
        XCTAssertEqual(settings.editorValues["height"], "200px")
        XCTAssertEqual(settings.editorValues["position"], "inline")
        settings.setWidth(100)
        settings.setHeight(10)
        XCTAssertEqual(settings.editorValues["width"], "")
        XCTAssertEqual(settings.editorValues["height"], "10em")
    }

    // MARK: Sort

    private func sort(selecting script: String, descending: Bool = false) async throws -> String {
        try await call("\(script); trinoteSortBlocks.sort(editor, \(descending), function() { window.sortedRows = true; });")
        return try await content()
    }

    func testAListIsSortedWithTheItemsUnderItsItems() async throws {
        try await load("<ul><li>pear<ul><li>z</li><li>a</li></ul></li><li>Apple</li><li>item 10</li><li>item 9</li></ul>")
        let html = try await sort(selecting: "editor.commands.setTextSelection(4)")
        let order = ["Apple", "item 9", "item 10", "pear", ">z", ">a"].map { html.range(of: $0)?.lowerBound }
        XCTAssertFalse(order.contains(nil), html)
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted(), html)
    }

    func testSelectedParagraphsAreSorted() async throws {
        try await load("<p>first</p><p>cherry</p><p>banana</p><p>last</p>")
        let html = try await sort(selecting: "editor.commands.setTextSelection({ from: 8, to: 22 })")
        XCTAssertEqual(html, "<p>first</p><p>banana</p><p>cherry</p><p>last</p>")
        let nothing = try await call("editor.commands.setTextSelection(2); return trinoteSortBlocks.canSort(editor.state);") as? Bool
        XCTAssertEqual(nothing, false, "a caret in a paragraph has nothing to sort")
    }

    func testTaskItemsKeepTheirState() async throws {
        try await load("<ul class=\"todo-list\"><li><label class=\"todo-list__label\"><input type=\"checkbox\" disabled=\"disabled\" checked=\"checked\"><span class=\"todo-list__label__description\">b</span></label></li><li><label class=\"todo-list__label\"><input type=\"checkbox\" disabled=\"disabled\"><span class=\"todo-list__label__description\">a</span></label></li></ul>")
        let html = try await sort(selecting: "editor.commands.setTextSelection(4)")
        let a = try XCTUnwrap(html.range(of: ">a<")), b = try XCTUnwrap(html.range(of: ">b<")), checked = try XCTUnwrap(html.range(of: "checked"))
        XCTAssertTrue(a.lowerBound < b.lowerBound && a.lowerBound < checked.lowerBound && checked.lowerBound < b.lowerBound, html)
    }

    // MARK: Pasted note links

    func testAPastedNoteLinkBecomesATriliumLink() async throws {
        guard case .note(let noteId, let target) = TriliumAppLink("trilium://notes/abcd1234?block=b1&heading=My%20Title") else { return XCTFail("not a link") }
        let href = TriliumAppLink.noteHref(noteId: noteId, target: target)
        XCTAssertEqual(href, "#root/abcd1234?block=b1&heading=My%20Title")
        XCTAssertEqual(TriliumAppLink.noteHref(noteId: "abcd1234", target: nil), "#root/abcd1234")

        try await load("<p>see </p>")
        try await call("editor.commands.setTextSelection(5); editorBridge.pasteNoteLink('#root/abcd1234', 'Plans & <ideas>');")
        var html = try await content()
        XCTAssertTrue(html.contains("<a class=\"reference-link\" href=\"#root/abcd1234\">Plans &amp; &lt;ideas&gt;</a>"), html)

        try await load("<p>see this</p>")
        try await call("editor.commands.setTextSelection({ from: 5, to: 9 }); editorBridge.pasteNoteLink('#root/abcd1234', 'Plans');")
        html = try await content()
        XCTAssertTrue(html.contains("href=\"#root/abcd1234\"") && html.contains(">this</a>") && !html.contains("Plans"), html)
    }
}
