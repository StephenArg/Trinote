import WebKit
import XCTest
@testable import Trinote

/// The real canvas page with the bundled Excalidraw: what a Trilium canvas holds besides its shapes comes back out.
@MainActor
final class CanvasEditorPageTests: XCTestCase {
    private final class Recorder: NSObject, WKScriptMessageHandler {
        var ready = false
        var changes = 0
        var needed: [[String]] = []
        var notes: [[String]] = []
        var links: [String] = []
        var libraries: [[CanvasLibrary.Item]] = []
        var looks: [CanvasLook] = []
        var browses = 0

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "canvasReady": ready = true
            case "sceneChanged": changes += 1
            case "canvasFilesNeeded": needed.append(message.body as? [String] ?? [])
            case "canvasLibraryChanged": libraries.append((message.body as? [Any] ?? []).compactMap(CanvasLibrary.Item.init(message:)))
            case "canvasLook": looks.append(CanvasLook(message: message.body) ?? CanvasLook(background: "?"))
            case "canvasBrowseLibraries": browses += 1
            case "canvasOpenLink": links.append(message.body as? String ?? "")
            case "canvasNotesNeeded": notes.append(message.body as? [String] ?? [])
            default: break
            }
        }
    }

    private var recorder = Recorder()
    private var web: WKWebView!

    override func setUp() async throws {
        try await super.setUp()
        recorder = Recorder()
        let controller = WKUserContentController()
        for name in ["canvasReady", "sceneChanged", "canvasFilesNeeded", "canvasNotesNeeded", "canvasOpenLink", "canvasLibraryChanged", "canvasBrowseLibraries", "canvasLook", "canvasLog"] { controller.add(recorder, name: name) }
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "canvas-editor", withExtension: "html"))
        web.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        try await wait("the canvas page never got ready", seconds: 30) { self.recorder.ready }
    }

    override func tearDown() async throws {
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web = nil
        try await super.tearDown()
    }

    private func wait(_ message: String, seconds: Double = 10, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return XCTFail(message) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
    }

    private func save() async throws -> (scene: [String: Any], svg: String) {
        let result = try await call("return await canvasBridge.getSceneData();")
        let dict = try XCTUnwrap(result as? [String: Any])
        let json = try XCTUnwrap(dict["json"] as? String)
        let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return (scene, dict["svg"] as? String ?? "")
    }

    private static func element(_ id: String, type: String, extra: String = "") -> String {
        ##"{"id":"\##(id)","type":"\##(type)","x":0,"y":0,"width":80,"height":60,"angle":0,"strokeColor":"#1e1e1e","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":2,"strokeStyle":"solid","roughness":0,"opacity":100,"groupIds":[],"frameId":null,"index":"a0","roundness":null,"seed":1,"version":3,"versionNonce":1,"isDeleted":false,"boundElements":null,"updated":1,"link":null,"locked":false\##(extra)}"##
    }

    private static let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    func testBackgroundGridAndUnknownPartsStay() async throws {
        let scene = ##"{"type":"excalidraw","version":2,"source":"x","elements":[\##(Self.element("r", type: "rectangle"))],"files":{},"appState":{"viewBackgroundColor":"#ffc9c9","gridModeEnabled":true}}"##
        _ = try await call("canvasBridge.loadScene(json);", ["json": scene])
        let saved = try await save()
        let appState = try XCTUnwrap(saved.scene["appState"] as? [String: Any])
        XCTAssertEqual(appState["viewBackgroundColor"] as? String, "#ffc9c9")
        XCTAssertEqual(appState["gridModeEnabled"] as? Bool, true)
        XCTAssertEqual(saved.scene["source"] as? String, "x")
        XCTAssertFalse(saved.svg.isEmpty)
        XCTAssertFalse(saved.svg.contains("#ffc9c9"), "the saved picture is see-through, as Trilium's")
        XCTAssertEqual(recorder.changes, 0, "loading isn't an edit")
        XCTAssertEqual(recorder.needed, [])
    }

    func testACanvasWithoutABackgroundIsSeeThrough() async throws {
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[],"files":{},"appState":{}}"#])
        let saved = try await save()
        let appState = try XCTUnwrap(saved.scene["appState"] as? [String: Any])
        XCTAssertEqual(appState["viewBackgroundColor"] as? String, "transparent")
        XCTAssertEqual(appState["gridModeEnabled"] as? Bool, false)
    }

    func testAttachedPicturesAreAskedForAndStayAttachments() async throws {
        let image = { (id: String) in Self.element(id, type: "image", extra: #","fileId":"\#(id)","status":"saved","scale":[1,1],"crop":null"#) }
        let inline = #"{"inline":{"id":"inline","mimeType":"image/png","created":1,"dataURL":"data:image/png;base64,\#(Self.pixel)"}}"#
        let scene = #"{"elements":[\#(image("inline")),\#(image("attached"))],"files":\#(inline),"appState":{}}"#
        XCTAssertEqual(CanvasSceneFiles.missingFileIds(inScene: scene), ["attached"])

        _ = try await call("canvasBridge.loadScene(json);", ["json": scene])
        try await wait("the page never asked for its picture") { !self.recorder.needed.isEmpty }
        XCTAssertEqual(recorder.needed, [["attached"]])

        let picture = CanvasSceneFiles.Picture(fileId: "attached", mime: "image/png", data: try XCTUnwrap(Data(base64Encoded: Self.pixel)))
        _ = try await call("canvasBridge.addFiles(files);", ["files": [picture.excalidrawFile]])
        let saved = try await save()
        XCTAssertEqual((saved.scene["files"] as? [String: Any])?.keys.sorted(), ["inline"], "the attached picture isn't stored a second time")
        XCTAssertEqual((saved.scene["elements"] as? [[String: Any]])?.compactMap { $0["fileId"] as? String }, ["inline", "attached"])
        XCTAssertFalse(saved.svg.isEmpty)
    }

    func testAMissingPictureKeepsTheEarlierPreview() async throws {
        let scene = #"{"elements":[\#(Self.element("gone", type: "image", extra: #","fileId":"gone","status":"saved","scale":[1,1],"crop":null"#))],"files":{},"appState":{}}"#
        _ = try await call("canvasBridge.loadScene(json); canvasBridge.addFiles([]);", ["json": scene])
        let saved = try await save()
        XCTAssertEqual(saved.svg, "")
        XCTAssertEqual((saved.scene["elements"] as? [[String: Any]])?.first?["fileId"] as? String, "gone")
    }

    func testChangingTheBackgroundCountsAsAnEdit() async throws {
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[],"files":{},"appState":{}}"#])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(recorder.changes, 0)
        _ = try await call("canvasBridge.setLook({ viewBackgroundColor: '#a5d8ff' });")
        try await wait("the new background wasn't reported") { self.recorder.changes > 0 }
        let saved = try await save()
        XCTAssertEqual((saved.scene["appState"] as? [String: Any])?["viewBackgroundColor"] as? String, "#a5d8ff")
    }

    func testPicturesJoinTheSceneForDrawing() throws {
        let picture = CanvasSceneFiles.Picture(fileId: "a", mime: "image/png", data: Data([1, 2]))
        let json = CanvasSceneFiles.adding([picture], toScene: #"{"elements":[{"fileId":"a"}],"files":[{"id":"b"}]}"#)
        let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((scene["files"] as? [String: Any])?.keys.sorted(), ["a", "b"])
        XCTAssertEqual(CanvasSceneFiles.missingFileIds(inScene: json), [])
    }

    func testOnlyAPictureNamedAfterTheFileIsUsed() {
        func item(_ title: String, role: String = "image") -> AttachmentItem {
            AttachmentItem(attachmentId: "id-" + title, ownerId: "n", role: role, mime: "image/png", title: title, position: 0, contentLength: 1)
        }
        let items = [item("canvas-export.svg"), item("f1", role: "file"), item("f2")]
        XCTAssertNil(CanvasSceneFiles.attachment(forFileId: "canvas-export.svg", in: items))
        XCTAssertNil(CanvasSceneFiles.attachment(forFileId: "f1", in: items))
        XCTAssertEqual(CanvasSceneFiles.attachment(forFileId: "f2", in: items)?.attachmentId, "id-f2")
    }

    private func elements(_ scene: [String: Any]) -> [[String: Any]] { scene["elements"] as? [[String: Any]] ?? [] }

    /// A note on the canvas is asked for by its id, drawn once the app answers, and saved as it was, known or not.
    func testANoteOnTheCanvasIsShownAndKept() async throws {
        let embed = Self.element("e", type: "embeddable").replacingOccurrences(of: #""link":null"#, with: #""link":"root/parent/abcdefghijkl""#)
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[\#(embed)],"files":{},"appState":{}}"#])
        try await wait("the page never asked for the note") { !self.recorder.notes.isEmpty }
        XCTAssertEqual(recorder.notes, [["abcdefghijkl"]])

        let card = CanvasNoteCard(noteId: "abcdefghijkl", title: "A <b>note</b>", iconClass: "bx bx-note", page: CanvasNoteCard.page(kind: "text", html: "<p>Hello</p>"))
        _ = try await call("canvasNoteCards.show(cards, '');", ["cards": [card.javaScriptValue]])
        let title = try await call("return document.querySelector('.canvas-note-card__title').textContent;")
        XCTAssertEqual(title as? String, "A <b>note</b>", "a title is text")
        let sandbox = try await call("return document.querySelector('.canvas-note-card iframe').getAttribute('sandbox');")
        XCTAssertEqual(sandbox as? String, "", "a note's HTML can't run anything")

        let saved = elements(try await save().scene)
        XCTAssertEqual(saved.first?["link"] as? String, "root/parent/abcdefghijkl")
        XCTAssertEqual(saved.first?["type"] as? String, "embeddable")
        XCTAssertEqual(recorder.changes, 0, "showing a note isn't an edit")
    }

    func testInsertingNotes() async throws {
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[],"files":{},"appState":{}}"#])
        _ = try await call("await canvasBridge.insertNote('noteA', null);")
        let picture = CanvasNotePicture(mime: "image/png", data: try XCTUnwrap(Data(base64Encoded: Self.pixel)))
        _ = try await call("await canvasBridge.insertNote('noteB', picture);", ["picture": picture.javaScriptValue])
        // The picture is selected now, so this links it to another note.
        _ = try await call("canvasBridge.linkNote('noteC', 'C');")
        let saved = try await save()
        let all = elements(saved.scene)
        XCTAssertEqual(all.map { $0["type"] as? String }, ["embeddable", "image"])
        XCTAssertEqual(all.map { $0["link"] as? String }, ["root/noteA", "root/noteC"])
        XCTAssertEqual(all.first?["width"] as? Double, 480)
        XCTAssertEqual(all.first?["height"] as? Double, 320)
        let fileId = try XCTUnwrap(all.last?["fileId"] as? String)
        XCTAssertTrue(fileId.hasSuffix(".png"))
        XCTAssertNotNil((saved.scene["files"] as? [String: Any])?[fileId], "the picture's data is in the note")
        XCTAssertGreaterThan(recorder.changes, 0)
    }

    func testLinkingWithNothingSelectedAddsTheTitle() async throws {
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[],"files":{},"appState":{}}"#])
        _ = try await call("canvasBridge.linkNote('noteA', 'My note');")
        let all = elements(try await save().scene)
        XCTAssertEqual(all.first?["type"] as? String, "text")
        XCTAssertEqual(all.first?["text"] as? String, "My note")
        XCTAssertEqual(all.first?["link"] as? String, "root/noteA")
    }

    /// The exported picture in the reading view: a tap inside a linked shape opens its link, a note has a card.
    func testLinksInTheExportedPictureOpen() async throws {
        let embed = Self.element("e", type: "embeddable").replacingOccurrences(of: #""link":null"#, with: #""link":"root/noteA""#)
        let shape = Self.element("r", type: "rectangle")
            .replacingOccurrences(of: #""link":null"#, with: #""link":"https://example.com""#).replacingOccurrences(of: #""x":0"#, with: #""x":200"#)
        _ = try await call("canvasBridge.loadScene(json);", ["json": #"{"elements":[\#(embed),\#(shape)],"files":{},"appState":{}}"#])
        let svg = try await save().svg
        let cards = try await call("""
            const page = document.createElement("div");
            page.id = "reading";
            page.style.cssText = "position:fixed;inset:0;z-index:9999;background:#fff";
            page.innerHTML = svg;
            document.body.append(page);
            const picture = page.querySelector("svg");
            picture.style.width = "100%"; picture.style.height = "auto";
            canvasNoteCards.decorate(picture);
            return Array.from(page.querySelectorAll(".canvas-note-card")).map(card => card.dataset.noteId);
            """, ["svg": svg])
        XCTAssertEqual(cards as? [String], ["noteA"])
        let badges = try await call("return document.querySelectorAll('#reading .canvas-link-badge').length;")
        XCTAssertEqual(badges as? Int, 1)
        _ = try await call("""
            const tap = (el) => {
              const r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
              document.elementFromPoint(x, y).dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, clientX: x, clientY: y }));
            };
            tap(document.querySelector("#reading .canvas-note-card"));
            tap(document.querySelector('#reading a[href="https://example.com"]'));
            """)
        try await wait("no link opened") { self.recorder.links.count == 2 }
        XCTAssertEqual(recorder.links, ["root/noteA", "https://example.com"])
    }

    /// The note's own library is no change; what is added to it is reported whole, titled as Trilium titles it.
    func testTheLibrary() async throws {
        let item = #"{"id":"item1","status":"unpublished","created":1,"elements":[\#(Self.element("s", type: "rectangle"))]}"#
        _ = try await call("canvasBridge.loadScene(json); await canvasBridge.setLibrary([item, 'broken']);", ["json": #"{"elements":[],"files":{},"appState":{}}"#, "item": item])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(recorder.libraries, [])

        let file = #"{"type":"excalidrawlib","version":2,"libraryItems":[{"id":"item2","name":"Star","status":"published","created":2,"elements":[\#(Self.element("t", type: "ellipse"))]}]}"#
        _ = try await call("await canvasBridge.addLibrary(file);", ["file": file])
        try await wait("the library's change wasn't reported") { !self.recorder.libraries.isEmpty }
        XCTAssertEqual(Set(recorder.libraries.last?.map(\.title) ?? []), ["item1undefined", "item2Star"])
        let json = try XCTUnwrap(recorder.libraries.last?.first { $0.title == "item2Star" }?.json)
        XCTAssertEqual(CanvasLibrary.Saved(attachmentId: "a", content: Data(json.utf8))?.title, "item2Star")
        XCTAssertEqual(recorder.changes, 0, "the library isn't part of the drawing")

        try await Task.sleep(for: .milliseconds(300))
        let hasLink = try await call("""
            const link = document.querySelector('a[href^="https://libraries.excalidraw.com"]');
            if (link) link.click();
            return !!link;
            """)
        XCTAssertEqual(hasLink as? Bool, true)
        try await wait("the link to the public libraries wasn't caught") { self.recorder.browses == 1 }
        do {
            _ = try await call("await canvasBridge.addLibrary('no library');")
            XCTFail("a file that isn't a library is refused")
        } catch {}
    }

    func testToolsAndBackground() async throws {
        _ = try await call("canvasBridge.loadScene(json);", ["json": ##"{"elements":[],"files":{},"appState":{"viewBackgroundColor":"#f5faff"}}"##])
        try await wait("the look wasn't reported") { !self.recorder.looks.isEmpty }
        XCTAssertEqual(recorder.looks.last, CanvasLook(background: "#f5faff"))
        _ = try await call("canvasBridge.setLook({ viewBackgroundColor: 'transparent', gridModeEnabled: true });")
        try await wait("the new look wasn't reported") { self.recorder.looks.last == CanvasLook(showsGrid: true) }
        XCTAssertEqual(recorder.changes, 1)

        _ = try await call("canvasBridge.run('search');")
        let search = try await call("await new Promise(r => setTimeout(r, 300)); return !!document.querySelector('.layer-ui__search');")
        XCTAssertEqual(search as? Bool, true)
        _ = try await call("canvasBridge.run('mermaid');")
        let mermaid = try await call("await new Promise(r => setTimeout(r, 600)); return !!document.querySelector('.ttd-dialog');")
        XCTAssertEqual(mermaid as? Bool, true)
    }

    func testCanvasLinks() {
        XCTAssertEqual(CanvasLink("root/abc"), .note("abc"))
        XCTAssertEqual(CanvasLink("#root/x/y/abc?viewMode=source"), .note("abc"))
        XCTAssertEqual(CanvasLink("https://example.com/root/abc"), .other(URL(string: "https://example.com/root/abc")!))
        XCTAssertNil(CanvasLink("root/"))
        XCTAssertNil(CanvasLink("rootcause"))
    }
}
