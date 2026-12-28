import SwiftUI
import WebKit
import XCTest
@testable import Trinote

/// The text editor's page must show the note it saves into. Switching open tabs goes from one note's editor straight to
/// another's, in the same place on the screen.
@MainActor
final class RichTextEditorIdentityTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        try await super.setUp()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.windowLevel = .statusBar
    }

    override func tearDown() async throws {
        window.isHidden = true
        window.rootViewController = nil
        window = nil
        try await super.tearDown()
    }

    private func editor(_ html: String, _ identity: NoteDetailViewModel.EditorIdentity) -> RichTextEditorView {
        RichTextEditorView(
            initialHTML: html,
            contentIdentity: identity,
            imageToInsert: .constant(nil),
            attachmentToInsert: .constant(nil)
        )
    }

    private func webView(in view: UIView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap { self.webView(in: $0) }.first
    }

    private func body(of host: UIViewController) async -> String? {
        let page = webView(in: host.view)
        return try? await page?.callAsyncJavaScript(
            "return window.editorBridge && window.editorBridge.getContent ? window.editorBridge.getContent() : null;",
            arguments: [:],
            contentWorld: .page
        ) as? String
    }

    private func assertShows(_ html: String, _ host: UIViewController, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(15)
        var shown: String?
        while Date() < deadline {
            shown = await body(of: host)
            if shown == html { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("shows \(shown ?? "nothing")", file: file, line: line)
    }

    func testTwoOpenedNotesNeverShareAnEditor() {
        let state = AppState()
        let first = NoteDetailViewModel(noteId: "sameNote", appState: state)
        let second = NoteDetailViewModel(noteId: "sameNote", appState: state)
        XCTAssertNotEqual(first.editorIdentity, second.editorIdentity)
        XCTAssertNotEqual(first.editorIdentity.opening, second.editorIdentity.opening)
    }

    func testAPageKeptForAnotherNoteShowsThatNote() async throws {
        let host = UIHostingController(rootView: editor("<p>first note</p>", .init()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await assertShows("<p>first note</p>", host)

        host.rootView = editor("<p>second note</p>", .init())
        try await assertShows("<p>second note</p>", host)
    }

    func testRedrawingTheScreenLeavesTheTextAlone() async throws {
        let identity = NoteDetailViewModel.EditorIdentity()
        let host = UIHostingController(rootView: editor("<p>note</p>", identity))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await assertShows("<p>note</p>", host)
        _ = try await webView(in: host.view)?.callAsyncJavaScript(
            "editor.commands.insertContentAt(1, 'typed ');", arguments: [:], contentWorld: .page
        )

        host.rootView = editor("<p>note</p>", identity)
        try await Task.sleep(for: .milliseconds(400))
        try await assertShows("<p>typed note</p>", host)
    }
}
