import PDFKit
import XCTest
@testable import Trinote

@MainActor
final class InkExportTests: XCTestCase {
    private static func content(layout: String = "pages", paper: String = "grid", extra: String = "") -> String {
        ##"""
        {"version":3,"layout":"\##(layout)","paper":"\##(paper)","objects":[
        {"id":"s1","c":"#e64d4d","w":3,"p":[1000,1000,128,1000,500,0,1000,-500,0]},
        {"o":"text","id":"t1","x":100,"y":300,"w":300,"r":10,"html":"<p>a &lt; b <strong>bold</strong></p><script>alert(1)</script>"}\##(extra)
        ]}
        """##
    }

    private func export(_ content: String, assets: InkAssetStore = InkAssetStore()) -> InkExport {
        InkExport(document: InkDocument(content: content), assets: assets)
    }

    private struct Node { let name: String; let attributes: [String: String] }

    private final class Reader: NSObject, XMLParserDelegate {
        var nodes: [Node] = []
        var text = ""
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            nodes.append(Node(name: name, attributes: attributes))
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    }

    private func read(_ svg: String, file: StaticString = #filePath, line: UInt = #line) -> Reader {
        let reader = Reader()
        let parser = XMLParser(data: Data(svg.utf8))
        parser.delegate = reader
        XCTAssertTrue(parser.parse(), "not well-formed: \(String(describing: parser.parserError))", file: file, line: line)
        return reader
    }

    func testTheFixtureHoldsWhatTheTestsNeed() {
        let document = InkDocument(content: Self.content())
        XCTAssertEqual(document.strokes.count, 1)
        XCTAssertEqual(document.entries.count, 2)
    }

    func testOnlyUsedSheetsArePages() {
        XCTAssertEqual(export(Self.content()).pages, [InkPageLayout().sheetRect(0)])
        // Ink on the third sheet brings the empty second along.
        let far = ##",{"id":"s2","c":"#4d99e6","w":3,"p":[1000,25000,128,1000,500,0,1000,-500,0]}"##
        XCTAssertEqual(export(Self.content(extra: far)).pages.count, 3)
        XCTAssertEqual(export(##"{"version":2,"layout":"infinite","paper":"grid","objects":[]}"##).pages, [])
        XCTAssertNil(export(##"{"version":2,"layout":"infinite","paper":"grid","objects":[]}"##).svg())
    }

    func testPDFHasAPagePerSheetInItsSize() throws {
        let data = try XCTUnwrap(export(Self.content()).pdf(title: "Ideas"))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 1)
        let size = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, InkFormat.pageWidth * 0.75, accuracy: 1)
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Ideas")
        XCTAssertTrue(pdf.string?.contains("bold") == true, "text stays text")
    }

    func testPNGIsTwiceTheSizeOnWhite() throws {
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(export(Self.content()).png())))
        XCTAssertEqual(image.size.width * image.scale, (InkFormat.pageWidth * 2).rounded(.up), accuracy: 1)
    }

    func testSVGIsWellFormedAndHoldsNoneOfTheNotesHTML() throws {
        for (layout, paper) in [("pages", "grid"), ("pages", "ruled"), ("infinite", "isometric_grid"), ("infinite", "dots"), ("pages", "blank")] {
            let svg = try XCTUnwrap(export(Self.content(layout: layout, paper: paper)).svg())
            let reader = read(svg)
            XCTAssertTrue(reader.text.contains("a < b "), reader.text)
            XCTAssertFalse(reader.nodes.contains { $0.name == "script" })
            let ink = reader.nodes.filter { $0.name == "path" && $0.attributes["fill"] == "#e64d4d" }
            XCTAssertEqual(ink.count, 1, "\(layout) \(paper)")
            XCTAssertEqual(reader.nodes.first { $0.name == "foreignObject" }?.attributes["transform"]?.hasPrefix("rotate(10 "), true)
        }
    }

    func testAPictureIsKeptOnceAndCropped() throws {
        let assets = InkAssetStore()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { $0.fill(CGRect(x: 0, y: 0, width: 20, height: 10)) }
        assets.setImage(try XCTUnwrap(picture.cgImage), attachmentId: "att1")
        func image(_ id: String, _ rest: String) -> String {
            ##",{"o":"image","id":"\##(id)","x":10,"y":400,"w":200,"h":100,"url":"api/attachments/att1/image/a.png"\##(rest)}"##
        }
        let content = Self.content(extra: image("i1", "") + image("i2", ##","c":[0.25,0,0.5,1]"##))
        XCTAssertEqual(InkDocument(content: content).images.count, 2)
        let reader = read(try XCTUnwrap(export(content, assets: assets).svg()))
        XCTAssertEqual(reader.nodes.filter { $0.name == "image" }.count, 1)
        XCTAssertEqual(reader.nodes.filter { $0.name == "use" }.count, 2)
    }

    func testEachPageOfAPDFIsInTheFile() throws {
        let pdf = try TestPDF.make(pages: 2, colors: [.red, .blue])
        let model = InkEditorModel(document: InkDocument(content: ##"{"version":2,"paper":"blank","objects":[]}"##), assets: InkAssetStore())
        model.assets.setPDF(pdf, attachmentId: "pdf1")
        model.addPDF(attachmentId: "pdf1", pageSizes: HandwritingEditorView.sheetSizes(of: pdf))
        let export = InkExport(document: model.document, assets: model.assets)

        let images = read(try XCTUnwrap(export.svg())).nodes.filter { $0.name == "image" }
        XCTAssertEqual(images.map { $0.attributes["height"] }, ["2400", "2400"], "at their largest")
        XCTAssertEqual(Set(images.compactMap { $0.attributes["xlink:href"] }).count, 2, "each page its own")

        let file = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(export.pdf(title: "Note"))))
        XCTAssertEqual(file.pageCount, 2)
        XCTAssertNotNil(export.png())
    }

    func testNumbersAreShort() {
        XCTAssertEqual([0, 1.5, -0.05, 12.345, 100, -3.999].map { InkExport.number($0) }, ["0", "1.5", "-0.05", "12.35", "100", "-4"])
    }
}

@MainActor
final class HandwritingOptionsTests: XCTestCase {
    func testColorsAreReadAsTriliumReadsThem() {
        XCTAssertNil(HandwritingOptions.colors(from: ""))
        XCTAssertNil(HandwritingOptions.colors(from: "{}"))
        XCTAssertNil(HandwritingOptions.colors(from: ##"["red", 5]"##))
        XCTAssertEqual(HandwritingOptions.colors(from: "[]"), [])
        XCTAssertEqual(HandwritingOptions.colors(from: ##"["#ABCDEF", "#abcdef", "#12345", "#000000"]"##), ["#abcdef", "#000000"])
        XCTAssertEqual(HandwritingOptions(values: [:]).palette, HandwritingOptions.defaultColors)
        let options = HandwritingOptions(colors: ["#abcdef"], isLeftHanded: true)
        XCTAssertEqual(options.optionValues, ["handwritingColors": ##"["#abcdef"]"##, "handwritingHand": "left"])
        XCTAssertEqual(HandwritingOptions(values: options.optionValues), options)
        XCTAssertEqual(HandwritingOptions().optionValues["handwritingColors"], "")
    }

    func testInkSettingsAreRememberedOnTheDevice() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ink-settings-tests"))
        defer { defaults.removePersistentDomain(forName: "ink-settings-tests") }
        XCTAssertEqual(InkToolSettings.saved(defaults: defaults), InkToolSettings())
        var settings = InkToolSettings()
        settings.penColor = "#4d99e6"
        settings.highlighterSize = 8
        settings.penSize = 90
        settings.save(defaults: defaults)
        let read = InkToolSettings.saved(defaults: defaults)
        XCTAssertEqual(read.penColor, "#4d99e6")
        XCTAssertEqual(read.highlighterSize, 8)
        XCTAssertEqual(read.penSize, 3, "a size no control offers")
    }

    func testPastedTextBecomesASelectedTextBox() {
        let model = InkEditorModel(document: InkDocument(content: ##"{"version":2,"paper":"ruled","objects":[]}"##), assets: InkAssetStore())
        model.pasteText("  \n")
        XCTAssertFalse(model.hasChanges)
        model.pasteText("one\ntwo <b>")
        guard case .text(let box) = model.soleBox else { return XCTFail("nothing selected") }
        XCTAssertEqual(HandwritingText.plainText(fromHTML: box.html), "one\ntwo <b>")
        XCTAssertEqual(model.tool, .select)
    }
}
