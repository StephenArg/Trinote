import SwiftUI
import WebKit
import XCTest
@testable import Trinote

@MainActor
final class PluginNotesTests: XCTestCase {
    /// `GET /api/plugins` as v0.109 answers it, with the manifests of Trilium's two example plugins.
    private let answer = """
    [{"manifest":{"id":"drawio","name":"Draw.io","version":"0.0.1","apiVersion":1,"noteTypes":[
        {"mime":"application/vnd.jgraph.mxfile","title":"Draw.io Diagram","icon":"bx-customize","readOnly":true}],
        "permissions":["downloads"]},"entryAttachmentId":"a1","scriptAttachmentIds":{}},
     {"manifest":{"id":"plain","name":"Plain","version":"1","apiVersion":1,"noteTypes":[{"mime":"text/x-plain"}]},"entryAttachmentId":"a2"},
     {"manifest":{"id":"none","name":"No Types","version":"1","apiVersion":1},"entryAttachmentId":"a3"}]
    """

    func testNamesAndIconsComeFromTheManifests() throws {
        let kinds = PluginNotes.kindsByMime(try JSONDecoder().decode([TriliumPlugin].self, from: Data(answer.utf8)))
        XCTAssertEqual(kinds["application/vnd.jgraph.mxfile"], .init(title: "Draw.io Diagram", iconClass: "bx bx-customize", pluginName: "Draw.io"))
        XCTAssertEqual(kinds["text/x-plain"], .init(title: "Plain", iconClass: "bx bx-extension", pluginName: "Plain"))
        XCTAssertEqual(kinds.count, 2)
    }

    func testAPluginNoteIsRecognisedByTheServersType() {
        let plugin = NoteItem(from: TestFixtures.noteResponse(id: "p", type: "plugin"))
        XCTAssertTrue(plugin.isPluginNote)
        XCTAssertEqual(plugin.type, .unsupported)
        XCTAssertFalse(NoteItem(from: TestFixtures.noteResponse(id: "t", type: "text")).isPluginNote)
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: plugin.serverTypeName, mime: plugin.mime), "plugin-export.svg")
    }

    /// A plugin's picture is another program's file: it is drawn, and no script in it runs.
    func testThePictureIsDrawnWithoutItsScripts() async throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="120" onload="document.title = 'ran'">
        <script>document.title = 'ran'</script><rect width="200" height="120" fill="red"/>
        <image href="x:" onerror="document.title = 'ran'"/></svg>
        """
        var height: CGFloat = 0
        let host = UIHostingController(rootView: CanvasSVGWebView(svgData: Data(svg.utf8), onHeightChanged: { height = $0 }))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where height == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(height, 120)
        func webView(in view: UIView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
        }
        let page = try XCTUnwrap(webView(in: host.view))
        try await Task.sleep(for: .milliseconds(300))
        let title = try await page.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "")
        let width = try await page.evaluateJavaScript("document.querySelector('rect').getBoundingClientRect().width") as? Double
        XCTAssertEqual(width, 200)
    }

    func testToolNamesReadAsWords() {
        XCTAssertEqual(AIToolNames.title(for: "snooze_reminder"), "Snooze reminder")
        XCTAssertEqual(AIToolNames.title(for: "tool_of_tomorrow"), "tool_of_tomorrow")
    }
}
