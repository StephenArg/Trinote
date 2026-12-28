import XCTest
@testable import Trinote

@MainActor
final class NoteExportTests: XCTestCase {
    private static func appInfo(_ version: String) -> AppInfoResponse {
        AppInfoResponse(appVersion: version, dbVersion: 249, syncVersion: 42, buildDate: "", buildRevision: "",
                        dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil)
    }

    private let v0109 = NoteExportTests.appInfo("0.109.0")

    private func formats(_ type: String, mime: String = "", children: [String] = [], id: String = "n", info: AppInfoResponse? = nil) -> [NoteExportFormat] {
        NoteExportFormat.formats(
            for: NoteItem(from: TestFixtures.noteResponse(id: id, type: type, mime: mime, childNoteIds: children)), serverInfo: info ?? v0109
        )
    }

    func testFormatsFollowTheNoteType() {
        XCTAssertEqual(formats("text"), [.html, .markdown, .docx])
        XCTAssertEqual(formats("text", info: Self.appInfo("0.107.0")), [.html, .markdown])
        XCTAssertEqual(formats("code", mime: "text/x-python"), [.original])
        XCTAssertEqual(formats("code", mime: "application/vnd.triliumnotes.handwriting+json"), [.pdf, .png, .svg, .original])
        XCTAssertEqual(formats("canvas"), [.png, .svg, .original])
        XCTAssertEqual(formats("spreadsheet"), [.xlsx, .original])
        XCTAssertEqual(formats("plugin"), [.original])
        XCTAssertEqual(formats("search", children: ["a"]), [])
        XCTAssertEqual(formats("book"), [])
        let subtree: [NoteExportFormat] = [.subtreeHTML, .subtreeMarkdown, .subtreeShare, .subtreeOPML]
        XCTAssertEqual(formats("book", children: ["a"]), subtree)
        XCTAssertEqual(formats("text", children: ["a"], id: "root"), subtree)
        XCTAssertEqual(formats("file", mime: "application/pdf", children: ["a"]), subtree + [.original])
    }

    func testFileNames() {
        XCTAssertEqual(ExportFolder.fileName(forTitle: "a/b: c", fileExtension: "zip"), "a b  c.zip")
        XCTAssertEqual(ExportFolder.fileName(forTitle: " ", fileExtension: "md"), "Note.md")
        XCTAssertEqual(ExportFolder.fileName(suggested: "../../etc/passwd", fallback: "x"), "etc passwd")
        XCTAssertEqual(ExportFolder.fileName(suggested: nil, fallback: "x.zip"), "x.zip")
        let long = ExportFolder.fileName(suggested: String(repeating: "a", count: 300) + ".opml", fallback: "x")
        XCTAssertTrue(long.hasSuffix(".opml"))
        XCTAssertEqual(long.count, 145)
    }

    func testTheServersFileNameIsRead() throws {
        func name(_ header: String) throws -> String? {
            let url = try XCTUnwrap(URL(string: "https://x.invalid"))
            return TriliumClient.fileName(ofDownload: try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Disposition": header]
            )))
        }
        XCTAssertEqual(try name(#"file; filename="caf%C3%A9.md"; filename*=UTF-8''caf%C3%A9.md"#), "café.md")
        XCTAssertEqual(try name(#"attachment; filename="plain name.zip""#), "plain name.zip")
        XCTAssertNil(try name("inline"))
    }
}
