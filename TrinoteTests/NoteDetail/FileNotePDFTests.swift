import XCTest
import PDFKit
import UIKit
import WebKit
@testable import Trinote

@MainActor
final class FileNotePDFTests: XCTestCase {
    private func makePDF(size: CGSize, pages: Int = 1, password: String? = nil) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        if let password {
            format.documentInfo = [
                kCGPDFContextUserPassword as String: password,
                kCGPDFContextOwnerPassword as String: password
            ]
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size), format: format)
        return renderer.pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
    }

    func testPDFMimeIsShownInline() {
        let data = makePDF(size: CGSize(width: 595, height: 842), pages: 3)
        let document = FileNoteView.inlinePDFDocument(mime: "application/pdf", data: data)
        XCTAssertEqual(document?.pageCount, 3)
    }

    func testPDFBytesUploadedAsOctetStreamAreShownInline() {
        let data = makePDF(size: CGSize(width: 595, height: 842))
        XCTAssertNotNil(FileNoteView.inlinePDFDocument(mime: "application/octet-stream", data: data))
    }

    func testNonPDFAndMissingBodiesAreNotShownInline() {
        XCTAssertNil(FileNoteView.inlinePDFDocument(mime: "application/pdf", data: nil))
        XCTAssertNil(FileNoteView.inlinePDFDocument(mime: "application/pdf", data: Data()))
        XCTAssertNil(FileNoteView.inlinePDFDocument(mime: "application/pdf", data: Data("not a pdf".utf8)))
        XCTAssertNil(FileNoteView.inlinePDFDocument(mime: "application/zip", data: Data("PK\u{3}\u{4}".utf8)))
    }

    func testLockedPDFFallsBackToQuickLook() {
        let data = makePDF(size: CGSize(width: 595, height: 842), password: "secret")
        XCTAssertEqual(PDFDocument(data: data)?.isLocked, true)
        XCTAssertNil(FileNoteView.inlinePDFDocument(mime: "application/pdf", data: data))
        guard case .quickLook = AttachmentPreviewItem.make(title: "locked.pdf", mime: "application/pdf", data: data)?.kind else {
            return XCTFail("Locked PDF should open in Quick Look")
        }
    }

    func testUnlockedPDFPreviewUsesPDFKit() {
        let data = makePDF(size: CGSize(width: 595, height: 842))
        guard case .pdf = AttachmentPreviewItem.make(title: "doc.pdf", mime: "application/pdf", data: data)?.kind else {
            return XCTFail("PDF should open in the PDFKit viewer")
        }
    }

    func testFirstPageAspectRatio() throws {
        let portrait = try XCTUnwrap(PDFDocument(data: makePDF(size: CGSize(width: 600, height: 800))))
        XCTAssertEqual(FileNoteView.firstPageAspectRatio(portrait), 0.75, accuracy: 0.001)

        let landscape = try XCTUnwrap(PDFDocument(data: makePDF(size: CGSize(width: 800, height: 600))))
        XCTAssertEqual(FileNoteView.firstPageAspectRatio(landscape), 800.0 / 600.0, accuracy: 0.001)

        landscape.page(at: 0)?.rotation = 90
        XCTAssertEqual(FileNoteView.firstPageAspectRatio(landscape), 0.75, accuracy: 0.001)
    }

    func testPDFHistoryAttachmentIsViewerState() {
        let history = AttachmentItem(attachmentId: "a1", ownerId: "n1", role: "file", mime: "application/json", title: "pdfHistory.json", position: 0, contentLength: 147)
        let userJSON = AttachmentItem(attachmentId: "a2", ownerId: "n1", role: "file", mime: "application/json", title: "data.json", position: 1, contentLength: 10)
        XCTAssertTrue(history.isPDFViewerState)
        XCTAssertFalse(userJSON.isPDFViewerState)
    }

    /// A link to a page of a PDF (`?page=`), or to a heading or an annotation on it, turns the inline pager.
    func testAPageRequestTurnsThePager() throws {
        let document = try XCTUnwrap(PDFDocument(data: makePDF(size: CGSize(width: 595, height: 842), pages: 4)))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        view.document = document
        XCTAssertEqual(view.currentPage.map(document.index(for:)), 0)

        PDFPagedView.show(pageAt: 2, in: view)
        XCTAssertEqual(view.currentPage.map(document.index(for:)), 2)

        PDFPagedView.show(pageAt: 9, in: view)
        XCTAssertEqual(view.currentPage.map(document.index(for:)), 2, "a page the document doesn't have changes nothing")
    }

    func testEachPageRequestIsItsOwn() {
        XCTAssertNotEqual(PDFPageRequest(index: 1), PDFPageRequest(index: 1))
    }

    // MARK: - Outline

    private func outlinedDocument() throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(data: makePDF(size: CGSize(width: 200, height: 300), pages: 3)))
        let root = PDFOutline()
        for (index, title) in ["Introduction", "Méthodes", "Results"].enumerated() {
            let entry = PDFOutline()
            entry.label = title
            entry.destination = PDFDestination(page: try XCTUnwrap(document.page(at: index)), at: .zero)
            root.insertChild(entry, at: index)
        }
        let nested = PDFOutline()
        nested.label = "Sampling"
        nested.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 1)), at: .zero)
        try XCTUnwrap(root.child(at: 1)).insertChild(nested, at: 0)
        document.outlineRoot = root
        return document
    }

    func testThePDFsOutlineIsListedWithDepthAndPage() throws {
        let entries = FileOutline.entries(of: try outlinedDocument())
        XCTAssertEqual(entries.map(\.title), ["Introduction", "Méthodes", "Sampling", "Results"])
        XCTAssertEqual(entries.map(\.level), [1, 1, 2, 1])
        XCTAssertEqual(entries.map(\.destination), [.page(1), .page(2), .page(2), .page(3)])
    }

    func testAPDFWithoutAnOutlineHasNoEntries() throws {
        let document = try XCTUnwrap(PDFDocument(data: makePDF(size: CGSize(width: 200, height: 300), pages: 2)))
        XCTAssertTrue(FileOutline.entries(of: document).isEmpty)
    }

    func testTheOutlineFilterIgnoresCaseAndAccents() throws {
        let entries = FileOutline.entries(of: try outlinedDocument())
        XCTAssertEqual(FileOutline.filtering(entries, by: "methodes").map(\.title), ["Méthodes"])
        XCTAssertEqual(FileOutline.filtering(entries, by: "  RES ").map(\.title), ["Results"])
        XCTAssertEqual(FileOutline.filtering(entries, by: "").count, 4)
        XCTAssertTrue(FileOutline.filtering(entries, by: "nothing here").isEmpty)
    }

    // MARK: - Word, OpenDocument and EPUB outlines (Trilium v0.108)

    func testADocumentsOutlineLeavesOutHeadingsNoLinkCanReach() throws {
        let json = #"{"status":"ready","blobId":"b1","headings":[{"id":"0g4rrql09r8vb1","title":"One","level":1,"params":{"heading":"0g4rrql09r8vb1"}},{"id":"aaaaaaaaaaaaaa","title":"Hidden","level":2,"isShown":false},{"id":"bbbbbbbbbbbbbb","title":"Two","level":2,"params":{"heading":"bbbbbbbbbbbbbb"}}]}"#
        let toc = try JSONDecoder().decode(FileTocResponse.self, from: Data(json.utf8))
        XCTAssertTrue(toc.isReady)
        let entries = FileOutline.entries(of: toc)
        XCTAssertEqual(entries.map(\.title), ["One", "Two"])
        XCTAssertEqual(entries.map(\.level), [1, 2])
        XCTAssertEqual(entries.map(\.destination), [.heading("0g4rrql09r8vb1"), .heading("bbbbbbbbbbbbbb")])
    }

    func testATableOfContentsNotReadYetAsksToBeBuilt() throws {
        func toc(_ json: String) throws -> FileTocResponse { try JSONDecoder().decode(FileTocResponse.self, from: Data(json.utf8)) }
        XCTAssertTrue(try toc(#"{"status":"missing"}"#).needsBuilding)
        XCTAssertTrue(try toc(#"{"status":"stale","blobId":"old","headings":[]}"#).needsBuilding)
        XCTAssertFalse(try toc(#"{"status":"ready","blobId":"b","headings":[]}"#).needsBuilding)
        XCTAssertFalse(try toc(#"{"status":"none"}"#).needsBuilding)
        XCTAssertFalse(try toc(#"{"status":"unreadable"}"#).isReady)
        XCTAssertTrue(FileOutline.entries(of: try toc(#"{"status":"none"}"#)).isEmpty)
    }

    func testOnlyWordOpenDocumentAndEPUBHaveAServerOutline() {
        XCTAssertTrue(OfficeMimeTypes.hasDocumentOutline("application/vnd.openxmlformats-officedocument.wordprocessingml.document"))
        XCTAssertTrue(OfficeMimeTypes.hasDocumentOutline("application/vnd.oasis.opendocument.text"))
        XCTAssertTrue(OfficeMimeTypes.hasDocumentOutline("application/epub+zip"))
        XCTAssertFalse(OfficeMimeTypes.hasDocumentOutline("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"))
        XCTAssertFalse(OfficeMimeTypes.hasDocumentOutline("application/pdf"))
        XCTAssertFalse(OfficeMimeTypes.hasDocumentOutline(nil))
    }

    /// The preview's headings carry the ids of the table of contents; one element can carry several.
    func testThePreviewGoesToTheMarkedHeadingOrBookmark() async throws {
        let body = """
        <h1 data-toc-heading="id0">One</h1><p style="height:1500px">filler</p>
        <h2 data-toc-heading="id1 id2">Two</h2><p style="height:900px">filler</p>
        <p><a data-toc-bookmark="Appendix" id="Appendix"></a>Appendix text</p>
        """
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            webView.loadHTMLString(OfficeHTMLPreviewView.wrapHTML(body, theme: HTMLThemeColors(lightText: "#000000", darkText: "#ffffff", lightLink: "#0000ff", darkLink: "#8888ff")), baseURL: nil)
        }
        func jump(_ heading: String, _ bookmark: String) async throws -> Any? {
            try await webView.evaluateJavaScript("\(OfficeJumpRequest.script)('\(heading)', '\(bookmark)', false)")
        }
        let secondResult = try await jump("id2", "")
        let second = try XCTUnwrap(secondResult as? Double)
        XCTAssertGreaterThan(second, 1500, "the second heading, found by one of its two ids")
        let flashed = try await webView.evaluateJavaScript("document.querySelector('h2').classList.contains('trinote-block-flash')") as? Bool
        XCTAssertEqual(flashed, true)
        let appendixResult = try await jump("", "Appendix")
        let appendix = try XCTUnwrap(appendixResult as? Double)
        XCTAssertGreaterThan(appendix, second)
        let missing = try await jump("nothing", "")
        XCTAssertTrue(missing == nil || missing is NSNull)
    }

    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }
}
