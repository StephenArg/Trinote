import CoreGraphics
import XCTest
@testable import Trinote

/// Trilium v0.108 handwriting notes: the saved format and the shape of a stroke.
final class InkDocumentTests: XCTestCase {
    // MARK: Points

    func testPointsAreSavedAsRoundedDifferences() {
        // Trilium's own fixture: (10, 20, 0.5), (12.34, 25.67, 1), (−3.2, 8, 0).
        let points = [10, 20, 0.5, 12.34, 25.67, 1, -3.2, 8, 0]
        XCTAssertEqual(InkFormat.encodePoints(points), [100, 200, 128, 23, 57, 127, -155, -177, -255])
        let decoded = try? XCTUnwrap(InkFormat.decodePoints([100, 200, 128, 23, 57, 127, -155, -177, -255]))
        XCTAssertEqual(decoded?.count, 9)
        XCTAssertEqual(decoded?[3] ?? 0, 12.3, accuracy: 1e-9)
        XCTAssertEqual(decoded?[5] ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(decoded?[6] ?? 0, -3.2, accuracy: 1e-9)
        XCTAssertEqual(InkFormat.encodePoints(decoded ?? []), [100, 200, 128, 23, 57, 127, -155, -177, -255], "reading and writing changes nothing")
    }

    func testRoundingIsJavaScripts() {
        XCTAssertEqual(InkFormat.jsRound(2.5), 3)
        XCTAssertEqual(InkFormat.jsRound(-2.5), -2)
        XCTAssertEqual(InkFormat.jsRound(-2.6), -3)
        XCTAssertEqual(InkFormat.encodePoints([-0.25, 0.25, 0.5]), [-2, 3, 128])
    }

    func testAValueThatIsNotANumberMakesNoPoints() {
        XCTAssertNil(InkFormat.decodePoints([1, 2, "x"]))
        XCTAssertNil(InkFormat.decodePoints([1, true, 3]))
        XCTAssertEqual(InkFormat.decodePoints([10, 20, 255, 5]), [1, 2, 1], "an unfinished triple at the end is left out")
    }

    // MARK: Reading and writing

    private static let saved = ##"{"version":2,"paper":"grid","layout":"pages","view":{"x":397.5,"y":561.5,"zoom":0.731},"audio":{"clip":[1,2.50]},"objects":[{"o":"image","id":"img1","at":1795889134672,"url":"api/attachments/LoMwFsC3bKaS/image/pyramid%201.png","x":517.3,"y":25.7,"w":268,"h":167.5},{"o":"text","id":"txt1","x":16.8,"y":27.9,"w":477.9,"s":12,"html":"<p>Exercise \"<strong>2</strong>\" {x}</p>","rotation":3},{"id":"pen1","at":1795889295613,"c":"#4d99e6","w":3,"tilt":[1,2],"p":[452,3355,20,10,10,3,5,-5,17]},{"id":"hl1","t":"h","c":"#facc15","w":7.5,"s":1,"p":[0,0,128,1000,0,0]},{"o":"shape","kind":"star"},{"o":"note","id":"n1","noteId":"abc_123","x":10,"y":20,"w":480,"h":320},7,{"o":"image","url":"https://example.com/x.png","x":0,"y":0,"w":5,"h":5},{"w":2,"k":80,"p":[10,10,128]}]}"##

    func testANoteIsReadByKind() {
        let document = InkDocument(content: Self.saved)
        XCTAssertEqual(document.version, 2)
        XCTAssertEqual(document.paper, .grid)
        XCTAssertEqual(document.layout, .pages)
        XCTAssertFalse(document.isNewerThanSupported)

        XCTAssertEqual(document.images.map(\.attachmentId), ["LoMwFsC3bKaS"])
        XCTAssertEqual(document.images.first?.rect, CGRect(x: 517.3, y: 25.7, width: 268, height: 167.5))
        XCTAssertEqual(document.texts.first?.html, ##"<p>Exercise "<strong>2</strong>" {x}</p>"##)
        XCTAssertEqual(document.texts.first?.fontSize, 12)
        XCTAssertEqual(document.notes.first?.noteId, "abc_123")

        let strokes = document.strokes
        XCTAssertEqual(strokes.map(\.id), ["pen1", "hl1", "s9"], "a stroke without an id takes one from its place")
        XCTAssertEqual(strokes[0].color, "#4d99e6")
        XCTAssertEqual(strokes[0].points.count, 9)
        XCTAssertEqual(strokes[0].points[0], 45.2, accuracy: 1e-9)
        XCTAssertTrue(strokes[1].isHighlighter)
        XCTAssertTrue(strokes[1].simulatePressure)
        XCTAssertEqual(strokes[1].size, 7.5)
        XCTAssertNil(strokes[2].color, "ink in the theme's colour")
        XCTAssertEqual(strokes[2].sensitivity, 80)
        // The unknown kind and the image with a foreign address are kept without being drawn; the bare 7 is dropped.
        XCTAssertEqual(document.entries.count, 8)
    }

    func testWhatIsNotChangedIsWrittenBackLetterForLetter() {
        let document = InkDocument(content: Self.saved)
        let expected = Self.saved.replacingOccurrences(of: ",7,", with: ",")
        XCTAssertEqual(document.serialized(), expected)
    }

    func testANewStrokeGoesOnTopAndAnErasedOneComesOut() throws {
        var document = InkDocument(content: Self.saved)
        let stroke = InkStroke(id: "new1", color: nil, size: 3, simulatePressure: true, points: [10, 20, 0.5, 12.34, 25.67, 0.5])
        document.append(stroke, at: "1800000000000")
        let written = document.serialized()
        XCTAssertTrue(written.hasSuffix(##",{"id":"new1","at":1800000000000,"w":3,"s":1,"p":[100,200,128,23,57,0]}]}"##), written)

        let before = document.serialized()
        let removed = document.remove(ids: ["pen1"])
        XCTAssertEqual(removed.count, 1)
        XCTAssertFalse(document.serialized().contains("pen1"))
        XCTAssertTrue(document.serialized().contains(##""rotation":3"##), "what else is in the note stays")
        XCTAssertEqual(InkDocument(content: before).strokes.map(\.id), ["pen1", "hl1", "s8", "new1"])
        // A stroke saved without an id is named by its place, which moved up by one.
        XCTAssertEqual(InkDocument(content: document.serialized()).strokes.map(\.id), ["hl1", "s7", "new1"])

        // What it writes, it reads back the same.
        let reread = try XCTUnwrap(InkDocument(content: written).strokes.last)
        XCTAssertEqual(reread.id, "new1")
        XCTAssertTrue(reread.simulatePressure)
        XCTAssertEqual(InkFormat.encodePoints(reread.points), InkFormat.encodePoints(stroke.points))
    }

    func testAHighlighterIsWrittenWithoutSensitivityAndAPenWithItsOwn() {
        let highlighter = InkStroke(id: "h", isHighlighter: true, color: "#e5e64d", size: 20, simulatePressure: true, sensitivity: 80, points: [0, 0, 0.5])
        XCTAssertEqual(InkDocument.serialize(highlighter), ##"{"id":"h","t":"h","c":"#e5e64d","w":20,"s":1,"p":[0,0,128]}"##)
        let pen = InkStroke(id: "p", size: 1.5, sensitivity: 30, points: [1, 2, 1])
        XCTAssertEqual(InkDocument.serialize(pen), ##"{"id":"p","w":1.5,"k":30,"p":[10,20,255]}"##)
    }

    func testEmptyOrBrokenContentIsAnEmptyRuledNote() {
        for content in [nil, "", "not json", "[1,2]", "7"] as [String?] {
            let document = InkDocument(content: content)
            XCTAssertEqual(document.paper, .ruled)
            XCTAssertEqual(document.layout, .pages)
            XCTAssertTrue(document.entries.isEmpty)
            XCTAssertEqual(document.pageCount, 1)
            XCTAssertEqual(document.serialized(), ##"{"version":2,"paper":"ruled","layout":"pages","objects":[]}"##)
        }
    }

    func testANoteFromANewerTriliumIsMarked() {
        XCTAssertTrue(InkDocument(content: ##"{"version":5,"objects":[]}"##).isNewerThanSupported)
        XCTAssertFalse(InkDocument(content: ##"{"version":"x","objects":[]}"##).isNewerThanSupported)
    }

    // MARK: Pages

    func testPagesAreAColumnOfA4SheetsWithOneEmptyAfterTheLastUsed() {
        let layout = InkPageLayout()
        XCTAssertEqual(layout.sheetRect(0), CGRect(x: 0, y: 0, width: 794, height: 1123))
        XCTAssertEqual(layout.sheetRect(2).minY, 2294)
        XCTAssertEqual(layout.index(at: 1122), 0)
        XCTAssertEqual(layout.index(at: 1130), 0, "the gap under a sheet counts as the sheet")
        XCTAssertEqual(layout.index(at: 1147), 1)
        XCTAssertEqual(layout.pageCount(itemBounds: []), 1)
        XCTAssertEqual(layout.pageCount(itemBounds: [InkBounds(minX: 0, minY: 10, maxX: 5, maxY: 20)]), 2)
        XCTAssertEqual(layout.pageCount(itemBounds: [InkBounds(minX: 0, minY: 1200, maxX: 5, maxY: 1300)]), 3)
    }

    func testSheetsWithTheirOwnSizeAreCentredAndCanShowAPDFPage() {
        let document = InkDocument(content: ##"{"version":2,"paper":"blank","layout":"pages","pdfs":["api/attachments/abc/open"],"sheets":[[1056,816,0,1],[794,1123],[1280,720,0,0],[5,5],[100,100]],"objects":[]}"##)
        XCTAssertEqual(document.sheets.count, 3, "a sheet that can't be read ends the list")
        XCTAssertEqual(document.sheets[0].pdf, InkSheetSpec.PDFSource(attachmentId: "abc", page: 1))
        XCTAssertNil(document.sheets[1].pdf)
        XCTAssertEqual(document.pages.sheetRect(0), CGRect(x: -131, y: 0, width: 1056, height: 816))
        XCTAssertEqual(document.pages.sheetRect(1).minY, 840)
        XCTAssertEqual(document.pages.sheetRect(2).minX, -243)
        XCTAssertEqual(document.pageCount, 3, "never fewer than the sheets it names")
    }

    // MARK: Stroke shapes

    private struct Reference: Decodable {
        struct Stroke: Decodable {
            let tool: String
            let size: Double
            let simulatePressure: Bool
            let sensitivity: Int?
            let points: [Double]
        }
        let stroke: Stroke
        let outline: [[Double]]
    }

    /// Outlines made by Trilium v0.109's own code (`getStrokeOutline`) with perfect-freehand 1.2.3.
    func testOutlinesMatchTriliumsDrawingLibrary() throws {
        let bundle = Bundle(for: Self.self)
        let name = "ink-outlines-perfect-freehand-1.2.3"
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") ?? bundle.url(forResource: name, withExtension: "json")
        )
        let references = try JSONDecoder().decode([String: Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 12)
        for (name, reference) in references.sorted(by: { $0.key < $1.key }) {
            let outline = InkStrokeOutline.outline(
                points: reference.stroke.points, size: reference.stroke.size,
                isHighlighter: reference.stroke.tool == "highlighter",
                simulatePressure: reference.stroke.simulatePressure, sensitivity: reference.stroke.sensitivity
            )
            XCTAssertEqual(outline.count, reference.outline.count, name)
            for (index, point) in outline.enumerated() where index < reference.outline.count {
                XCTAssertEqual(point.x, reference.outline[index][0], accuracy: 1e-6, "\(name) point \(index) x")
                XCTAssertEqual(point.y, reference.outline[index][1], accuracy: 1e-6, "\(name) point \(index) y")
            }
        }
    }

    func testThePenLiftingIsLeftOffTheEndOfAStroke() {
        func stroke(_ pressures: [Double]) -> [Double] { pressures.enumerated().flatMap { [Double($0.offset) * 4, 10, $0.element] } }
        XCTAssertEqual(InkStrokeOutline.trimmingLiftOff(stroke([0.5, 0.6, 0.7, 0.7, 0.7, 0.7, 0.2, 0.1])).count / 3, 6)
        XCTAssertEqual(InkStrokeOutline.trimmingLiftOff(stroke([0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.2, 0.2, 0.1, 0.1])).count / 3, 7, "at most three")
        XCTAssertEqual(InkStrokeOutline.trimmingLiftOff(stroke([0.7, 0.65, 0.6, 0.55, 0.5, 0.45, 0.4])).count / 3, 7, "a stroke that fades keeps its end")
        XCTAssertEqual(InkStrokeOutline.trimmingLiftOff(stroke([0.7, 0.1, 0.1])).count / 3, 3, "a short one is left alone")
    }

    // MARK: Rotation, crop and version

    func testANoteIsSavedAtTheLowestVersionThatHoldsWhatIsOnIt() throws {
        let picture = ##"{"o":"image","id":"i1","url":"api/attachments/a1/image/a.png","x":0,"y":0,"w":100,"h":50"##
        func saved(_ objects: String, version: Int) -> String {
            InkDocument(content: ##"{"version":\##(version),"paper":"ruled","layout":"pages","objects":[\##(objects)]}"##).serialized()
        }
        XCTAssertTrue(saved(picture + "}", version: 4).hasPrefix(##"{"version":2,"##))
        XCTAssertTrue(saved(picture + ##","r":30}"##, version: 3).hasPrefix(##"{"version":3,"##))
        XCTAssertTrue(saved(picture + ##","r":30,"c":[0.1,0,0.5,1]}"##, version: 4).hasPrefix(##"{"version":4,"##))
        XCTAssertTrue(saved(picture + ##","c":[0,0,1,1]}"##, version: 4).hasPrefix(##"{"version":2,"##), "the whole picture is no crop")
        XCTAssertTrue(saved(##"{"o":"text","id":"t","x":0,"y":0,"w":90,"html":"<p>a</p>","r":-90}"##, version: 3).hasPrefix(##"{"version":3,"##))
        XCTAssertFalse(InkDocument(content: ##"{"version":4,"objects":[]}"##).isNewerThanSupported)
        XCTAssertTrue(InkDocument(content: ##"{"version":5,"objects":[]}"##).isNewerThanSupported)
    }

    func testRotationAndCropAreReadWrittenAndKept() throws {
        let content = ##"{"version":4,"paper":"isometric_dots","layout":"pages","objects":[{"o":"image","id":"i1","url":"api/attachments/a1/image/a.png","x":10,"y":20,"w":100,"h":50,"r":350,"c":[0.25,0,0.5,1]},{"o":"note","id":"n1","noteId":"abc","x":0,"y":0,"w":480,"h":320,"r":90}]}"##
        var document = InkDocument(content: content)
        XCTAssertEqual(document.paper, .isometricDots)
        XCTAssertEqual(document.serialized(), content, "nothing changed, nothing rewritten")
        var image = try XCTUnwrap(document.images.first)
        XCTAssertEqual(image.rotation, -10, accuracy: 1e-9)
        XCTAssertEqual(image.wholeRect, CGRect(x: -40, y: 20, width: 200, height: 50))
        let note = try XCTUnwrap(document.notes.first)
        XCTAssertEqual(note.shape.bounds.minX, -320, accuracy: 1e-6, "around its top-left corner")
        XCTAssertEqual(note.shape.bounds.maxY, 480, accuracy: 1e-6)

        image.rotation = 33.336
        image.crop = CGRect(x: 1.0 / 3, y: 0, width: 0.5, height: 1)
        document.update(.image(image), at: 0)
        let saved = document.serialized()
        XCTAssertTrue(saved.contains(##""r":33.34,"c":[0.33333,0,0.5,1]"##), saved)
        image.rotation = 0
        image.crop = nil
        document.update(.image(image), at: 0)
        XCTAssertTrue(document.serialized().contains(##""x":10,"y":20,"w":100,"h":50}"##), "both are left out for none: \(document.serialized())")
    }

    func testATurnedPictureCountsForThePagesAsItIsDrawn() {
        // 1100 high across the first sheet's end, once turned upright on its side it stays on the sheet.
        let upright = ##"{"o":"image","id":"i1","url":"api/attachments/a1/image/a.png","x":100,"y":600,"w":100,"h":800"##
        func pages(_ object: String) -> Int { InkDocument(content: ##"{"version":3,"layout":"pages","objects":[\##(object)]}"##).pageCount }
        XCTAssertEqual(pages(upright + "}"), 3)
        XCTAssertEqual(pages(upright + ##","r":90}"##), 2)
    }

    func testAStrokesPathIsClosedAndCoversItsPoints() {
        let stroke = InkStroke(id: "s", size: 4, points: [10, 20, 0.5, 60, 20, 0.5, 110, 20, 0.5, 160, 20, 0.5])
        let path = InkStrokeOutline.path(for: stroke)
        XCTAssertFalse(path.isEmpty)
        XCTAssertTrue(path.contains(CGPoint(x: 80, y: 20), using: .winding))
        XCTAssertFalse(path.contains(CGPoint(x: 80, y: 30), using: .winding))
        XCTAssertTrue(stroke.bounds.rect.contains(path.boundingBoxOfPath))
    }

    // MARK: Erasing and colours

    func testTheEraserHitsAStrokeItComesNear() {
        let stroke = InkStroke(id: "s", size: 4, points: [0, 0, 0.5, 100, 0, 0.5])
        XCTAssertTrue(InkStrokeOutline.strokeHitsSegment(stroke, from: CGPoint(x: 50, y: -20), to: CGPoint(x: 50, y: 20), radius: 8), "crossing it")
        XCTAssertTrue(InkStrokeOutline.strokeHitsSegment(stroke, from: CGPoint(x: 50, y: 9), to: CGPoint(x: 60, y: 9), radius: 8), "within its width and the eraser's")
        XCTAssertFalse(InkStrokeOutline.strokeHitsSegment(stroke, from: CGPoint(x: 50, y: 11), to: CGPoint(x: 60, y: 11), radius: 8))
        let dot = InkStroke(id: "d", size: 6, points: [10, 10, 0.5])
        XCTAssertTrue(InkStrokeOutline.strokeHitsSegment(dot, from: CGPoint(x: 0, y: 10), to: CGPoint(x: 5, y: 10), radius: 3))
    }

    func testInkThatWouldVanishIsDrawnMirrored() {
        // Trilium's own examples.
        XCTAssertEqual(InkColor.adapted("#004f8b", isDark: true), "#74c3ff")
        XCTAssertEqual(InkColor.adapted("#fff0f0", isDark: false), "#0f0000")
        XCTAssertEqual(InkColor.adapted("#333333", isDark: true), "#cccccc")
        XCTAssertEqual(InkColor.adapted("#cccccc", isDark: true), "#cccccc")
        XCTAssertEqual(InkColor.adapted("#e64d4d", isDark: false), "#e64d4d")
        XCTAssertEqual(InkColor.adapted("rgb(1,2,3)", isDark: true), "rgb(1,2,3)", "only hex colours are adapted")
        XCTAssertNotNil(InkColor.cgColor("#abc"))
        XCTAssertNotNil(InkColor.cgColor("rgb(0, 130, 255)"))
        XCTAssertNil(InkColor.cgColor("papayawhip"))
    }
}
