import PDFKit
import XCTest
@testable import Trinote

/// Scan Document: the PDF built from the scanner's pages.
final class ScannedPDFBuilderTests: XCTestCase {
    /// A white "page" with black words on it, as the scanner hands back.
    private func pageImage(_ text: String, size: CGSize = CGSize(width: 1_700, height: 2_200)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size.width / 14, weight: .semibold),
                .foregroundColor: UIColor.black,
            ]
            (text as NSString).draw(at: CGPoint(x: size.width * 0.08, y: size.height * 0.1), withAttributes: attributes)
        }
    }

    func testOnePagePerPictureWithItsShape() async throws {
        let data = try await ScannedPDFBuilder.makePDF(
            from: [pageImage("First"), pageImage("Second", size: CGSize(width: 2_000, height: 1_000))],
            recognizesText: false
        )
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 2)
        let portrait = try XCTUnwrap(document.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertEqual(portrait.width, ScannedPDFBuilder.pageWidth)
        XCTAssertEqual(portrait.height, 792, accuracy: 1)
        let landscape = try XCTUnwrap(document.page(at: 1)?.bounds(for: .mediaBox))
        XCTAssertEqual(landscape.height, ScannedPDFBuilder.pageWidth / 2, accuracy: 1)
    }

    func testRecognisedTextIsSearchable() async throws {
        let data = try await ScannedPDFBuilder.makePDF(from: [pageImage("Invoice 4821")])
        let document = try XCTUnwrap(PDFDocument(data: data))
        let text = document.string ?? ""
        try XCTSkipIf(text.isEmpty, "Vision recognised nothing on this simulator")
        XCTAssertTrue(text.contains("Invoice"), "found: \(text)")
        XCTAssertFalse(document.findString("4821", withOptions: .caseInsensitive).isEmpty)
    }

    func testLargePicturesAreScaledDown() async throws {
        let huge = pageImage("Big", size: CGSize(width: 4_000, height: 5_000))
        let data = try await ScannedPDFBuilder.makePDF(from: [huge], recognizesText: false)
        // A 4000×5000 picture at full size would be several MB; scaled to 2200 px it stays small.
        XCTAssertLessThan(data.count, 1_000_000)
    }

    func testNoPagesFails() async {
        do {
            _ = try await ScannedPDFBuilder.makePDF(from: [])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScannedPDFBuilder.BuildError, .noPages)
        }
    }

    func testDefaultTitleNamesTheScanAndItsTime() {
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        let title = DocumentScan.defaultTitle(at: date)
        XCTAssertTrue(title.contains(date.formatted(date: .abbreviated, time: .shortened)), title)
        XCTAssertEqual(
            OfficeMimeTypes.filename(fromTitle: title, mime: DocumentScan.mime).hasSuffix(".pdf"),
            true
        )
    }
}
