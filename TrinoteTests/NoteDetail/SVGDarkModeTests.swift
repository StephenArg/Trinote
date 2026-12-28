import WebKit
import XCTest
@testable import Trinote

/// Saved drawings that darken themselves in a dark theme.
@MainActor
final class SVGDarkModeTests: XCTestCase {
    private static let handwritingStyle = "<style>@media (prefers-color-scheme: dark) { .handwriting-themed { filter: invert(93%) hue-rotate(180deg); } }</style>"
    /// As Trilium v0.109 writes it on the picture of a drawing in a text note.
    private static let drawingStyle = """
    <style>@media (prefers-color-scheme: dark) {
        svg.trilium-drawing-picture {
            filter: invert(93%) hue-rotate(180deg);
        }
        svg.trilium-drawing-picture use.trilium-drawing-bitmap {
            filter: invert(100%) hue-rotate(180deg) saturate(1.25);
        }
    }</style>
    """

    /// A black square (the ink) beside a red one (a photo).
    private static let handwriting = ##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">\##(handwritingStyle)<rect class="handwriting-themed" width="20" height="20" fill="#000"/><rect x="20" width="20" height="20" fill="#f00"/></svg>"##
    private static let drawing = ##"<svg xmlns="http://www.w3.org/2000/svg" class="trilium-drawing-picture" width="40" height="20">\##(drawingStyle)<symbol id="s"><rect width="20" height="20" fill="#f00"/></symbol><rect width="20" height="20" fill="#000"/><use class="trilium-drawing-bitmap" href="#s" x="20" width="20" height="20"/></svg>"##

    func testWhichPicturesDarkenThemselves() {
        XCTAssertTrue(SVGDarkMode.followsColorScheme(Data(Self.handwriting.utf8)))
        XCTAssertTrue(SVGDarkMode.followsColorScheme(Data(Self.drawing.utf8)))
        XCTAssertFalse(SVGDarkMode.followsColorScheme(Data("<svg><rect/></svg>".utf8)))

        XCTAssertFalse(SVGDarkMode.staysLight(Data(Self.handwriting.utf8)))
        XCTAssertFalse(SVGDarkMode.staysLight(Data(Self.drawing.utf8)))
        XCTAssertTrue(SVGDarkMode.staysLight(Data("<svg>\(Self.handwritingStyle)<image href=\"x\"/></svg>".utf8)), "a note that is always light")
        XCTAssertFalse(SVGDarkMode.staysLight(Data("<svg><rect/></svg>".utf8)))
    }

    func testOnlyTheFiltersOfPartsAreRewritten() {
        let ink = String(decoding: SVGDarkMode.adaptedForWebKit(Data(Self.handwriting.utf8)), as: UTF8.self)
        XCTAssertTrue(ink.contains(".handwriting-themed { filter: url(#trinote-dark-1); }"), ink)
        XCTAssertTrue(ink.contains("</style><defs><filter id=\"trinote-dark-1\""), ink)
        XCTAssertTrue(ink.hasSuffix(##"<rect x="20" width="20" height="20" fill="#f00"/></svg>"##), "the rest as it was")

        let drawing = String(decoding: SVGDarkMode.adaptedForWebKit(Data(Self.drawing.utf8)), as: UTF8.self)
        XCTAssertTrue(drawing.contains("filter: invert(93%) hue-rotate(180deg);"), "the filter of the whole picture works as it is")
        XCTAssertTrue(drawing.contains("filter: url(#trinote-dark-1);"), drawing)
        XCTAssertFalse(drawing.contains("saturate(1.25);"), drawing)

        for other in ["<svg><style>.a { filter: invert(100%); }</style></svg>", "<svg/>", "not a picture"] {
            XCTAssertEqual(SVGDarkMode.adaptedForWebKit(Data(other.utf8)), Data(other.utf8))
        }
        let unknown = Data("<svg><style>@media (prefers-color-scheme: dark) { .a { filter: blur(2px) invert(1); } }</style></svg>".utf8)
        XCTAssertEqual(SVGDarkMode.adaptedForWebKit(unknown), unknown, "a filter Trinote doesn't know is left alone")
    }

    func testTheCardOfAPictureThatDarkensItselfIsMarked() {
        XCTAssertEqual(IncludeNoteResolver.imageTag(src: "x", data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)), "<img class=\"trinote-include__img\" src=\"x\" alt=\"\" />")
        XCTAssertEqual(IncludeNoteResolver.imageTag(src: "x", data: nil), "<img class=\"trinote-include__img\" src=\"x\" alt=\"\" />")
        XCTAssertTrue(IncludeNoteResolver.imageTag(src: "x", data: Data(Self.handwriting.utf8)).contains("class=\"trinote-include__img trinote-svg-own-dark\""))
        let light = Data("<svg xmlns=\"http://www.w3.org/2000/svg\">\(Self.handwritingStyle)<image href=\"x\"/></svg>".utf8)
        XCTAssertTrue(IncludeNoteResolver.imageTag(src: "x", data: light).contains("trinote-svg-own-dark trinote-svg-light"))
    }

    /// What WebKit makes of the two pictures in a dark theme: light ink, and the photo in its own colours.
    func testInADarkThemeTheInkIsLightAndThePhotoRed() async throws {
        let tags = [Self.handwriting, Self.drawing].map { svg in
            "<img style='display:block' src='data:image/svg+xml;base64,\(SVGDarkMode.adaptedForWebKit(Data(svg.utf8)).base64EncodedString())'>"
        }.joined()
        // Away from the status bar, where iOS blurs what scrolls under it.
        let web = WKWebView(frame: CGRect(x: 0, y: 300, width: 40, height: 40))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        web.loadHTMLString("<html><head><meta name='viewport' content='width=40,initial-scale=1'></head><body style='margin:0;background:#808080'>\(tags)</body></html>", baseURL: nil)

        var colors: [[Int]] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(150))
            let image = try await web.takeSnapshot(configuration: nil)
            colors = [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 10, y: 30), CGPoint(x: 30, y: 30)].map { Self.color(of: image, at: $0) }
            if colors[0][0] > 200, colors[2][0] > 200, colors[1][2] < 90, colors[3][2] < 90 { break }
        }
        for (index, name) in ["handwriting", "drawing"].enumerated() {
            let ink = colors[index * 2], photo = colors[index * 2 + 1]
            XCTAssertGreaterThan(ink.min() ?? 0, 200, "\(name) ink \(ink)")
            XCTAssertGreaterThan(photo[0], 150, "\(name) photo \(photo)")
            XCTAssertLessThan(max(photo[1], photo[2]), 90, "\(name) photo \(photo)")
        }
    }

    private static func color(of image: UIImage, at point: CGPoint) -> [Int] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let one = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
            image.draw(at: CGPoint(x: -point.x, y: -point.y))
        }
        var data = [UInt8](repeating: 0, count: 4)
        data.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(one.cgImage!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return data.prefix(3).map(Int.init)
    }
}
