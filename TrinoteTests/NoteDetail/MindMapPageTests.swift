import WebKit
import XCTest
@testable import Trinote

/// The real mind map pages with the bundled Mind Elixir: what a Trilium map holds is drawn, and comes back out of the
/// editor as it was, apart from what was edited.
@MainActor
final class MindMapPageTests: XCTestCase {
    private final class Recorder: NSObject, WKScriptMessageHandler {
        var ready = false
        var changes = 0
        var picks: [String] = []

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "mindmapEditorReady", "mindmapViewerReady": ready = true
            case "mindmapChanged": changes += 1
            case "mindmapPick": picks.append(message.body as? String ?? "")
            default: break
            }
        }
    }

    private var recorder = Recorder()
    private var host = MindMapPageHost()
    private var openedNotes: [String] = []
    private var web: WKWebView!

    override func tearDown() async throws {
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web = nil
        try await super.tearDown()
    }

    private func open(_ page: String, _ json: String? = nil, texts: [String: String] = [:]) async throws {
        recorder = Recorder()
        host = MindMapPageHost()
        openedNotes = []
        host.openNote = { [unowned self] in openedNotes.append($0) }
        host.noteTitle = { $0 == "abc123" ? "Timetable" : nil }
        let controller = WKUserContentController()
        for name in ["mindmapEditorReady", "mindmapViewerReady", "mindmapChanged", "mindmapPick"] { controller.add(recorder, name: name) }
        host.install(in: controller)
        let named = String(decoding: try JSONEncoder().encode(texts), as: UTF8.self)
        controller.addUserScript(WKUserScript(source: "window.trinotePageTexts = \(named);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        web.overrideUserInterfaceStyle = .light
        let url = try XCTUnwrap(Bundle.main.url(forResource: page, withExtension: "html"))
        web.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        try await wait("the page never got ready", seconds: 30) { self.recorder.ready }
        let object = page == "mindmap-editor" ? "mindmapEditor" : "mindmapViewer"
        _ = try await call("await window.\(object).load(json);", ["json": json ?? Self.map])
        let problem = try await string("return document.getElementById('error').textContent;")
        XCTAssertEqual(problem, "")
    }

    private func wait(_ message: String, seconds: Double = 10, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return XCTFail(message) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(Self.helpers + body, arguments: arguments, contentWorld: .page)
    }

    private func string(_ body: String, _ arguments: [String: Any] = [:]) async throws -> String? {
        try await call(body, arguments) as? String
    }

    private func saved() async throws -> [String: Any] {
        let json = try await string("return window.mindmapEditor.getData();")
        return try Self.object(XCTUnwrap(json))
    }

    private func savedNode(_ id: String) async throws -> [String: Any] {
        let map = try await saved()
        return try XCTUnwrap(Self.node(id, in: XCTUnwrap(map["nodeData"] as? [String: Any])))
    }

    private static func object(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private static func node(_ id: String, in node: [String: Any]) -> [String: Any]? {
        if node["id"] as? String == id { return node }
        for child in node["children"] as? [[String: Any]] ?? [] {
            if let found = Self.node(id, in: child) { return found }
        }
        return nil
    }

    /// `topic(id)` is a node's element; `write` stands for typing into a field, `leave` for leaving it.
    private static let helpers = """
    const topic = (id) => mind.findEle(id);
    const field = () => document.getElementById('input-box');
    const write = (element, html) => { element.innerHTML = html; element.dispatchEvent(new Event('input', { bubbles: true })); };
    const leave = (element) => element.dispatchEvent(new Event('blur'));
    const panel = (selector) => document.querySelector('.nm-panel ' + selector);

    """

    private static let html = #"<b onclick=\"x()\">Bold</b><script>window.hacked = 1</script><img src=\"x\" onerror=\"window.hacked = 2\"><a href=\"javascript:hack()\">go</a>"#

    private static let map = """
    {"nodeData":{"id":"root","topic":"Trip","children":[
      {"id":"a","topic":"Pack","direction":0,"icons":["bx bx-star","🎒"],"tags":["soon",{"text":"big","style":{"color":"red"}}],
       "memo":"<p>Bring the <strong>blue</strong> bag</p>","children":[{"id":"a1","topic":"Shoes","memo":"2 < 3"}]},
      {"id":"b","topic":"Tickets","direction":1,"hyperLink":"#root/abc123","style":{"background":"#e0313140"},
       "children":[{"id":"b1","topic":"Train"},{"id":"b2","topic":"Boat"}]},
      {"id":"c","topic":"Old remark","direction":1,"note":"<p>From Trinote</p>"},
      {"id":"h","topic":"HTML","direction":0,"dangerouslySetInnerHTML":"\(html)"}
    ]},"arrows":[{"id":"r1","label":"leads to","from":"a","to":"b"}],"summaries":[],"direction":2,
    "theme":{"name":"Dark","type":"dark","palette":["#000000"],"cssVar":{"--bgcolor":"#123456"}},"meta":{"x":1},"laterPart":{"keep":true}}
    """

    // MARK: - Saving

    func testAnUntouchedMapComesBackAsItWas() async throws {
        try await open("mindmap-editor")
        let before = try Self.object(Self.map), after = try await saved()
        XCTAssertEqual(after["nodeData"] as? NSDictionary, before["nodeData"] as? NSDictionary)
        XCTAssertEqual(after["direction"] as? Int, 2)
        XCTAssertEqual(after["meta"] as? NSDictionary, ["x": 1])
        XCTAssertEqual(after["laterPart"] as? NSDictionary, ["keep": true])
        XCTAssertEqual((after["arrows"] as? [[String: Any]])?.first?["label"] as? String, "leads to")
        XCTAssertNil(after["theme"], "the theme is that of the device that saved the map")
        XCTAssertEqual(recorder.changes, 0, "opening isn't an edit")
    }

    func testTextStillBeingTypedIsSaved() async throws {
        try await open("mindmap-editor")
        _ = try await call("mind.addChild(topic('b')); await Promise.resolve(); write(field(), 'Bus');")
        try await wait("typing wasn't reported") { self.recorder.changes > 0 }
        let children = try await savedNode("b")["children"] as? [[String: Any]]
        XCTAssertEqual(children?.compactMap { $0["topic"] as? String }, ["Train", "Boat", "Bus"])
        let whileTyping = try await call("return !!field();") as? Bool
        XCTAssertEqual(whileTyping, true, "saving leaves the field open")

        _ = try await call("leave(field());")
        let committed = try await savedNode("b")["children"] as? [[String: Any]]
        XCTAssertEqual(committed?.last?["topic"] as? String, "Bus")
    }

    func testOpeningAFieldOrABranchIsNoEdit() async throws {
        try await open("mindmap-editor")
        _ = try await call("mind.beginEdit(topic('b1')); await Promise.resolve(); leave(field()); mind.focusNode(topic('b'));")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(recorder.changes, 0)
        let map = try await saved()
        XCTAssertEqual(map["direction"] as? Int, 2, "the map keeps its own layout while a branch is shown alone")
        XCTAssertNotNil(Self.node("a", in: try XCTUnwrap(map["nodeData"] as? [String: Any])))

        _ = try await call("mind.cancelFocus(); mind.initLeft();")
        try await wait("a new layout wasn't reported") { self.recorder.changes > 0 }
        let turned = try await saved()
        XCTAssertEqual(turned["direction"] as? Int, 0)
    }

    func testNamesOfNewPartsAreInTheAppsLanguage() async throws {
        try await open("mindmap-editor", texts: ["New Node": "Neuer Knoten", "Link": "Verknüpfung", "Summary": "Zusammenfassung"])
        _ = try await call("""
        mind.addChild(topic('b')); await Promise.resolve(); leave(field());
        mind.createArrow(topic('b1'), topic('b2'), { bidirectional: true });
        mind.selectNodes([topic('b1'), topic('b2')]);
        mind.createSummary(); await Promise.resolve(); leave(field());
        """)
        let map = try await saved()
        let nodes = try await savedNode("b")["children"] as? [[String: Any]]
        XCTAssertEqual(nodes?.last?["topic"] as? String, "Neuer Knoten")
        let arrow = try XCTUnwrap((map["arrows"] as? [[String: Any]])?.last)
        XCTAssertEqual(arrow["label"] as? String, "Verknüpfung")
        XCTAssertEqual(arrow["bidirectional"] as? Bool, true)
        XCTAssertEqual((map["summaries"] as? [[String: Any]])?.compactMap { $0["label"] as? String }, ["Zusammenfassung"])
        let shown = try await string("return mind.nodes.querySelector('.svg-label[data-type=summary]').textContent;")
        XCTAssertEqual(shown, "Zusammenfassung")

        // The title being typed on a summary is saved as well.
        _ = try await call("mind.editSummary(mind.nodes.querySelector('.summary g')); await Promise.resolve(); write(field(), 'Fahrt');")
        let typed = try await saved()["summaries"] as? [[String: Any]]
        XCTAssertEqual(typed?.first?["label"] as? String, "Fahrt")
    }

    // MARK: - Drawing

    func testIconsLinksAndRemarksAreDrawn() async throws {
        try await open("mindmap-editor")
        let icons = try await call("return Array.from(topic('a').children, e => e.className + '|' + e.textContent);") as? [String]
        XCTAssertEqual(icons?.prefix(3), ["tn-icon bx bx-star mind-map-lead-icon|", "text|Pack", "icons|🎒"])
        let glyph = try await string("return getComputedStyle(topic('a').firstElementChild, '::before').content;")
        XCTAssertNotNil(glyph)
        XCTAssertFalse(["none", "\"◆\"", ""].contains(glyph), "drawn as \(glyph ?? "nothing")")
        let marked = try await call("return ['root','a','a1','b','c'].map(id => topic(id).hasAttribute('data-has-memo'));") as? [Bool]
        XCTAssertEqual(marked, [false, true, true, false, true])
        let link = try await call("const a = topic('b').querySelector('a'); return [a.getAttribute('href'), a.dataset.link, a.target];") as? [String]
        XCTAssertEqual(link, ["#", "#root/abc123", ""])
        let background = try await string("return mind.container.style.getPropertyValue('--bgcolor');")
        XCTAssertEqual(background, "#ffffff", "the note's own background, not the stored theme's")
    }

    func testLinksOpenInTheApp() async throws {
        try await open("mindmap-editor")
        _ = try await call("topic('b').querySelector('a').click();")
        try await wait("the link wasn't handed over") { !self.openedNotes.isEmpty }
        XCTAssertEqual(openedNotes, ["abc123"])
        XCTAssertEqual(recorder.changes, 0)
    }

    func testHTMLInANodeCantRun() async throws {
        try await open("mindmap-editor")
        let shown = try await string("return topic('h').innerHTML;")
        XCTAssertEqual(shown, ##"<b>Bold</b><img><a data-link="javascript:hack()" href="#">go</a>"##)

        // Pasted nodes come from outside too. A copy inside the map keeps the original as it is stored.
        _ = try await call("""
        const outside = { id: 'x', topic: 'x', dangerouslySetInnerHTML: '<i onclick="hack()">x</i><iframe src="https://example.com"></iframe>' };
        await mind.copyNodes([{ nodeObj: outside }, { nodeObj: topic('h').nodeObj }], topic('b1'));
        """)
        let copies = try await savedNode("b1")["children"] as? [[String: Any]]
        XCTAssertEqual(copies?.compactMap { $0["dangerouslySetInnerHTML"] as? String }, ["<i>x</i>", #"<b>Bold</b><img><a href="javascript:hack()">go</a>"#])
        let original = try await savedNode("h")["dangerouslySetInnerHTML"] as? String
        XCTAssertEqual(original, Self.html.replacingOccurrences(of: #"\""#, with: "\""))
        let hacked = try await call("return window.hacked || 0;") as? Int
        XCTAssertEqual(hacked, 0)
    }

    func testTheAppearanceIsFollowed() async throws {
        try await open("mindmap-viewer")
        // A web view only hears of the appearance in a window.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try XCTUnwrap(scene.windows.first).addSubview(web)
        defer { web.removeFromSuperview() }
        let color = { try await self.string("return getComputedStyle(mind.container).backgroundColor;") }
        var background = try await color()
        XCTAssertEqual(background, "rgb(255, 255, 255)")
        web.overrideUserInterfaceStyle = .dark
        let deadline = Date().addingTimeInterval(5)
        repeat {
            try await Task.sleep(for: .milliseconds(100))
            background = try await color()
        } while background != "rgb(0, 0, 0)" && Date() < deadline
        XCTAssertEqual(background, "rgb(0, 0, 0)")
    }

    // MARK: - The panel

    func testARemarkKeepsItsFormatting() async throws {
        try await open("mindmap-editor")
        let shown = try await string("mind.selectNode(topic('a')); return panel('[data-role=note]').innerHTML;")
        XCTAssertEqual(shown, "<p>Bring the <strong>blue</strong> bag</p>")
        let plain = try await string("mind.selectNode(topic('a1')); return panel('[data-role=note]').innerHTML;")
        XCTAssertEqual(plain, "<p>2 &lt; 3</p>")

        _ = try await call("""
        mind.selectNode(topic('a')); write(panel('[data-role=note]'), '<p>Bring the <strong>red</strong> bag</p>');
        mind.selectNode(topic('c')); write(panel('[data-role=note]'), '<p>Newer</p>');
        mind.selectNode(topic('b1')); write(panel('[data-role=note]'), '<p>First</p>');
        """)
        try await wait("a remark wasn't reported") { self.recorder.changes > 0 }
        let a = try await savedNode("a"), c = try await savedNode("c"), b1 = try await savedNode("b1")
        XCTAssertEqual(a["memo"] as? String, "<p>Bring the <strong>red</strong> bag</p>")
        XCTAssertNil(a["note"])
        XCTAssertEqual(c["memo"] as? String, "<p>Newer</p>")
        XCTAssertEqual(c["note"] as? String, "<p>Newer</p>", "earlier versions of Trinote look there first")
        XCTAssertEqual(b1["memo"] as? String, "<p>First</p>")

        _ = try await call("mind.selectNode(topic('c')); write(panel('[data-role=note]'), '<p><br></p>');")
        let cleared = try await savedNode("c")
        XCTAssertNil(cleared["memo"])
        XCTAssertNil(cleared["note"])
        let mark = try await call("return topic('c').hasAttribute('data-has-memo');") as? Bool
        XCTAssertEqual(mark, false)
    }

    func testUndoBringsRemarksBack() async throws {
        try await open("mindmap-editor")
        _ = try await call("mind.selectNode(topic('b1')); write(panel('[data-role=note]'), '<p>Seat 12</p>'); leave(panel('[data-role=note]')); await mind.removeNodes([topic('b1')]);")
        let removed = try await saved()
        XCTAssertNil(Self.node("b1", in: try XCTUnwrap(removed["nodeData"] as? [String: Any])))
        _ = try await call("mind.undo();")
        let back = try await savedNode("b1")
        XCTAssertEqual(back["memo"] as? String, "<p>Seat 12</p>")
        _ = try await call("mind.undo();")
        let earlier = try await savedNode("b1")
        XCTAssertNil(earlier["memo"])
        _ = try await call("mind.redo();")
        let again = try await savedNode("b1")
        XCTAssertEqual(again["memo"] as? String, "<p>Seat 12</p>")
    }

    func testUndoKeepsOnlyTheLastSteps() async throws {
        try await open("mindmap-editor")
        _ = try await call("for (let i = 1; i <= 40; i++) await mind.reshapeNode(topic('b1'), { topic: 'Train ' + i });")
        let steps = try await call("return mind.historyStack.entries.length;") as? Int
        XCTAssertEqual(steps, 30)
        _ = try await call("for (let i = 0; i < 40; i++) mind.undo();")
        let node = try await savedNode("b1")
        XCTAssertEqual(node["topic"] as? String, "Train 10")
    }

    func testIconsAndNotesArePickedInTheApp() async throws {
        try await open("mindmap-editor")
        _ = try await call("mind.selectNode(topic('b1')); panel('[data-role=icon-pick]').click();")
        try await wait("the icon picker wasn't asked for") { self.recorder.picks == ["icon"] }
        _ = try await call("await window.mindmapEditor.addIcon('bx bx-car');")
        // The selection may be gone by the time the answer comes.
        _ = try await call("panel('[data-role=link-note]').click(); mind.clearSelection(); window.mindmapEditor.linkNote('abc123');")
        XCTAssertEqual(recorder.picks, ["icon", "note"])
        let node = try await savedNode("b1")
        XCTAssertEqual(node["icons"] as? [String], ["bx bx-car"])
        XCTAssertEqual(node["hyperLink"] as? String, "#root/abc123")
        let lead = try await string("return topic('b1').firstElementChild.className;")
        XCTAssertEqual(lead, "tn-icon bx bx-car mind-map-lead-icon")

        try await Task.sleep(for: .milliseconds(200))
        let title = try await string("return panel('[data-role=linked-note]').innerText.trim();")
        XCTAssertEqual(title, "Timetable")
        _ = try await call("panel('[data-role=linked-note] [data-role=link-clear]').click();")
        let cleared = try await savedNode("b1")
        XCTAssertNil(cleared["hyperLink"])
    }

    func testThePanelWritesWhatTriliumWrites() async throws {
        try await open("mindmap-editor")
        _ = try await call("""
        mind.selectNode(topic('a')); panel('[data-remove-tag="0"]').click();
        mind.selectNode(topic('b1')); panel('[data-size=XL]').click(); panel('[data-role=bg] [data-color]').click();
        panel('[data-role=link-open]').click(); panel('[data-role=link-input]').value = 'example.com/plan'; panel('[data-role=link-apply]').click();
        """)
        let a = try await savedNode("a"), b1 = try await savedNode("b1")
        XCTAssertEqual(a["tags"] as? NSArray, [["text": "big", "style": ["color": "red"]]], "a tag keeps its style")
        XCTAssertEqual(b1["style"] as? NSDictionary, ["fontSize": "32px", "background": "#e0313140"])
        XCTAssertEqual(b1["hyperLink"] as? String, "https://example.com/plan")
        _ = try await call("panel('[data-size=M]').click(); panel('[data-clear=background]').click();")
        let plain = try await savedNode("b1")
        XCTAssertNil(plain["style"], "a medium node has no size of its own")
    }

    /// A finger on a node may start a drag, a long press or a double tap, so the panel waits until it was a tap.
    private static let finger = """
    const finger = (type, id) => {
        const box = topic(id).getBoundingClientRect(), at = { clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
        topic(id).dispatchEvent(new PointerEvent(type, { ...at, pointerType: 'touch', pointerId: 7, button: 0, bubbles: true }));
    };
    const tap = (id) => { finger('pointerdown', id); finger('pointerup', id); topic(id).click(); };
    const isClosed = () => document.querySelector('.nm-panel').hidden;
    const pause = (ms) => new Promise((done) => setTimeout(done, ms));

    """

    func testAFingerOpensThePanelOnlyWithATap() async throws {
        try await open("mindmap-editor")
        let tapped = try await call(Self.finger + """
        finger('pointerdown', 'root'); const down = isClosed();
        finger('pointerup', 'root'); topic('root').click(); const lifted = isClosed();
        await pause(800);
        const edge = document.querySelector('.nm-panel').getBoundingClientRect().left;
        return [down, lifted, isClosed(), topic('root').getBoundingClientRect().left < edge - 40];
        """) as? [Bool]
        XCTAssertEqual(tapped, [true, true, false, true], "open after the tap, with the node beside it")

        let twice = try await call(Self.finger + """
        mind.clearSelection();
        tap('b1'); await pause(60); tap('b1'); await pause(500);
        return [!!field(), isClosed()];
        """) as? [Bool]
        XCTAssertEqual(twice, [true, true], "a double tap opens the text field, not the panel")
    }

    /// The map stays under the fingers: while one moves it and a second joins, while both zoom and move it, and when one
    /// of them lifts and the other goes on.
    func testTwoFingersZoomAndMoveTheMapAtOnce() async throws {
        let branches = (1...6).map { #"{"id":"n\#($0)","topic":"Branch \#($0)","children":[{"id":"l\#($0)","topic":"Leaf \#($0)"}]}"# }
        let map = #"{"nodeData":{"id":"root","topic":"Middle","children":[\#(branches.joined(separator: ","))]},"direction":2}"#
        for page in ["mindmap-viewer", "mindmap-editor"] {
            try await open(page, map)
            _ = try await call("""
                // A made-up finger can't be captured.
                for (const name of ['setPointerCapture', 'releasePointerCapture']) Element.prototype[name] = function () {};
                window.finger = (type, id, x, y, isPrimary) => mind.container.dispatchEvent(new PointerEvent('pointer' + type, {
                    pointerId: id, pointerType: 'touch', isPrimary: !!isPrimary, button: 0, clientX: x, clientY: y, bubbles: true
                }));
                """)
            var (x, y, zoom) = try await middle()

            /// What the fingers do, and where the middle node and the zoom should be then.
            func expect(_ what: String, _ fingers: String, _ change: () -> Void, line: UInt = #line) async throws {
                _ = try await call(fingers)
                change()
                let now = try await middle()
                XCTAssertEqual(now.x, x, accuracy: 1, "\(page): \(what)", line: line)
                XCTAssertEqual(now.y, y, accuracy: 1, "\(page): \(what)", line: line)
                XCTAssertEqual(now.zoom, zoom, accuracy: 0.01, "\(page): \(what)", line: line)
            }

            try await expect("one finger moves", "finger('down', 1, 100, 400, true); finger('move', 1, 130, 430); finger('move', 1, 160, 460);") { x += 60; y += 60 }
            try await expect("a second one joins", "finger('down', 2, 260, 460); finger('move', 1, 160, 460);") {}
            try await expect("they part", "finger('move', 2, 290, 460);") { x = 225 + (x - 210) * 1.3; y = 460 + (y - 460) * 1.3; zoom = 1.3 }
            try await expect("both move", "finger('move', 1, 140, 430); finger('move', 2, 270, 430);") { x -= 20; y -= 30 }
            try await expect("the first one lifts", "finger('up', 1, 140, 430);") {}
            try await expect("the other one moves on", "finger('move', 2, 300, 460);") { x += 30; y += 30 }
            try await expect("another one joins", "finger('down', 3, 100, 460);") {}
            try await expect("they come together", "finger('move', 2, 200, 460);") { x = 150 + (x - 200) * 0.5; y = 460 + (y - 460) * 0.5; zoom = 0.65 }
            try await expect("beyond the largest zoom", "finger('move', 2, 400, 460);") { x = 250 + (x - 150) * 1.4 / 0.65; y = 460 + (y - 460) * 1.4 / 0.65; zoom = 1.4 }
            try await expect("side by side there", """
                for (let i = 1; i <= 10; i++) { finger('move', 2, 400 - 3 * i, 460 - i); finger('move', 3, 100 - 3 * i, 460 - i); }
                """) { x -= 30; y -= 10 }
            try await expect("and back", "finger('move', 2, 170, 450);") { x = 120 + (x - 220) * 0.65 / 1.4; y = 450 + (y - 450) * 0.65 / 1.4; zoom = 0.65 }
            try await expect("both lift", "finger('up', 2, 170, 450); finger('up', 3, 70, 450);") {}
            try await expect("one finger again", "finger('down', 4, 200, 300, true); finger('move', 4, 210, 290); finger('up', 4, 210, 290);") { x += 10; y -= 10 }
            XCTAssertEqual(recorder.changes, 0, "\(page): looking around is no edit")
        }
    }

    /// Two fingers lifting from one node, right after each other, are neither a tap nor a double tap, which would open its
    /// panel or the node for typing.
    func testTwoFingersOnANodeAreNoTap() async throws {
        try await open("mindmap-editor")
        let isOpen = try await call("""
            for (const name of ['setPointerCapture', 'releasePointerCapture']) Element.prototype[name] = function () {};
            const node = mind.map.querySelector('.me-root .me-tpc'), at = node.getBoundingClientRect();
            const finger = (type, id, x) => node.dispatchEvent(new PointerEvent('pointer' + type, {
                pointerId: id, pointerType: 'touch', isPrimary: id === 1, button: 0, clientX: at.x + x, clientY: at.y + 5, bubbles: true
            }));
            finger('down', 1, 5); finger('down', 2, 25); finger('move', 2, 30); finger('up', 1, 5); finger('up', 2, 30);
            // The tap iOS may still send for one of them doesn't open the panel, one that a finger makes afterwards does.
            node.click();
            const opened = [];
            const wait = () => new Promise(done => setTimeout(done, 400));
            await wait(); opened.push(!document.querySelector('.nm-panel').hidden);
            finger('down', 1, 5); finger('up', 1, 5); node.click();
            await wait(); opened.push(!document.querySelector('.nm-panel').hidden);
            return [!!document.getElementById('input-box'), ...opened];
            """) as? [Bool]
        XCTAssertEqual(isOpen, [false, false, true], "typing, the panel after the two fingers, and after a tap")
        XCTAssertEqual(recorder.changes, 0)
    }

    /// Holding a node opens its menu. When the finger moves on instead of lifting, the menu closes and the node goes along.
    func testAHeldNodeCanBeDragged() async throws {
        let map = #"{"nodeData":{"id":"root","topic":"Middle","children":[{"id":"a","topic":"A","children":[{"id":"a1","topic":"A one"}]},{"id":"b","topic":"B"}]},"direction":1}"#
        try await open("mindmap-editor", map)
        let steps = try await call("""
            for (const name of ['setPointerCapture', 'releasePointerCapture']) Element.prototype[name] = function () {};
            mind.scale(0.6); mind.toCenter();
            const pause = (ms) => new Promise((done) => setTimeout(done, ms));
            const middle = (id) => { const box = topic(id).getBoundingClientRect(); return { x: box.left + box.width / 2, y: box.top + box.height / 2 }; };
            const menu = document.querySelector('.context-menu'), stylePanel = document.querySelector('.nm-panel');
            // A finger as the page hears of it: pointer events and touch events, all on the node it came down on.
            const finger = (node, type, touchType, at) => {
                node.dispatchEvent(new PointerEvent('pointer' + type, {
                    pointerId: 1, pointerType: 'touch', isPrimary: true, button: 0, clientX: at.x, clientY: at.y, bubbles: true
                }));
                const touch = new Touch({ identifier: 1, target: node, clientX: at.x, clientY: at.y });
                node.dispatchEvent(new TouchEvent('touch' + touchType, { touches: type === 'up' ? [] : [touch], changedTouches: [touch], bubbles: true }));
            };
            const held = topic('a1'), from = middle('a1'), to = middle('b');
            finger(held, 'down', 'start', from);
            await pause(600);
            finger(held, 'move', 'move', { x: from.x + 3, y: from.y + 2 });
            const isOpenWhileHeld = !menu.hidden;
            finger(held, 'move', 'move', { x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 });
            const isClosedOnTheWay = menu.hidden;
            finger(held, 'move', 'move', to); finger(held, 'move', 'move', { x: to.x, y: to.y + 4 });
            finger(held, 'up', 'end', to);
            // iOS sends a tap for the place where the finger came down.
            topic('b').click();
            await pause(500);
            const children = (id) => (topic(id).nodeObj.children || []).map((child) => child.id).join();
            return [String(isOpenWhileHeld), String(isClosedOnTheWay), children('a'), children('b'), String(stylePanel.hidden), document.body.className];
            """) as? [String]
        XCTAssertEqual(steps, ["true", "true", "", "a1", "true", ""], "menu open, menu closed, A's nodes, B's nodes, panel closed, nothing left behind")
        XCTAssertEqual(recorder.changes, 1)
    }

    /// No finger is quite still: a tap that moved a little opens a link, and one that moved the map doesn't.
    func testATapMayTremble() async throws {
        try await open("mindmap-viewer")
        _ = try await call("""
            for (const name of ['setPointerCapture', 'releasePointerCapture']) Element.prototype[name] = function () {};
            const link = topic('b').querySelector('a');
            window.tapLink = (distance) => {
                const send = (type, x) => link.dispatchEvent(new PointerEvent('pointer' + type, {
                    pointerId: 1, pointerType: 'touch', isPrimary: true, button: 0, clientX: 100 + x, clientY: 100, bubbles: true
                }));
                send('down', 0); send('move', distance); send('up', distance); link.click();
            };
            tapLink(40);
            """)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(openedNotes, [])
        _ = try await call("tapLink(3);")
        try await wait("the link never opened") { !self.openedNotes.isEmpty }
        XCTAssertEqual(openedNotes, ["abc123"])
    }

    /// Where the middle of the map's first node is, and the zoom.
    private func middle() async throws -> (x: Double, y: Double, zoom: Double) {
        let place = try await call("""
            const box = mind.map.querySelector('.me-root .me-tpc').getBoundingClientRect();
            return [box.x + box.width / 2, box.y + box.height / 2, mind.scaleVal];
            """) as? [Double]
        let values = try XCTUnwrap(place)
        return (values[0], values[1], values[2])
    }

    func testALongPressOpensTheMenu() async throws {
        try await open("mindmap-editor")
        let states = try await call(Self.finger + """
        const target = topic('b1'), box = target.getBoundingClientRect();
        const touch = new Touch({ identifier: 1, target, clientX: box.left + 4, clientY: box.top + 4 });
        finger('pointerdown', 'b1');
        target.dispatchEvent(new TouchEvent('touchstart', { touches: [touch], targetTouches: [touch], changedTouches: [touch], bubbles: true }));
        await pause(600);
        const isOpen = !document.querySelector('.context-menu').hidden;
        finger('pointerup', 'b1');
        document.getElementById('cm-add_child').click();
        await pause(100);
        return [isOpen, isClosed(), !!field(), topic('b1').nodeObj.children.length === 1];
        """) as? [Bool]
        XCTAssertEqual(states, [true, true, true, true], "the menu, then a new node being named, with the panel out of the way")
    }

    /// The keyboard shortens the page; the field goes to where it can be seen, beside the layout buttons.
    func testTheTextBeingTypedStaysInView() async throws {
        try await open("mindmap-editor")
        _ = try await call("mind.move(-1000, 0); mind.beginEdit(topic('root'));")
        web.frame.size.height = 260
        try await Task.sleep(for: .milliseconds(900))
        let isInView = try await call("""
        const box = field().getBoundingClientRect();
        return box.left >= 80 && box.top >= 0 && box.bottom <= innerHeight && innerHeight === 260;
        """) as? Bool
        XCTAssertEqual(isInView, true)
    }

    // MARK: - The reader

    func testTheReaderShowsRemarksAndNewerData() async throws {
        try await open("mindmap-viewer")
        let card = "const card = document.getElementById('remark'); return card.hidden ? '' : card.innerHTML;"
        let first = try await string("topic('a').click();" + card)
        XCTAssertEqual(first, "<p>Bring the <strong>blue</strong> bag</p>")
        let none = try await string("topic('b').click();" + card)
        XCTAssertEqual(none, "")

        let newer = ##"{"nodeData":{"id":"root","topic":"Trip","children":[{"id":"a","topic":"Unpack","memo":"<p>Wash <a href=\"#root/n1\">all</a></p>"}]},"direction":3}"##
        _ = try await call("topic('a').click(); await window.mindmapViewer.load(json);", ["json": newer])
        let state = try await call("return [topic('a').text.textContent, String(mind.direction), String(document.getElementById('remark').hidden)];") as? [String]
        XCTAssertEqual(state, ["Unpack", "3", "true"])
        _ = try await call("topic('a').click(); document.querySelector('#remark a').click();")
        try await wait("the remark's link wasn't handed over") { self.openedNotes == ["n1"] }

        // A map that can't be read says so, and the next one is drawn again.
        _ = try await call("await window.mindmapViewer.load('{}');")
        let problem = try await string("return document.getElementById('error').style.display;")
        XCTAssertEqual(problem, "block")
        _ = try await call("await window.mindmapViewer.load(json);", ["json": Self.map])
        let shown = try await call("return [topic('a').text.textContent, document.getElementById('error').style.display];") as? [String]
        XCTAssertEqual(shown, ["Pack", "none"])
    }

    // MARK: - The app's side

    func testWhereLinksLead() {
        func address(_ link: String) -> String? {
            guard case .other(let url)? = MindMapLink.target(of: link) else { return nil }
            return url.absoluteString
        }
        XCTAssertEqual(MindMapLink.target(of: "#root/a/b?viewMode=source"), .note("b"))
        XCTAssertEqual(MindMapLink.target(of: "root/a"), .note("a"))
        XCTAssertEqual(address("https://example.com/a"), "https://example.com/a")
        XCTAssertEqual(address(" example.com/a "), "https://example.com/a")
        XCTAssertEqual(address("example.com:8080"), "https://example.com:8080")
        XCTAssertEqual(address("mailto:a@example.com"), "mailto:a@example.com")
        XCTAssertNil(MindMapLink.target(of: ""))
        XCTAssertNil(MindMapLink.target(of: "/etc/hosts"))
        XCTAssertNil(MindMapLink.target(of: "nothing"))
    }

    func testOnlyIconsOfAPackAreClasses() {
        let styles = MindMapPageHost.iconStyles(for: ["bx bx-star", "🎯", "nosuchpack star", "bx", "bx ", "bx bx-star bx-spin"])
        XCTAssertEqual(styles.classes, ["bx bx-star"])
        XCTAssertTrue(styles.css.contains(".tn-icon.bx-star::before"))
        XCTAssertEqual(MindMapPageHost.iconStyles(for: ["🎯"]).css, "")
    }

    func testANewMapHasATitledRoot() throws {
        let root = try XCTUnwrap(Self.object(NoteType.emptyMindMapJSON)["nodeData"] as? [String: Any])
        XCTAssertEqual(root["topic"] as? String, String(localized: "New Mind Map"))
    }
}
