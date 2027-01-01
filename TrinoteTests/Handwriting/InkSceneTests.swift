import UIKit
import PDFKit
import XCTest
@testable import Trinote

/// Drawing a handwriting note and writing on it.
@MainActor
final class InkSceneTests: XCTestCase {
    private func document(_ objects: String, paper: String = "ruled", layout: String = "pages") -> InkDocument {
        InkDocument(content: ##"{"version":2,"paper":"\##(paper)","layout":"\##(layout)","objects":[\##(objects)]}"##)
    }

    private static let line = ##"{"id":"a","w":4,"p":[1000,1000,128,1000,0,0,1000,0,0,1000,0,0]}"##

    private func pixel(_ image: UIImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.translateBy(x: -CGFloat(x), y: -(image.size.height - CGFloat(y) - 1))
        context.draw(image.cgImage!, in: CGRect(origin: .zero, size: image.size))
        return (data[0], data[1], data[2], data[3])
    }

    // MARK: What is shown

    func testAPagedNoteShowsItsSheetsWithTheDeskAround() {
        let scene = InkScene(document: document(Self.line), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        XCTAssertEqual(scene.pageCount, 2, "the page written on and an empty one after it")
        let world = scene.worldRect()
        XCTAssertEqual(world, CGRect(x: -24, y: -24, width: 794 + 48, height: 1123 * 2 + 24 + 48))
        XCTAssertEqual(scene.shapes.count, 1)
    }

    func testACanvasWithoutBoundsShowsItsContentWithRoomAround() {
        let scene = InkScene(document: document(Self.line, layout: "infinite"), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        let content = try? XCTUnwrap(scene.contentBounds)
        XCTAssertEqual(content, CGRect(x: 96, y: 96, width: 308, height: 8), "the stroke's points grown by its size")
        XCTAssertEqual(scene.worldRect(canvasMargin: 100), CGRect(x: -4, y: -4, width: 508, height: 208))
        let empty = InkScene(document: document("", layout: "infinite"), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        XCTAssertNil(empty.contentBounds)
        XCTAssertGreaterThan(empty.worldRect().width, 700, "an empty canvas still has somewhere to write")
    }

    func testThePiecesOfACutHighlighterAreOneShape() {
        let pieces = ##"{"id":"h","t":"h","c":"#e5e64d","w":20,"s":1,"g":"h","p":[0,0,128,500,0,0]},{"id":"h-1","t":"h","c":"#e5e64d","w":20,"s":1,"g":"h","p":[900,0,128,500,0,0]},{"id":"p","w":3,"g":"h","p":[0,500,128,500,0,0]}"##
        let scene = InkScene(document: document(pieces), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        XCTAssertEqual(scene.shapes.count, 2, "the two highlighter pieces together, and the pen stroke, which a group doesn't join")
        XCTAssertTrue(scene.shapes[0].isHighlighter)
        XCTAssertTrue(scene.shapes[0].path.contains(CGPoint(x: 25, y: 0), using: .winding))
        XCTAssertTrue(scene.shapes[0].path.contains(CGPoint(x: 115, y: 0), using: .winding))
    }

    func testInkIsDrawnOnThePaperInTheThemesColours() throws {
        let scene = InkScene(document: document(Self.line, paper: "blank"), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        let image = try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 500, height: 200), scale: 1))
        let ink = pixel(image, x: 250, y: 100)
        XCTAssertLessThan(ink.r, 40, "the theme's ink on a light paper is black")
        let paper = pixel(image, x: 250, y: 50)
        XCTAssertGreaterThan(paper.r, 240)

        let dark = InkScene(document: document(Self.line, paper: "blank"), assets: InkAssetStore(), appearance: InkAppearance(isDark: true))
        let darkImage = try XCTUnwrap(dark.image(of: CGRect(x: 0, y: 0, width: 500, height: 200), scale: 1))
        XCTAssertGreaterThan(pixel(darkImage, x: 250, y: 100).r, 180, "and light on a dark one")
        XCTAssertLessThan(pixel(darkImage, x: 250, y: 50).r, 60)
    }

    func testRuledPaperHasRulesUnderItsHeaderOnly() throws {
        let scene = InkScene(document: document(""), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        let image = try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1))
        // The first rule is 106.67 down, the next 32 further.
        XCTAssertLessThan(pixel(image, x: 100, y: 107).r, 250)
        XCTAssertLessThan(pixel(image, x: 100, y: 139).r, 250)
        XCTAssertEqual(pixel(image, x: 100, y: 60).r, 255, "nothing in the header")
        XCTAssertEqual(pixel(image, x: 100, y: 120).r, 255, "nor between two rules")
    }

    func testIsometricPaperIsNotDrawnAsRules() throws {
        func rows(_ paper: String) throws -> Int {
            let scene = InkScene(document: document("", paper: paper), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
            let image = try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 200, height: 300), scale: 1))
            // Rows marked in all three columns: a level rule marks every column at the same height.
            return (120..<280).filter { y in [41, 87, 133].allSatisfy { pixel(image, x: $0, y: y).r < 250 } }.count
        }
        XCTAssertGreaterThan(try rows("ruled"), 2)
        XCTAssertLessThan(try rows("isometric_grid"), try rows("ruled"))
        XCTAssertEqual(try rows("isometric_dots"), 0)
    }

    func testATurnedAndCroppedPictureIsDrawnAsTriliumShowsIt() throws {
        // Four quarters: red, green over blue, white.
        let quarters = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            for (color, x, y) in [(UIColor.red, 0, 0), (.green, 20, 0), (.blue, 0, 20), (.white, 20, 20)] {
                color.setFill()
                context.fill(CGRect(x: x, y: y, width: 20, height: 20))
            }
        }
        let assets = InkAssetStore()
        assets.setImage(try XCTUnwrap(quarters.cgImage), attachmentId: "att1")
        func shown(_ fields: String, version: Int) throws -> UIImage {
            let picture = ##"{"o":"image","id":"i1","at":1,"url":"api/attachments/att1/image/a.png","x":100,"y":100,"w":100,"h":100\##(fields)}"##
            let note = InkDocument(content: ##"{"version":\##(version),"paper":"blank","layout":"pages","objects":[\##(picture)]}"##)
            let scene = InkScene(document: note, assets: assets, appearance: InkAppearance(isDark: false))
            return try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 300, height: 300), scale: 1))
        }
        func name(_ image: UIImage, _ x: Int, _ y: Int) -> String {
            let color = pixel(image, x: x, y: y)
            switch (color.r > 128, color.g > 128, color.b > 128) {
            case (true, false, false): return "red"
            case (false, true, false): return "green"
            case (false, false, true): return "blue"
            default: return "white"
            }
        }
        let upright = try shown("", version: 2)
        XCTAssertEqual([name(upright, 125, 125), name(upright, 175, 125), name(upright, 125, 175)], ["red", "green", "blue"])
        // A quarter turn clockwise: the bottom left comes to the top left.
        let turned = try shown(##","r":90"##, version: 3)
        XCTAssertEqual([name(turned, 125, 125), name(turned, 175, 125), name(turned, 175, 175)], ["blue", "red", "green"])
        // The right half of the picture only, over its whole box.
        let cropped = try shown(##","c":[0.5,0,0.5,1]"##, version: 4)
        XCTAssertEqual([name(cropped, 110, 125), name(cropped, 190, 125), name(cropped, 125, 175)], ["green", "green", "white"])
    }

    func testAHighlighterLeavesTheInkUnderItReadable() throws {
        let marker = ##"{"id":"h","t":"h","c":"#e5e64d","w":40,"s":1,"p":[1000,1000,128,1000,0,0,1000,0,0,1000,0,0]}"##
        for isDark in [false, true] {
            let scene = InkScene(document: document(Self.line + "," + marker, paper: "blank"), assets: InkAssetStore(), appearance: InkAppearance(isDark: isDark))
            let image = try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 500, height: 200), scale: 1))
            let ink = pixel(image, x: 250, y: 100), marked = pixel(image, x: 250, y: 112), paper = pixel(image, x: 250, y: 160)
            XCTAssertNotEqual([marked.r, marked.g, marked.b], [paper.r, paper.g, paper.b], "the marker shows")
            if isDark {
                XCTAssertGreaterThan(ink.r, 180, "light ink stays light")
            } else {
                XCTAssertLessThan(ink.r, 60, "dark ink stays dark")
            }
        }
    }

    // MARK: The saved picture

    func testThePictureOfAPagedNoteIsItsFirstSheetWithoutThePaper() throws {
        let scene = InkScene(document: document(Self.line, paper: "grid"), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        let svg = scene.thumbnailSVG()
        XCTAssertTrue(svg.hasPrefix(##"<svg xmlns="http://www.w3.org/2000/svg" width="600" height="849" viewBox="0 0 600 849"><style>@media (prefers-color-scheme: dark) { .handwriting-themed { filter: invert(93%) hue-rotate(180deg); } }</style><image class="handwriting-themed" href="data:image/png;base64,"##), String(svg.prefix(300)))
        XCTAssertEqual(svg.components(separatedBy: "<image ").count - 1, 1, "ink alone is one layer")
        XCTAssertTrue(svg.hasSuffix(##"" width="600" height="849"/></svg>"##))
        let base64 = try XCTUnwrap(svg.components(separatedBy: "base64,").last?.components(separatedBy: "\"").first)
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: base64))))
        // 600 / 794 of the note: the line from (100, 100) to (400, 100) lies around y = 76.
        XCTAssertGreaterThan(pixel(image, x: 150, y: 76).a, 200, "the ink")
        XCTAssertEqual(pixel(image, x: 150, y: 30).a, 0, "no paper: the picture is see-through where nothing is written")
    }

    /// The layers of a saved picture, from the bottom up: whether each is darkened in a dark theme, and its pixels.
    private func layers(of svg: String) throws -> [(themed: Bool, image: UIImage)] {
        try svg.components(separatedBy: "<image ").dropFirst().map { tag in
            let base64 = try XCTUnwrap(tag.components(separatedBy: "base64,").last?.components(separatedBy: "\"").first)
            let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: base64))))
            return (tag.hasPrefix(##"class="handwriting-themed" "##), image)
        }
    }

    func testPicturesKeepTheirColorsInTheSavedPictureWhileTheInkIsDarkened() throws {
        let red = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let assets = InkAssetStore()
        assets.setImage(try XCTUnwrap(red.cgImage), attachmentId: "att1")
        let picture = ##"{"o":"image","id":"i1","at":1795889134672,"url":"api/attachments/att1/image/a.png","x":0,"y":0,"w":300,"h":200}"##
        // Drawn in a dark theme on purpose: the saved picture is the same in either.
        let scene = InkScene(document: document(picture + "," + Self.line), assets: assets, appearance: InkAppearance(isDark: true))
        let svg = scene.thumbnailSVG()
        XCTAssertTrue(svg.contains(##"<style>@media (prefers-color-scheme: dark) { .handwriting-themed { filter: invert(93%) hue-rotate(180deg); } }</style><image href="data:image/png;base64,"##))

        let layers = try layers(of: svg)
        XCTAssertEqual(layers.map(\.themed), [false, true], "the pictures under the ink, and only the ink darkened")
        let pictures = layers[0].image
        let ink = layers[1].image
        XCTAssertEqual(pictures.size, ink.size)
        // 600 / 794 of the note: the picture covers up to (227, 151), the line lies around y = 76 from x = 76.
        let inPicture = pixel(pictures, x: 40, y: 120)
        XCTAssertGreaterThan(inPicture.r, 240, "the picture in its own colors")
        XCTAssertLessThan(inPicture.g, 15)
        XCTAssertEqual(pixel(pictures, x: 400, y: 120).a, 0, "nothing beside the picture")
        XCTAssertGreaterThan(pixel(ink, x: 150, y: 76).a, 200, "the ink on its own layer")
        XCTAssertEqual(pixel(ink, x: 40, y: 120).a, 0, "with no picture in it")
    }

    func testAPDFPageAndTheInkOnItShareOneDarkenedLayer() throws {
        let model = InkEditorModel(document: InkDocument(content: ##"{"version":2,"paper":"ruled","objects":[]}"##), assets: InkAssetStore())
        model.visibleWorldRect = { CGRect(x: 0, y: 0, width: 794, height: 600) }
        model.addPDF(attachmentId: "pdf1", pageSizes: [CGSize(width: 816, height: 1056)])
        model.assets.setPDF(try TestPDF.make(pages: 1), attachmentId: "pdf1")
        model.addStroke(points: [100, 100, 0.5, 200, 100, 0.5, 300, 100, 0.5], hasRealPressure: false)

        let scene = InkScene(document: model.document, assets: model.assets, appearance: InkAppearance(isDark: false))
        let layers = try layers(of: scene.thumbnailSVG())
        XCTAssertEqual(layers.map(\.themed), [true], "the page is paper, darkened with the ink on it")
        // The page is narrower than its sheet, so it lies in the middle: from x = 41 in the picture.
        XCTAssertGreaterThan(pixel(layers[0].image, x: 80, y: 40).r, 240, "the page's red corner")
        XCTAssertLessThan(pixel(layers[0].image, x: 80, y: 40).g, 15)
    }

    // MARK: PDF pages

    /// A note with the pages of `pdf` on its sheets, one each.
    private func scene(of pdf: PDFDocument, isDark: Bool = false) -> InkScene {
        let model = InkEditorModel(document: InkDocument(content: ##"{"version":2,"paper":"blank","objects":[]}"##), assets: InkAssetStore())
        model.assets.setPDF(pdf, attachmentId: "pdf1")
        model.addPDF(attachmentId: "pdf1", pageSizes: HandwritingEditorView.sheetSizes(of: pdf))
        return InkScene(document: model.document, assets: model.assets, appearance: InkAppearance(isDark: isDark))
    }

    func testAPDFPageIsDrawnUprightAndDarkInADarkTheme() throws {
        let pdf = try TestPDF.make(pages: 1)
        let sheet = scene(of: pdf).pages.sheetRect(0)
        XCTAssertEqual(sheet.size, CGSize(width: 400, height: 600))
        let light = try XCTUnwrap(scene(of: pdf).image(of: sheet, scale: 1))
        XCTAssertGreaterThan(pixel(light, x: 40, y: 40).r, 240, "red in the top left corner")
        XCTAssertLessThan(pixel(light, x: 40, y: 40).g, 15)
        XCTAssertGreaterThan(pixel(light, x: 240, y: 40).g, 240, "white beside it")
        XCTAssertGreaterThan(pixel(light, x: 40, y: 360).g, 240, "and below it")

        let dark = try XCTUnwrap(scene(of: pdf, isDark: true).image(of: sheet, scale: 1))
        XCTAssertLessThan(pixel(dark, x: 240, y: 40).g, 40, "white paper goes dark")
        XCTAssertGreaterThan(pixel(dark, x: 40, y: 40).r, pixel(dark, x: 40, y: 40).g, "red stays reddish")
    }

    func testATurnedPDFPageAndOneWithAnOffsetBoxAreDrawnInPlace() throws {
        let changed = try TestPDF.make(pages: 2)
        try XCTUnwrap(changed.page(at: 0)).rotation = 90
        // The page without the 60 points at its left and the 90 at its bottom.
        try XCTUnwrap(changed.page(at: 1)).setBounds(CGRect(x: 60, y: 90, width: 240, height: 360), for: .mediaBox)
        let scene = scene(of: try XCTUnwrap(PDFDocument(data: try XCTUnwrap(changed.dataRepresentation()))))
        XCTAssertEqual(scene.pages.sheetRect(0).size, CGSize(width: 600, height: 400))
        XCTAssertEqual(scene.pages.sheetRect(1).size, CGSize(width: 320, height: 480))

        let turned = try XCTUnwrap(scene.image(of: scene.pages.sheetRect(0), scale: 1))
        XCTAssertLessThan(pixel(turned, x: 560, y: 40).g, 15, "the top left corner is at the top right")
        XCTAssertGreaterThan(pixel(turned, x: 40, y: 40).g, 240)
        XCTAssertGreaterThan(pixel(turned, x: 560, y: 360).g, 240)

        let cropped = try XCTUnwrap(scene.image(of: scene.pages.sheetRect(1), scale: 1))
        XCTAssertLessThan(pixel(cropped, x: 20, y: 20).g, 15, "40 of the 100 points of red are left")
        XCTAssertGreaterThan(pixel(cropped, x: 80, y: 20).g, 240)
        XCTAssertLessThan(pixel(cropped, x: 20, y: 120).g, 15)
        XCTAssertGreaterThan(pixel(cropped, x: 20, y: 150).g, 240)
    }

    func testALongPDFIsDrawnPageByPageWithinItsRoom() throws {
        let scene = scene(of: try TestPDF.make(pages: 200))
        let pages = scene.pdfPages.compactMap(\.page)
        XCTAssertEqual(pages.count, 200)
        func kept(_ page: InkPDFPage) -> [CGImage] { InkPDFPage.pixelSteps.compactMap { page.kept(isDark: false, step: $0) } }
        XCTAssertEqual(pages.flatMap(kept).count, 0, "a scene draws no page")

        _ = scene.image(of: scene.pages.sheetRect(3), scale: 0.5)
        XCTAssertEqual(pages.map { kept($0).count }.reduce(0, +), 1, "only the page in view")
        XCTAssertEqual(kept(pages[3]).first?.height, 600, "no larger than it is shown")

        for page in pages.prefix(30) { XCTAssertEqual(page.image(isDark: false)?.height, 2400) }
        let bytes = pages.flatMap(kept).map { $0.bytesPerRow * $0.height }.reduce(0, +)
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertLessThanOrEqual(bytes, InkPDFPage.maxKeptBytes)
    }

    func testAPageIsDrawnAgainOnlyWhenItIsShownMuchLarger() {
        XCTAssertEqual([10, 600, 780, 781, 1560, 1561, 9000, .infinity].map(InkPDFPage.pixelStep(for:)), [600, 600, 600, 1200, 1200, 2400, 2400, 2400])
    }

    func testANotesPDFIsFetchedOnce() async throws {
        let data = try XCTUnwrap(TestPDF.make(pages: 3).dataRepresentation())
        let document = InkDocument(content: ##"{"version":2,"paper":"blank","layout":"pages","pdfs":["api/attachments/pdf1/open"],"sheets":[[400,600,0,0],[400,600,0,1],[400,600,0,7]],"objects":[]}"##)
        XCTAssertEqual(document.sheets.compactMap(\.pdf).count, 3)
        let assets = InkAssetStore()
        var fetched: [String] = []
        for expected in [true, false] {
            let changed = await HandwritingAssetLoader.load(for: document, into: assets, imageData: { _ in nil }, fileData: { fetched.append($0); return data })
            XCTAssertEqual(changed, expected)
        }
        XCTAssertEqual(fetched, ["pdf1"])
        let scene = InkScene(document: document, assets: assets, appearance: InkAppearance(isDark: false))
        XCTAssertEqual(scene.pdfPages.count, 2, "the PDF has no eighth page")
    }

    func testAnEmptyCanvasHasAnEmptyPicture() {
        let scene = InkScene(document: document("", layout: "infinite"), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
        XCTAssertEqual(scene.thumbnailSVG(), ##"<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0"></svg>"##)
        XCTAssertTrue(HandwritingNoteView.isEmptyPicture(Data(scene.thumbnailSVG().utf8)))
    }

    // MARK: Text boxes

    func testFormulasInTextBoxesReadAsText() {
        let html = ##"<p>Height <span class="math-tex">\(VO = \text{8 cm}\)</span> and <span class="math-tex">\(a \cdot b \leq 2\)</span>.</p>"##
        XCTAssertEqual(InkAssetStore.readableFormulas(in: html), "<p>Height <i>VO = 8 cm</i> and <i>a · b ≤ 2</i>.</p>")
        XCTAssertEqual(InkAssetStore.readableFormulas(in: "<p>plain</p>"), "<p>plain</p>")
        let text = InkAssetStore.attributedText(html: html, fontSize: 12, color: InkAppearance(isDark: false).text)
        XCTAssertEqual(text.string, "Height VO = 8 cm and a · b ≤ 2.")
    }

    // MARK: Writing

    func testWritingErasingAndUndoing() throws {
        let model = InkEditorModel(document: document(Self.line), assets: InkAssetStore())
        var redraws = 0
        model.onChange = { _ in redraws += 1 }
        XCTAssertFalse(model.hasChanges)

        model.tool = .highlighter
        model.addStroke(points: [10, 300, 0.5, 60, 300, 0.5, 110, 300, 0.5], hasRealPressure: false)
        model.tool = .pen
        model.ink.penColor = "#e64d4d"
        model.ink.penSize = 6
        model.addStroke(points: [10, 400, 0.2, 60, 400, 0.9], hasRealPressure: true)
        XCTAssertEqual(model.document.strokes.count, 3)
        XCTAssertTrue(model.hasChanges)
        XCTAssertTrue(model.canUndo)

        let written = model.document.strokes
        XCTAssertTrue(written[1].isHighlighter)
        XCTAssertEqual(written[1].size, 20, "the highlighter draws five times as wide")
        XCTAssertEqual(written[1].color, "#e5e64d")
        XCTAssertTrue(written[1].simulatePressure, "a finger's stroke gets its width from its speed")
        XCTAssertEqual(written[2].color, "#e64d4d")
        XCTAssertEqual(written[2].size, 6)
        XCTAssertFalse(written[2].simulatePressure)
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(##""t":"h","c":"#e5e64d","w":20,"s":1,"p":[100,3000,128,500,0,0,500,0,0]"##), saved)
        XCTAssertTrue(saved.contains(##""c":"#e64d4d","w":6,"p":[100,4000,51,500,0,179]"##), saved)
        XCTAssertTrue(saved.contains(Self.line), "what was there is written back as it was")

        // One drag of the eraser across the first two strokes is one step to undo.
        model.beginErasing()
        model.erase(from: CGPoint(x: 200, y: 90), to: CGPoint(x: 200, y: 110), radius: 8)
        model.erase(from: CGPoint(x: 50, y: 290), to: CGPoint(x: 50, y: 310), radius: 8)
        model.endErasing()
        XCTAssertEqual(model.document.strokes.map(\.color), ["#e64d4d"])

        model.undo()
        XCTAssertEqual(model.document.strokes.map(\.id), written.map(\.id), "back where they were, in their order")
        XCTAssertEqual(model.document.serialized(), saved)
        model.undo()
        XCTAssertEqual(model.document.strokes.count, 2)
        model.redo()
        XCTAssertEqual(model.document.serialized(), saved, "redone as it was first written")
        model.redo()
        XCTAssertEqual(model.document.strokes.map(\.color), ["#e64d4d"])
        XCTAssertFalse(model.canRedo)
        XCTAssertGreaterThan(redraws, 5)
    }

    func testANewPageAppearsWhenTheLastOneIsWrittenOn() {
        let model = InkEditorModel(document: document(""), assets: InkAssetStore())
        XCTAssertEqual(model.document.pageCount, 1)
        model.addStroke(points: [100, 100, 0.5, 200, 100, 0.5], hasRealPressure: false)
        XCTAssertEqual(model.document.pageCount, 2)
        model.addStroke(points: [100, 1300, 0.5, 200, 1300, 0.5], hasRealPressure: false)
        XCTAssertEqual(model.document.pageCount, 3)
        XCTAssertGreaterThan(model.scene(appearance: InkAppearance(isDark: false)).worldRect().height, 3 * 1123)
    }

    // MARK: Pictures

    func testAnSVGPictureIsDrawnIntoAnImage() async throws {
        let svg = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="#ff0000"/></svg>"##.utf8)
        XCTAssertTrue(InkSVGRasterizer.looksLikeSVG(svg))
        XCTAssertFalse(InkSVGRasterizer.looksLikeSVG(Data([0x89, 0x50, 0x4E, 0x47])))
        let rasterized = await InkSVGRasterizer.rasterize(svg, maxSide: 2048)
        let image = try XCTUnwrap(rasterized)
        XCTAssertEqual(Double(image.width) / Double(image.height), 2, accuracy: 0.05)
        let middle = pixel(UIImage(cgImage: image), x: image.width / 2, y: image.height / 2)
        XCTAssertGreaterThan(middle.r, 200)
        XCTAssertLessThan(middle.g, 60)
    }

    func testPicturesAreDarkenedAsTriliumDoes() throws {
        let white = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let dark = try XCTUnwrap(InkAssetStore.darkened(try XCTUnwrap(white.cgImage)))
        let pixel = pixel(UIImage(cgImage: dark), x: 1, y: 1)
        // White inverted by 93 % is 7 % grey (about 18 of 255); turning the hue leaves a grey as it is.
        XCTAssertEqual(Int(pixel.r), 18, accuracy: 3)
        XCTAssertEqual(Int(pixel.g), 18, accuracy: 3)
        XCTAssertEqual(Int(pixel.b), 18, accuracy: 3)
    }
}

/// PDFs for tests: pages of 300 by 450 points, white with 100 points of red in the top left corner.
enum TestPDF {
    static func make(pages: Int, colors: [UIColor] = [.red]) throws -> PDFDocument {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 450)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                colors[index % colors.count].setFill()
                context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            }
        }
        return try XCTUnwrap(PDFDocument(data: data))
    }
}
