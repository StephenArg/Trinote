import XCTest
@testable import Trinote

/// `trilium://` links and the one rule for opening links.
final class TriliumAppLinkTests: XCTestCase {
    func testLinksToNotes() {
        XCTAssertEqual(TriliumAppLink("trilium://notes/abcd1234"), .note(noteId: "abcd1234", target: nil))
        XCTAssertEqual(TriliumAppLink("TRILIUM://notes/root/abcd/ef_9/"), .note(noteId: "ef_9", target: nil))
        XCTAssertEqual(
            TriliumAppLink("trilium://notes/abcd1234?block=a1:b2&heading=Two%20words+more&page=12"),
            .note(noteId: "abcd1234", target: NoteJumpTarget(block: "a1:b2", page: 12, heading: "Two words more"))
        )
        XCTAssertEqual(
            TriliumAppLink("trilium://notes/abcd1234?viewMode=attachments&attachmentId=att12345"),
            .note(noteId: "abcd1234", target: NoteJumpTarget(attachmentId: "att12345"))
        )
        // What isn't valid is left out; the note still opens.
        XCTAssertEqual(
            TriliumAppLink("trilium://notes/abcd1234?page=012&block=%3Cscript%3E&bookmark=a%00b&attachmentId=att12345&extra=1"),
            .note(noteId: "abcd1234", target: nil)
        )
        for bad in ["trilium://notes/", "trilium://notes/abc", "trilium://notes/ab%20cd", "trilium://delete/abcd1234", "trilium:abcd1234", "trinote://notes/abcd1234", "https://notes/abcd1234", ""] {
            XCTAssertNil(TriliumAppLink(bad), bad)
        }
    }

    func testLinksToSearchesAndDays() {
        XCTAssertEqual(TriliumAppLink("trilium://search?q=%23book%20soup"), .search("#book soup"))
        XCTAssertEqual(TriliumAppLink("trilium://search"), .search(""))
        XCTAssertNil(TriliumAppLink("trilium://search?q=" + String(repeating: "a", count: 1025)))
        XCTAssertNil(TriliumAppLink("trilium://search?q=a%0Ab"))
        XCTAssertEqual(TriliumAppLink("trilium://calendar/days/Today"), .today)
        XCTAssertEqual(TriliumAppLink("trilium://calendar/days/2026-02-28"), .day("2026-02-28"))
        XCTAssertNil(TriliumAppLink("trilium://calendar/days/2026-02-30"))
        XCTAssertNil(TriliumAppLink("trilium://calendar/2026-02-28"))
    }

    func testTheLinkCopiedForANote() {
        XCTAssertEqual(TriliumAppLink.link(toNote: "abcd1234"), "trilium://notes/abcd1234")
        XCTAssertNil(TriliumAppLink.link(toNote: "ol_1B2C3D4E"), "no id on the server yet")
    }

    func testWhichLinksOpen() throws {
        func route(_ text: String) throws -> ExternalLink.Route { ExternalLink.route(try XCTUnwrap(URL(string: text))) }
        for link in ["https://example.com", "HTTP://example.com", "mailto:a@b.c", "tel:123", "obsidian://open?vault=a", "zotero://select/x"] {
            XCTAssertEqual(try route(link), .open, link)
        }
        for link in ["things:///show?id=today", "shortcuts://run-shortcut?name=x"] {
            XCTAssertEqual(try route(link), .ask, link)
        }
        for link in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x", "smb://host/share", "trinote://widget/x", "about:blank", "relative/path", "trilium://delete/abcd1234"] {
            XCTAssertEqual(try route(link), .refuse, link)
        }
        XCTAssertEqual(try route("trilium://notes/abcd1234"), .inApp(.note(noteId: "abcd1234", target: nil)))
    }
}
