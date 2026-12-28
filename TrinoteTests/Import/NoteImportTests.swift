import XCTest
@testable import Trinote

final class NoteImportTests: XCTestCase {
    private func server(_ version: String) -> AppInfoResponse {
        AppInfoResponse(
            appVersion: version, dbVersion: nil, syncVersion: nil, buildDate: nil, buildRevision: nil,
            dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil
        )
    }

    func testDefaultsAreTriliums() {
        let fields = NoteImportOptions().formFields(taskId: "t1", isLast: true, fileExtension: "md")
        XCTAssertEqual(fields.map { "\($0.name)=\($0.value)" }, [
            "taskId=t1", "last=true", "safeImport=true", "shrinkImages=true", "textImportedAsText=true", "codeImportedAsCode=true",
            "spreadsheetImportedAsSpreadsheet=true", "drawingImportedAsHandwriting=true", "explodeArchives=true",
            "replaceUnderscoresWithSpaces=true",
        ])
    }

    func testOnlyAZipIsSentToAnotherAppsImporter() {
        var options = NoteImportOptions()
        options.archiveSource = .notion
        func format(_ fileExtension: String) -> String? {
            options.formFields(taskId: "t", isLast: false, fileExtension: fileExtension).first { $0.name == "format" }?.value
        }
        XCTAssertEqual(format("ZIP"), "notion")
        XCTAssertNil(format("md"))
        options.archiveSource = .any
        XCTAssertEqual(format("zip"), "auto")
        options.archiveSource = .keep
        options.unpacksArchives = false
        XCTAssertNil(format("zip"), "a format would unpack it all the same")
    }

    func testWhatASharedFileCanBecome() {
        let new = server("0.109.0"), old = server("0.107.0")
        XCTAssertEqual(NoteImportFileKind.of(fileName: "Notes.OPML", serverInfo: old), .notes)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.sdocx", serverInfo: new), .notes)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.sdocx", serverInfo: server("0.108.1")), .other)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.xopp", serverInfo: old), .other)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.zip", serverInfo: new), .convertible)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.py", serverInfo: new), .convertible)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "a.pdf", serverInfo: new), .other)
        XCTAssertEqual(NoteImportFileKind.of(fileName: "zip", serverInfo: new), .other)
    }

    func testTheFormHoldsTheFieldsAndTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("in")
        try Data("line\r\n\u{0}end".utf8).write(to: file)
        let form = try MultipartFormFile.write(
            fields: [("taskId", "t1"), ("last", "true")], file: file, fileName: "É \"x\"\r\n.md", mime: "text/markdown", to: folder
        )
        let boundary = try XCTUnwrap(form.contentType.components(separatedBy: "boundary=").last)
        let expected = [
            "--\(boundary)", "Content-Disposition: form-data; name=\"taskId\"", "", "t1",
            "--\(boundary)", "Content-Disposition: form-data; name=\"last\"", "", "true",
            "--\(boundary)", "Content-Disposition: form-data; name=\"upload\"; filename=\"É _x_.md\"", "Content-Type: text/markdown", "",
            "line", "\u{0}end", "--\(boundary)--", "",
        ].joined(separator: "\r\n")
        XCTAssertEqual(String(decoding: try Data(contentsOf: form.url), as: UTF8.self), expected)
    }

    func testTheServersReasonIsShownWithoutItsWrapping() {
        func reason(_ body: String) -> String? { TriliumClient.importRefusal(from: Data(body.utf8)) }
        XCTAssertEqual(reason("Import failed with following error: 'It isn't a ZIP'. More details might be in the logs."), "It isn't a ZIP")
        XCTAssertEqual(reason(#"{"message":"Note 'x' not found"}"#), "Note 'x' not found")
        XCTAssertEqual(reason("Error during OPML import"), "Error during OPML import")
        XCTAssertNil(reason("<html>Bad</html>"))
        XCTAssertNil(reason(""))
    }

    func testSharedFilesKeepAnExtension() {
        func name(_ filename: String?, uti: String?, mime: String? = nil) -> String {
            SharedImportImporter.fileName(for: SharedImportPayload(
                filename: filename, mimeType: mime, uti: uti, kind: .file, text: nil, hasBinaryData: true
            ))
        }
        XCTAssertEqual(name("Export", uti: "public.zip-archive"), "Export.zip")
        XCTAssertEqual(name("Export.opml", uti: "public.data"), "Export.opml")
        XCTAssertEqual(name("Export", uti: "public.data"), "Export")
        XCTAssertEqual(name(nil, uti: nil, mime: "text/html"), "shared-file.html")

        let url = URL(fileURLWithPath: "/tmp/Meeting notes.sdocx")
        XCTAssertEqual(SharedImportTitle.fileName(suggested: "Meeting notes", loadedFrom: url), "Meeting notes.sdocx")
        XCTAssertEqual(SharedImportTitle.fileName(suggested: "Version 1.2", loadedFrom: url), "Version 1.2.sdocx")
        XCTAssertEqual(SharedImportTitle.fileName(suggested: "a.SDOCX", loadedFrom: url), "a.SDOCX")
        XCTAssertEqual(SharedImportTitle.fileName(suggested: "photo.png", loadedFrom: URL(fileURLWithPath: "/tmp/photo.jpeg")), "photo.png")
        XCTAssertEqual(SharedImportTitle.fileName(suggested: nil, loadedFrom: url), "Meeting notes.sdocx")
    }
}
