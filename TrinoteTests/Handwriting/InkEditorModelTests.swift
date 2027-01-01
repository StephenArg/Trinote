import PDFKit
import XCTest
@testable import Trinote

/// The handwriting editor's tools and options, by the rules of Trilium v0.108's handwriting editor.
@MainActor
final class InkEditorModelTests: XCTestCase {
    private static let empty = #"{"version":2,"paper":"ruled","objects":[]}"#

    /// What the editor keeps on the device: a test starts without it, and it is put back afterwards.
    private static let settings = ["handwritingEraserMode", "handwritingPressureSensitivity", "handwritingInkSettings"]
    private var savedSettings: [String: Any] = [:]

    override func setUp() async throws {
        try await super.setUp()
        for key in Self.settings {
            savedSettings[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in Self.settings { UserDefaults.standard.set(savedSettings[key], forKey: key) }
        try await super.tearDown()
    }

    private func model(_ content: String = InkEditorModelTests.empty) -> InkEditorModel {
        let model = InkEditorModel(document: InkDocument(content: content), assets: InkAssetStore())
        model.visibleWorldRect = { CGRect(x: 0, y: 0, width: 794, height: 600) }
        return model
    }

    /// A finger's stroke along `positions`, at a pressure of 0.5.
    private func stroke(_ positions: [(Double, Double)]) -> [Double] {
        positions.flatMap { [$0.0, $0.1, 0.5] }
    }

    private func horizontal(y: Double, from: Double = 100, to: Double = 300) -> [Double] {
        stroke(stride(from: from, through: to, by: 10).map { ($0, y) })
    }

    // MARK: Shapes

    func testAStraightStrokeIsALineAndACurveIsNot() {
        let wobbly = stroke([(10, 10), (60, 14), (110, 7), (160, 12), (210, 10)])
        XCTAssertEqual(InkGeometry.recognizeLine(wobbly, minLength: 20), InkGeometry.Line(fromX: 10, fromY: 10, toX: 210, toY: 10))
        XCTAssertNil(InkGeometry.recognizeLine(stroke([(0, 0), (50, 40), (100, 50), (150, 40), (200, 0)]), minLength: 20))
        XCTAssertNil(InkGeometry.recognizeLine(stroke([(0, 0), (5, 0), (10, 0)]), minLength: 20), "shorter than the shortest line")
    }

    func testAStrokeAroundABoxBecomesARectangle() throws {
        let corners: [(Double, Double)] = [(10, 20), (210, 20), (210, 120), (10, 120)]
        var points: [Double] = []
        for (index, from) in corners.enumerated() {
            let to = corners[(index + 1) % corners.count]
            let steps = Int((hypot(to.0 - from.0, to.1 - from.1) / 10).rounded(.up))
            for step in 0..<steps {
                points += [from.0 + (to.0 - from.0) * Double(step) / Double(steps), from.1 + (to.1 - from.1) * Double(step) / Double(steps), 0.5]
            }
        }
        points += [points[0], points[1], 0.5]
        let rectangle = try XCTUnwrap(InkGeometry.recognizeRectangle(points, minSize: 20))
        let rounded = rectangle.map { [$0[0].rounded(), $0[1].rounded()] }.sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
        XCTAssertEqual(rounded, [[10, 20], [10, 120], [210, 20], [210, 120]])
        let shape = try XCTUnwrap(InkGeometry.shapeToPoints(points, minSize: 20, pressure: 0.4))
        XCTAssertTrue(stride(from: 2, to: shape.count, by: 3).allSatisfy { shape[$0] == 0.4 }, "one width throughout")
    }

    func testAShapeHasOneWidthFromItsMeanPressure() throws {
        let model = model()
        model.addStroke(points: InkGeometry.lineToPoints(InkGeometry.Line(fromX: 0, fromY: 0, toX: 100, toY: 0), pressure: 0.7), hasRealPressure: false, isShape: true)
        let written = try XCTUnwrap(model.document.strokes.last)
        XCTAssertFalse(written.simulatePressure, "a shape's width isn't worked out from its speed")
    }

    // MARK: Eraser

    func testThePartialEraserCutsAStrokeInTwo() throws {
        let model = model()
        model.eraserMode = .partial
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        let original = try XCTUnwrap(model.document.strokes.first)

        model.beginErasing()
        model.erase(from: CGPoint(x: 200, y: 80), to: CGPoint(x: 200, y: 120), radius: 6)
        model.endErasing()

        let pieces = model.document.strokes
        XCTAssertEqual(pieces.count, 2)
        XCTAssertFalse(pieces.contains { $0.id == original.id }, "each piece is a new stroke")
        XCTAssertTrue(pieces[0].bounds.maxX < 200 && pieces[1].bounds.minX > 200, "\(pieces.map(\.bounds))")
        XCTAssertEqual(Set(pieces.map(\.size)), [original.size])

        model.undo()
        XCTAssertEqual(model.document.strokes.map(\.id), [original.id])
    }

    func testTheStrokeEraserTakesWholeStrokes() {
        let model = model()
        model.eraserMode = .stroke
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        model.addStroke(points: horizontal(y: 200), hasRealPressure: false)
        model.beginErasing()
        model.erase(from: CGPoint(x: 150, y: 90), to: CGPoint(x: 150, y: 110), radius: 6)
        model.endErasing()
        XCTAssertEqual(model.document.strokes.count, 1)
        XCTAssertEqual(model.document.strokes.first?.bounds.minY ?? 0, 200, accuracy: 5)
    }

    // MARK: Selection

    func testATapSelectsAStrokeAndALassoSelectsWhatItCircles() {
        let model = model()
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        model.addStroke(points: horizontal(y: 300), hasRealPressure: false)
        let ids = model.document.strokes.map(\.id)
        model.tool = .select

        model.select(at: CGPoint(x: 150, y: 102), radius: 6)
        XCTAssertEqual(model.selection, .objects([ids[0]]))

        model.select(at: CGPoint(x: 600, y: 500), radius: 6)
        XCTAssertEqual(model.selection, .none, "a tap on nothing selects nothing")

        let lasso: [Double] = [50, 250, 350, 250, 350, 350, 50, 350]
        model.select(inLasso: lasso)
        XCTAssertEqual(model.selection, .objects([ids[1]]))

        model.selectAll()
        XCTAssertEqual(model.selection, .objects(Set(ids)))
    }

    func testTappingAgainSelectsThePictureUnderTheWriting() throws {
        let model = model()
        model.addImage(url: InkDocument.imageURL(attachmentId: "att1", filename: "a.png"), attachmentId: "att1", naturalSize: CGSize(width: 400, height: 300))
        let image = try XCTUnwrap(model.document.images.first)
        let y = Double(image.rect.midY)
        model.addStroke(points: horizontal(y: y, from: Double(image.rect.minX) + 20, to: Double(image.rect.minX) + 200), hasRealPressure: false)
        let stroke = try XCTUnwrap(model.document.strokes.first)
        model.tool = .select
        let onWriting = CGPoint(x: image.rect.minX + 100, y: image.rect.midY)

        model.select(at: onWriting, radius: 6)
        XCTAssertEqual(model.selection, .objects([stroke.id]), "the writing is on top")
        model.select(at: onWriting, radius: 6)
        XCTAssertEqual(model.selection, .objects([image.id]), "a second tap reaches the picture under it")
        XCTAssertNotNil(model.selectedImage)
        model.select(at: onWriting, radius: 6)
        XCTAssertEqual(model.selection, .objects([stroke.id]), "and a third comes back round")

        model.select(at: CGPoint(x: image.rect.maxX - 10, y: image.rect.maxY - 10), radius: 6)
        XCTAssertEqual(model.selection, .objects([image.id]), "a tap away from the writing takes the picture at once")
    }

    func testMovingResizingAndRestylingTheSelection() throws {
        let model = model()
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        model.tool = .select
        model.selectAll()
        let before = try XCTUnwrap(model.selectionBounds)

        model.transformSelection(.move(50, 20))
        let moved = try XCTUnwrap(model.selectionBounds)
        XCTAssertEqual(moved.minX, before.minX + 50, accuracy: 0.2)
        XCTAssertEqual(moved.minY, before.minY + 20, accuracy: 0.2)

        let resize = InkGeometry.resizeTransform(moved, corner: .bottomRight, to: CGPoint(x: moved.maxX + moved.width, y: moved.maxY + moved.height))
        model.transformSelection(resize)
        let resized = try XCTUnwrap(model.selectionBounds)
        XCTAssertGreaterThan(resized.width, moved.width * 1.5)

        model.restyleSelection(color: .some("#4d99e6"), size: 6)
        let restyled = try XCTUnwrap(model.document.strokes.first)
        XCTAssertEqual(restyled.color, "#4d99e6")
        XCTAssertEqual(restyled.size, 6)
        XCTAssertEqual(model.selectionStyle?.size, 6)

        model.restyleSelection(color: .some(nil))
        XCTAssertNil(model.document.strokes.first?.color, "back to the text colour")
        XCTAssertFalse(model.document.serialized().contains(#""c":"#), model.document.serialized())

        model.undo()
        model.undo()
        model.undo()
        model.undo()
        XCTAssertEqual(model.document.strokes.first?.bounds.rect.minX ?? 0, before.minX, accuracy: 0.2)
    }

    func testDuplicateCopiesBesideAndDeleteTakesAway() {
        let model = model()
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        model.tool = .select
        model.selectAll()
        let original = model.document.strokes[0]

        model.duplicateSelection()
        XCTAssertEqual(model.document.strokes.count, 2)
        let copy = model.document.strokes[1]
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(copy.bounds.minX, original.bounds.minX + InkEditorModel.copyOffset, accuracy: 0.2)
        XCTAssertEqual(model.selection, .objects([copy.id]), "the copy is selected")

        model.deleteSelection()
        XCTAssertEqual(model.document.strokes.map(\.id), [original.id])
        XCTAssertEqual(model.selection, .none)
    }

    // MARK: Turning

    private static let mixed = ##"{"version":2,"paper":"ruled","objects":[{"o":"image","id":"i1","url":"api/attachments/a1/image/a.png","x":100,"y":100,"w":100,"h":50},{"o":"text","id":"t1","x":300,"y":100,"w":100,"html":"<p>text</p>"},{"id":"s1","w":3,"p":[1000,3000,128,1000,0,0]}]}"##

    func testEverythingIsSelectedMovedAndTurnedTogether() throws {
        let model = InkEditorModel(document: InkDocument(content: Self.mixed), assets: InkAssetStore(), keepsTurnedObjects: true)
        model.selectAll()
        XCTAssertEqual(model.selection, .objects(["i1", "t1", "s1"]))
        XCTAssertTrue(model.canTurnSelection)
        model.transformSelection(InkGeometry.Transform(origin: .zero, rotation: 90))
        let image = try XCTUnwrap(model.image(id: "i1"))
        XCTAssertEqual(image.rotation, 90)
        XCTAssertEqual(image.rect.midX, -125, accuracy: 1e-6, "its middle follows")
        XCTAssertEqual(image.rect.midY, 150, accuracy: 1e-6)
        XCTAssertEqual(image.rect.size, CGSize(width: 100, height: 50))
        let text = try XCTUnwrap(model.textBox(id: "t1"))
        XCTAssertEqual(text.x, -100, accuracy: 1e-6, "its corner follows")
        XCTAssertEqual(text.y, 300, accuracy: 1e-6)
        XCTAssertEqual(text.rotation, 90)
        XCTAssertNil(text.fontSize, "only scaling gives a box a size of its own")
        XCTAssertEqual(model.document.strokes[0].points[0], -300, accuracy: 0.1)
        XCTAssertTrue(model.document.serialized().hasPrefix(##"{"version":3,"##))

        model.transformSelection(InkGeometry.Transform(origin: .zero, scale: 2))
        XCTAssertEqual(model.textBox(id: "t1")?.fontSize, 35.2)
        XCTAssertEqual(model.textBox(id: "t1")?.width, 200)

        let count = model.document.entries.count
        model.duplicateSelection()
        XCTAssertEqual(model.document.entries.count, count * 2)
        XCTAssertEqual(model.document.images.map(\.rotation), [90, 90])
        model.undo()
        model.undo()
        model.undo()
        XCTAssertTrue(model.document.serialized().hasPrefix(##"{"version":2,"##), "undone, an older Trilium can edit it again")
    }

    func testAnOlderServerOnlyTurnsStrokes() {
        let model = InkEditorModel(document: InkDocument(content: Self.mixed), assets: InkAssetStore())
        XCTAssertFalse(model.papers.contains(.isometricGrid))
        model.selectAll()
        XCTAssertFalse(model.canTurnSelection)
        model.select(at: CGPoint(x: 150, y: 300), radius: 6)
        XCTAssertEqual(model.selection, .objects(["s1"]))
        XCTAssertTrue(model.canTurnSelection)
        let turned = InkEditorModel(document: InkDocument(content: Self.mixed.replacingOccurrences(of: ##""h":50"##, with: ##""h":50,"r":5"##)), assets: InkAssetStore())
        turned.selectAll()
        XCTAssertTrue(turned.canTurnSelection, "a note that has something turned already")
    }

    func testATurnedPictureIsHitWhereItIsDrawn() {
        let content = Self.mixed.replacingOccurrences(of: ##""h":50"##, with: ##""h":50,"r":90"##)
        let model = InkEditorModel(document: InkDocument(content: content), assets: InkAssetStore())
        model.tool = .select
        // It covers 125…175 by 75…175 once turned.
        model.select(at: CGPoint(x: 150, y: 80), radius: 1)
        XCTAssertEqual(model.selection, .objects(["i1"]))
        model.select(at: CGPoint(x: 105, y: 125), radius: 1)
        XCTAssertEqual(model.selection, .none)
        model.select(inLasso: [120, 70, 180, 70, 180, 180, 120, 180])
        XCTAssertEqual(model.selection, .objects(["i1"]))
    }

    func testATurnStopsAtAnEighthOfATurn() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        func turned(_ degrees: Double, base: Double = 0) -> (transform: InkGeometry.Transform, isSnapped: Bool) {
            let angle = (90 + degrees) * .pi / 180
            return InkGeometry.rotateTransform(bounds, from: CGPoint(x: 50, y: 150), to: CGPoint(x: 50 + 100 * cos(angle), y: 50 + 100 * sin(angle)), base: base)
        }
        XCTAssertEqual(turned(20).transform.rotation, 20, accuracy: 1e-6)
        XCTAssertFalse(turned(20).isSnapped)
        XCTAssertEqual(turned(43.5).transform.rotation, 45, accuracy: 1e-6)
        XCTAssertEqual(turned(-12, base: 10).transform.rotation, -10, accuracy: 1e-6, "back upright")
        XCTAssertEqual(turned(20).transform.origin, CGPoint(x: 50, y: 50))
    }

    // MARK: Text and note boxes

    func testTextBoxesAreAddedChangedAndRemovedByEmptyingThem() throws {
        let model = model()
        model.addTextBox(at: CGPoint(x: 40, y: 60), html: HandwritingText.html(fromPlainText: "One & two\nthree\n\nfour"), fontSize: nil)
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(#""o":"text""#), saved)
        XCTAssertTrue(saved.contains(#""html":"<p>One &amp; two<br>three</p><p>four</p>""#), saved)
        let box = try XCTUnwrap(model.document.entries.compactMap { entry -> InkTextBox? in
            if case .text(let text) = entry.kind { return text }
            return nil
        }.first)
        XCTAssertEqual(box.width, InkEditorModel.textBoxWidth)
        XCTAssertEqual(HandwritingText.plainText(fromHTML: box.html), "One & two\nthree\n\nfour")
        XCTAssertFalse(HandwritingText.hasFormatting(html: box.html))
        XCTAssertTrue(HandwritingText.hasFormatting(html: "<p>a <strong>b</strong></p>"))

        model.updateTextBox(id: box.id, html: "<p>changed</p>", fontSize: nil)
        XCTAssertEqual(model.textBox(id: box.id)?.html, "<p>changed</p>")
        model.updateTextBox(id: box.id, html: "<p> </p>", fontSize: nil)
        XCTAssertNil(model.textBox(id: box.id), "a box left empty is taken away")
    }

    func testANoteBoxShowsAnotherNoteInTheMiddleOfTheView() throws {
        let model = model()
        model.addNoteBoxes(noteIds: ["abc123"])
        guard case .note(let box) = model.soleBox else { return XCTFail("the new box is selected") }
        XCTAssertEqual(box.noteId, "abc123")
        XCTAssertEqual(box.rect.midX, 397, accuracy: 0.5)
        XCTAssertEqual(box.rect.size, InkEditorModel.noteBoxSize)

        XCTAssertEqual(model.soleBoxSize(draggedBy: -400, 20), CGSize(width: 120, height: 340), "no narrower than Trilium's")
        model.resizeSoleBox(to: CGSize(width: 50, height: 200))
        model.transformSelection(.move(10, 10))
        XCTAssertEqual(model.noteBox(id: box.id)?.rect, CGRect(x: box.rect.minX + 10, y: box.rect.minY + 10, width: 120, height: 200))
        XCTAssertTrue(model.document.serialized().contains(#""noteId":"abc123""#))
    }

    // MARK: Pictures and PDFs

    func testAPictureIsFittedToTheSheetAndSelected() throws {
        let model = model()
        model.addImage(url: InkDocument.imageURL(attachmentId: "att1", filename: "My photo (1).png"), attachmentId: "att1", naturalSize: CGSize(width: 4000, height: 3000))
        let image = try XCTUnwrap(model.document.images.first)
        XCTAssertEqual(image.url, "api/attachments/att1/image/My%20photo%20(1).png")
        XCTAssertEqual(InkDocument.imageAttachmentId(image.url), "att1")
        XCTAssertEqual(image.rect.width, 794, accuracy: 0.5, "as wide as the sheet")
        XCTAssertEqual(image.rect.height, 794 * 0.75, accuracy: 0.5)
        XCTAssertEqual(model.tool, .select)
        XCTAssertEqual(model.selection, .objects([image.id]))
    }

    func testAPDFsPagesLieOnNewSheetsAndComeOffAgain() {
        let model = model()
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        let letter = InkEditorModel.sheetSize(ofPagePoints: CGSize(width: 612, height: 792))
        XCTAssertEqual(letter, CGSize(width: 816, height: 1056))
        model.addPDF(attachmentId: "pdf1", pageSizes: [letter, CGSize(width: 1056, height: 816)])

        let sheets = model.document.sheets
        XCTAssertEqual(sheets.count, 3, "after the sheet written on")
        XCTAssertNil(sheets[0].pdf)
        XCTAssertEqual(sheets[1].pdf, InkSheetSpec.PDFSource(attachmentId: "pdf1", page: 0))
        XCTAssertEqual(sheets[2].pdf, InkSheetSpec.PDFSource(attachmentId: "pdf1", page: 1))
        XCTAssertEqual(model.pdfAttachmentIds, ["pdf1"])
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(#""pdfs":["api/attachments/pdf1/open"]"#), saved)

        model.removePDF(attachmentId: "pdf1")
        XCTAssertEqual(model.pdfAttachmentIds, [])
        XCTAssertEqual(model.document.sheets.count, 3, "the sheets stay with what is written on them")
        XCTAssertFalse(model.document.serialized().contains("pdfs"))
    }

    /// Issue #50: which menu item opened the picker is forgotten by the time a file is picked.
    func testAPDFIsToldByItsContentOrItsName() throws {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100)).pdfData { $0.beginPage() }
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }.pngData())
        XCTAssertTrue(HandwritingEditorView.isPDF(data: pdf, filename: "MTA_Sensys_9110674_A5_screen.pdf"))
        XCTAssertTrue(HandwritingEditorView.isPDF(data: pdf, filename: "Manual"))
        XCTAssertTrue(HandwritingEditorView.isPDF(data: Data([0xEF, 0xBB, 0xBF]) + pdf, filename: "Manual"), "the header may come a little later")
        XCTAssertTrue(HandwritingEditorView.isPDF(data: Data(), filename: "SCAN.PDF"), "so the message is about a PDF")
        XCTAssertFalse(HandwritingEditorView.isPDF(data: png, filename: "Photo.png"))
        XCTAssertFalse(HandwritingEditorView.isPDF(data: Data(), filename: "Photo.heic"))
    }

    func testTurnedPDFPagesLieOnTurnedSheets() throws {
        let pdf = PDFDocument()
        let page = try XCTUnwrap(PDFPage(image: UIGraphicsImageRenderer(size: CGSize(width: 612, height: 792)).image { _ in }))
        page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        let turned = try XCTUnwrap(PDFPage(image: UIGraphicsImageRenderer(size: CGSize(width: 612, height: 792)).image { _ in }))
        turned.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        turned.rotation = 90
        pdf.insert(page, at: 0)
        pdf.insert(turned, at: 1)
        XCTAssertEqual(HandwritingEditorView.sheetSizes(of: pdf), [CGSize(width: 816, height: 1056), CGSize(width: 1056, height: 816)])
    }

    // MARK: Paper, layout, view

    func testPaperAndLayoutAreSavedAndUndone() {
        let model = model()
        model.setPaper(.dots)
        model.setLayout(.infinite)
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(#""paper":"dots""#), saved)
        XCTAssertTrue(saved.contains(#""layout":"infinite""#), saved)
        model.undo()
        XCTAssertEqual(model.document.layout, .pages)
        model.undo()
        XCTAssertEqual(model.document.paper, .ruled)
    }

    func testWhereTheNoteWasLookedAtIsSavedWithIt() {
        let model = model()
        model.addStroke(points: horizontal(y: 100), hasRealPressure: false)
        let saved = model.savedJSON(view: InkDocument.View(x: 397.25, y: 500, zoom: 0.5))
        XCTAssertEqual(InkDocument(content: saved).view, InkDocument.View(x: 397.3, y: 500, zoom: 0.5))
        XCTAssertNil(model.document.view, "the note being written keeps no view of its own")
    }

    func testAPenWithItsOwnSensitivityWritesIt() throws {
        let model = model()
        model.sensitivity = 80
        model.addStroke(points: horizontal(y: 100), hasRealPressure: true)
        model.sensitivity = InkFormat.defaultSensitivity
        model.addStroke(points: horizontal(y: 200), hasRealPressure: true)
        let strokes = model.document.strokes
        XCTAssertEqual(strokes[0].sensitivity, 80)
        XCTAssertNil(strokes[1].sensitivity, "the default isn't written")
    }
}
