import SwiftUI
import WebKit
import XCTest
@testable import Trinote

@MainActor
final class AlwaysLightTests: XCTestCase {
    private func note(
        _ type: NoteType = .canvas, own: [(String, String)] = [], inherited: [(String, String)] = []
    ) -> NoteItem {
        func labels(_ pairs: [(String, String)]) -> [AttributeItem] {
            pairs.map {
                AttributeItem(attributeId: "a-\($0.0)", noteId: "n", type: .label, name: $0.0, value: $0.1, position: 0, isInheritable: false)
            }
        }
        var item = NoteItem(
            noteId: "n", title: "Note", type: type, mime: "", isProtected: false, dateCreated: "", dateModified: "",
            parentNoteIds: ["root"], childNoteIds: [], parentBranchIds: [], childBranchIds: [], attributes: labels(own)
        )
        item.inheritedAttributes = labels(inherited)
        return item
    }

    func testTheLabelTurnsItOn() {
        XCTAssertFalse(note().isAlwaysLight)
        XCTAssertTrue(note(own: [("alwaysLight", "")]).isAlwaysLight)
        XCTAssertTrue(note(.spreadsheet, own: [("alwaysLight", "true")]).isAlwaysLight)
        XCTAssertTrue(note(inherited: [("alwaysLight", "")]).isAlwaysLight)
    }

    func testFalseTurnsAnInheritedOneOff() {
        XCTAssertFalse(note(own: [("alwaysLight", "false")]).isAlwaysLight)
        XCTAssertFalse(note(own: [("alwaysLight", "false")], inherited: [("alwaysLight", "")]).isAlwaysLight)
    }

    func testOtherNoteTypesIgnoreIt() {
        XCTAssertFalse(note(.text, own: [("alwaysLight", "")]).isAlwaysLight)
    }

    private struct ProbeView: UIViewRepresentable {
        let web: WKWebView
        func makeUIView(context: Context) -> WKWebView { web }
        func updateUIView(_ view: WKWebView, context: Context) {}
    }

    private func styleSeen(alwaysLight: Bool) async throws -> (native: UIUserInterfaceStyle, page: String) {
        let web = WKWebView(frame: .zero)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: ProbeView(web: web).lightPaper(alwaysLight))
        window.isHidden = false
        defer { window.isHidden = true }
        web.loadHTMLString("<p>x</p>", baseURL: nil)
        for _ in 0..<100 where web.isLoading || web.superview == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let page = try await web.evaluateJavaScript("matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'")
        return (web.traitCollection.userInterfaceStyle, page as? String ?? "")
    }

    /// The canvas, the spreadsheet and the ink are UIKit views: the light appearance has to reach them and their pages.
    func testLightPaperReachesHostedViews() async throws {
        let dark = try await styleSeen(alwaysLight: false)
        XCTAssertEqual(dark.native, .dark)
        XCTAssertEqual(dark.page, "dark")
        let light = try await styleSeen(alwaysLight: true)
        XCTAssertEqual(light.native, .light)
        XCTAssertEqual(light.page, "light")
    }
}
