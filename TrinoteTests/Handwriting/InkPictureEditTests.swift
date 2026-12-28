import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Trinote

/// Cropping and turning a picture on a handwriting note, saved as a new picture because Trilium's pictures have no
/// crop or turn of their own; and pictures drawn as they are in a dark theme.
@MainActor
final class InkPictureEditTests: XCTestCase {
    private func assertRect(_ rect: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(rect.minX, expected.minX, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(rect.minY, expected.minY, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(rect.width, expected.width, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(rect.height, expected.height, accuracy: 1e-9, file: file, line: line)
    }

    /// A picture `width` by `height` pixels, red on its left half and blue on its right.
    private func redBlue(width: Int = 4, height: Int = 2, alpha: Bool = false) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !alpha
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            UIColor.blue.setFill()
            context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }.cgImage!
    }

    /// The colour of one pixel, counted from the top left.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.translateBy(x: -CGFloat(x), y: -(CGFloat(image.height) - CGFloat(y) - 1))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (data[0], data[1], data[2])
    }

    private func isRed(_ color: (r: UInt8, g: UInt8, b: UInt8)) -> Bool { color.r > 200 && color.b < 60 }
    private func isBlue(_ color: (r: UInt8, g: UInt8, b: UInt8)) -> Bool { color.b > 200 && color.r < 60 }

    // MARK: Turning and cutting

    func testThePartKeptTurnsWithThePicture() {
        var edit = InkPictureEdit(crop: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        edit.turnRight()
        XCTAssertEqual(edit.quarterTurns, 1)
        assertRect(edit.crop, CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.3))
        edit.turnLeft()
        XCTAssertEqual(edit.quarterTurns, 0)
        assertRect(edit.crop, CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        for _ in 0..<3 { edit.turnLeft() }
        edit.turnLeft()
        XCTAssertEqual(edit.quarterTurns, 0)
        assertRect(edit.crop, CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        XCTAssertFalse(edit.isUnchanged)
        XCTAssertTrue(InkPictureEdit().isUnchanged)
        XCTAssertEqual(InkPictureEdit(quarterTurns: -1).quarterTurns, 3)
    }

    func testThePartKeptIsFoundOnThePictureBeforeItTurns() {
        // The left half of a picture turned to the right is the bottom half of the picture as it was.
        let right = InkPictureEdit(quarterTurns: 1, crop: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        assertRect(right.sourceCrop, CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        // Turned to the left, its left half is the top half.
        let left = InkPictureEdit(quarterTurns: 3, crop: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        assertRect(left.sourceCrop, CGRect(x: 0, y: 0, width: 1, height: 0.5))
        // Upside down, its top left quarter is the bottom right one.
        let flipped = InkPictureEdit(quarterTurns: 2, crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        assertRect(flipped.sourceCrop, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    }

    func testAnEditedPictureTurnsAboutItsMiddleAndKeepsThePartKeptInPlace() {
        let rect = CGRect(x: 100, y: 200, width: 400, height: 300)
        var turned = InkPictureEdit()
        turned.turnRight()
        assertRect(turned.baked(into: Self.picture(at: rect)).rect, CGRect(x: 150, y: 150, width: 300, height: 400))
        let cut = InkPictureEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        assertRect(cut.baked(into: Self.picture(at: rect)).rect, CGRect(x: 300, y: 200, width: 200, height: 150))
        XCTAssertEqual(InkPictureEdit().baked(into: Self.picture(at: rect)).rect, rect)
    }

    func testDraggingTheFrameStaysOnThePictureAndKeepsItsSmallestSize() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let minSize = CGSize(width: 0.1, height: 0.1)
        assertRect(InkPictureEdit.dragged(start, handle: .topLeft, by: CGSize(width: -0.5, height: 0.1), minSize: minSize),
                   CGRect(x: 0, y: 0.3, width: 0.8, height: 0.5))
        assertRect(InkPictureEdit.dragged(start, handle: .right, by: CGSize(width: 0.5, height: 0.4), minSize: minSize),
                   CGRect(x: 0.2, y: 0.2, width: 0.8, height: 0.6))
        assertRect(InkPictureEdit.dragged(start, handle: .left, by: CGSize(width: 0.9, height: 0), minSize: minSize),
                   CGRect(x: 0.7, y: 0.2, width: 0.1, height: 0.6))
        assertRect(InkPictureEdit.dragged(start, handle: .bottomRight, by: CGSize(width: -0.9, height: -0.9), minSize: minSize),
                   CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1))
        assertRect(InkPictureEdit.dragged(start, handle: .middle, by: CGSize(width: 0.5, height: -0.5), minSize: minSize),
                   CGRect(x: 0.4, y: 0, width: 0.6, height: 0.6))
    }

    func testATouchTakesHoldOfACornerAnEdgeOrTheFrame() {
        let frame = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(InkPictureEdit.handle(at: CGPoint(x: 104, y: 96), frame: frame, reach: 28), .topLeft)
        XCTAssertEqual(InkPictureEdit.handle(at: CGPoint(x: 310, y: 205), frame: frame, reach: 28), .bottomRight)
        XCTAssertEqual(InkPictureEdit.handle(at: CGPoint(x: 200, y: 90), frame: frame, reach: 28), .top)
        XCTAssertEqual(InkPictureEdit.handle(at: CGPoint(x: 312, y: 150), frame: frame, reach: 28), .right)
        XCTAssertEqual(InkPictureEdit.handle(at: CGPoint(x: 200, y: 150), frame: frame, reach: 28), .middle)
        XCTAssertNil(InkPictureEdit.handle(at: CGPoint(x: 20, y: 20), frame: frame, reach: 28))
    }

    // MARK: Pixels

    func testThePixelsAreTurnedAndCut() throws {
        let picture = redBlue()
        let right = try XCTUnwrap(InkPictureEdit(quarterTurns: 1).apply(to: picture))
        XCTAssertEqual(right.width, 2)
        XCTAssertEqual(right.height, 4)
        XCTAssertTrue(isRed(pixel(right, x: 1, y: 0)), "the left side goes to the top")
        XCTAssertTrue(isBlue(pixel(right, x: 1, y: 3)))
        let left = try XCTUnwrap(InkPictureEdit(quarterTurns: 3).apply(to: picture))
        XCTAssertTrue(isBlue(pixel(left, x: 0, y: 0)), "the right side goes to the top")
        XCTAssertTrue(isRed(pixel(left, x: 0, y: 3)))
        let cut = try XCTUnwrap(InkPictureEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)).apply(to: picture))
        XCTAssertEqual(cut.width, 2)
        XCTAssertEqual(cut.height, 2)
        XCTAssertTrue(isBlue(pixel(cut, x: 0, y: 0)))
        XCTAssertNil(InkPictureEdit(crop: CGRect(x: 0, y: 0, width: 0, height: 0)).apply(to: picture))
    }

    func testAPhotoStaysAJPEGAndAnythingElseBecomesAPNG() throws {
        let picture = redBlue(width: 8, height: 4)
        let jpeg = try XCTUnwrap(UIImage(cgImage: picture).jpegData(compressionQuality: 1))
        let photo = try XCTUnwrap(InkPictureEdit.render(
            InkPictureEdit(quarterTurns: 1), originalData: jpeg, fallback: nil, originalName: "Photo 2026.jpeg", maxDisplaySide: 2048
        ))
        XCTAssertEqual(photo.mime, "image/jpeg")
        XCTAssertEqual(photo.filename, "Photo 2026.jpg")
        XCTAssertEqual(photo.picture.width, 4)
        XCTAssertEqual(photo.picture.height, 8)
        XCTAssertNotNil(UIImage(data: photo.file))

        let png = try XCTUnwrap(UIImage(cgImage: redBlue(width: 8, height: 4, alpha: true)).pngData())
        let drawing = try XCTUnwrap(InkPictureEdit.render(
            InkPictureEdit(quarterTurns: 2), originalData: png, fallback: nil, originalName: "diagram.png", maxDisplaySide: 2048
        ))
        XCTAssertEqual(drawing.mime, "image/png")
        XCTAssertEqual(drawing.filename, "diagram.png")

        // An SVG isn't read by ImageIO: the picture as drawn stands in, and comes out as a PNG.
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4"/>"#.utf8)
        let fromDrawn = try XCTUnwrap(InkPictureEdit.render(
            InkPictureEdit(crop: CGRect(x: 0, y: 0, width: 0.5, height: 1)), originalData: svg, fallback: picture, originalName: "chart.svg", maxDisplaySide: 2048
        ))
        XCTAssertEqual(fromDrawn.mime, "image/png")
        XCTAssertEqual(fromDrawn.filename, "chart.png")
        XCTAssertTrue(isRed(pixel(fromDrawn.picture, x: 1, y: 1)))
        XCTAssertNil(InkPictureEdit.render(InkPictureEdit(quarterTurns: 1), originalData: nil, fallback: nil, originalName: "x.png", maxDisplaySide: 2048))
        XCTAssertEqual(InkPictureEdit.filename(basedOn: "", extension: "png"), "Picture.png")
    }

    func testAPhotoStoredSidewaysIsEditedUpright() throws {
        // A JPEG 4 by 2 whose EXIF data says to show it turned to the right (orientation 6).
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, redBlue(), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let upright = try XCTUnwrap(InkPictureEdit.editableImage(from: data as Data))
        XCTAssertEqual(upright.width, 2)
        XCTAssertEqual(upright.height, 4)
    }

    func testThePictureNameComesFromItsURL() {
        XCTAssertEqual(InkDocument.imageFilename(fromURL: "api/attachments/att1/image/My%20photo%20(1).png"), "My photo (1).png")
        XCTAssertEqual(InkDocument.imageFilename(fromURL: "api/attachments/att1/image/"), "")
    }

    private static func picture(at rect: CGRect) -> InkImage {
        InkImage(id: "i", url: "", attachmentId: "a", rect: rect)
    }

    // MARK: On the note

    private static let withPicture = ##"{"version":2,"paper":"ruled","objects":[{"o":"image","id":"i1","at":1795889134672,"url":"api\/attachments\/old1\/image\/a.png","x":0,"y":0,"w":100,"h":50,"zz":1},{"id":"pen1","c":"#4d99e6","w":3,"p":[452,3355,20,10,10,3,5,-5,17]}]}"##

    func testAnEditedPictureTakesThePlaceOfTheOldOneInOneStepToUndo() throws {
        let model = InkEditorModel(document: InkDocument(content: Self.withPicture), assets: InkAssetStore())
        model.tool = .select
        model.select(at: CGPoint(x: 10, y: 10), radius: 1)
        XCTAssertEqual(model.selectedImage?.id, "i1")
        model.replaceImage(
            id: "i1",
            with: InkPictureEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)),
            url: "api/attachments/new1/image/a.png",
            attachmentId: "new1"
        )
        let image = try XCTUnwrap(model.image(id: "i1"))
        XCTAssertEqual(image.attachmentId, "new1")
        XCTAssertEqual(image.rect, CGRect(x: 50, y: 0, width: 50, height: 50))
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(#""url":"api/attachments/new1/image/a.png""#), saved)
        XCTAssertTrue(saved.contains(#""at":1795889134672"#), "when it was made stays")
        XCTAssertTrue(saved.contains(#""zz":1"#), "fields this app doesn't know stay")
        XCTAssertFalse(saved.contains("old1"))
        XCTAssertEqual(model.selectedImage?.id, "i1", "it stays selected")
        XCTAssertEqual(InkDocument(content: saved).images.first?.attachmentId, "new1")
        model.undo()
        XCTAssertEqual(model.image(id: "i1")?.attachmentId, "old1")
        XCTAssertEqual(model.image(id: "i1")?.rect, CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    func testCropAndTurnAreKeptWithThePictureOnANewerServer() throws {
        let model = InkEditorModel(document: InkDocument(content: Self.withPicture), assets: InkAssetStore(), keepsTurnedObjects: true)
        var edit = InkPictureEdit(showing: try XCTUnwrap(model.image(id: "i1")))
        XCTAssertTrue(edit.isUnchanged)
        edit.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        model.editImage(id: "i1", with: edit)
        var image = try XCTUnwrap(model.image(id: "i1"))
        XCTAssertEqual(image.attachmentId, "old1", "the file stays as it is")
        XCTAssertEqual(image.rect, CGRect(x: 50, y: 0, width: 50, height: 50))
        XCTAssertEqual(image.crop, CGRect(x: 0.5, y: 0, width: 0.5, height: 1))

        // Opened again it shows the crop, and a turn from there is around the part shown.
        edit = InkPictureEdit(showing: image)
        XCTAssertEqual(edit.crop, CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        edit.turnRight()
        model.editImage(id: "i1", with: edit)
        image = try XCTUnwrap(model.image(id: "i1"))
        XCTAssertEqual(image.rotation, 90)
        XCTAssertEqual(image.rect.midX, 75, accuracy: 1e-6)
        XCTAssertEqual(image.rect.midY, 25, accuracy: 1e-6)
        let saved = model.document.serialized()
        XCTAssertTrue(saved.contains(##""r":90"##) && saved.contains(##""c":[0.5,0,0.5,1]"##), saved)
        XCTAssertTrue(saved.contains(##""zz":1"##))

        // Reset shows the whole picture again, upright, where it was.
        model.editImage(id: "i1", with: InkPictureEdit())
        image = try XCTUnwrap(model.image(id: "i1"))
        XCTAssertNil(image.crop)
        XCTAssertEqual(image.rotation, 0)
        XCTAssertEqual(image.rect.width, 100, accuracy: 1e-6)
        XCTAssertEqual(image.rect.minX, 0, accuracy: 1e-6)
    }

    func testAPictureBakedForAnOlderServerLiesWhereItWas() {
        var image = InkImage(id: "i", url: "", attachmentId: "a", rect: CGRect(x: 0, y: 0, width: 100, height: 50))
        var edit = InkPictureEdit(crop: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        edit.turnRight()
        XCTAssertEqual(edit.applied(to: image).shape.bounds.integral, edit.baked(into: image).rect.integral)
        // A free turn stays with the picture, as only quarter turns go into the pixels.
        image.rotation = 100
        let baked = InkPictureEdit(showing: image).baked(into: image)
        XCTAssertEqual(baked.rotation, 10, accuracy: 1e-9)
        XCTAssertEqual(baked.rect.size, CGSize(width: 50, height: 100))
    }

    func testAMovedPictureKeepsItsURLAsWritten() {
        let model = InkEditorModel(document: InkDocument(content: Self.withPicture), assets: InkAssetStore())
        model.tool = .select
        model.select(at: CGPoint(x: 10, y: 10), radius: 1)
        model.transformSelection(.move(10, 0))
        XCTAssertTrue(model.document.serialized().contains(#""url":"api\/attachments\/old1\/image\/a.png""#))
    }

    func testOnlyOnePictureSelectedCanBeEdited() {
        let model = InkEditorModel(document: InkDocument(content: Self.withPicture), assets: InkAssetStore())
        model.tool = .select
        model.selectAll()
        XCTAssertNil(model.selectedImage, "a picture with a stroke")
    }

    // MARK: Dark theme

    func testPicturesAreDrawnAsTheyAreInADarkTheme() throws {
        let white = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let assets = InkAssetStore()
        assets.setImage(try XCTUnwrap(white.cgImage), attachmentId: "old1")
        let scene = InkScene(document: InkDocument(content: Self.withPicture), assets: assets, appearance: InkAppearance(isDark: true))
        let drawn = try XCTUnwrap(scene.image(of: CGRect(x: 0, y: 0, width: 100, height: 50), scale: 1)?.cgImage)
        let color = pixel(drawn, x: drawn.width / 4, y: drawn.height / 2)
        XCTAssertGreaterThan(color.r, 240, "white stays white")
        XCTAssertGreaterThan(color.g, 240)
        XCTAssertGreaterThan(color.b, 240)
    }
}
