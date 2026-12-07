import CoreText
import UIKit
import Vision

/// Builds the PDF of a document scan: one page per scanned picture, with the text Vision recognises on the phone
/// laid under it invisibly (as scanners' "searchable PDFs" do), so the words can be selected, copied and searched.
enum ScannedPDFBuilder {
    /// Longest side of a page's picture, in pixels: sharp enough to read and print, about 300–600 KB a page.
    static let maxPixelSide: CGFloat = 2_200
    static let jpegQuality: CGFloat = 0.8
    /// Page width in points (US Letter's); the height follows the picture.
    static let pageWidth: CGFloat = 612

    enum BuildError: LocalizedError {
        case noPages
        case unreadablePage

        var errorDescription: String? {
            switch self {
            case .noPages:
                String(localized: "The scan has no pages.", comment: "Document scan: the scanner returned no pages")
            case .unreadablePage:
                String(localized: "A scanned page couldn't be read.", comment: "Document scan: a page picture couldn't be converted")
            }
        }
    }

    /// Off the main thread: recognising text takes about a second a page.
    static func makePDF(from images: [UIImage], recognizesText: Bool = true) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try build(images, recognizesText: recognizesText)
        }.value
    }

    private struct Page {
        let image: CGImage
        let size: CGSize
        let lines: [RecognizedLine]
    }

    struct RecognizedLine {
        let text: String
        /// Vision's normalized box: 0…1, origin at the bottom left.
        let box: CGRect
    }

    private static func build(_ images: [UIImage], recognizesText: Bool) throws -> Data {
        guard !images.isEmpty else { throw BuildError.noPages }
        var pages: [Page] = []
        for image in images {
            try Task.checkCancellation()
            guard let jpeg = pageJPEG(image),
                  let provider = CGDataProvider(data: jpeg as CFData),
                  // A JPEG-backed image is written into the PDF as it is, not re-encoded.
                  let cgImage = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { throw BuildError.unreadablePage }
            let height = (pageWidth * CGFloat(cgImage.height) / CGFloat(max(cgImage.width, 1))).rounded()
            let lines = recognizesText ? recognizeLines(in: cgImage) : []
            pages.append(Page(image: cgImage, size: CGSize(width: pageWidth, height: height), lines: lines))
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pages[0].size))
        return renderer.pdfData { context in
            for page in pages {
                let bounds = CGRect(origin: .zero, size: page.size)
                context.beginPage(withBounds: bounds, pageInfo: [:])
                let cg = context.cgContext
                cg.saveGState()
                // UIKit's PDF context is flipped; draw in PDF's own bottom-left coordinates, as Vision's boxes are.
                cg.translateBy(x: 0, y: bounds.height)
                cg.scaleBy(x: 1, y: -1)
                cg.draw(page.image, in: bounds)
                for line in page.lines {
                    drawInvisible(line, pageSize: page.size, in: cg)
                }
                cg.restoreGState()
            }
        }
    }

    /// Upright and scaled down to `maxPixelSide`, as a JPEG.
    private static func pageJPEG(_ image: UIImage) -> Data? {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let factor = min(1, maxPixelSide / max(pixelSize.width, pixelSize.height))
        let target = CGSize(width: (pixelSize.width * factor).rounded(), height: (pixelSize.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return upright.jpegData(compressionQuality: jpegQuality)
    }

    /// The page's lines of text, best guess each. A page Vision can't read just has none.
    static func recognizeLines(in image: CGImage) -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string,
                  !text.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            return RecognizedLine(text: text, box: observation.boundingBox)
        }
    }

    /// Writes `line` in invisible text (render mode 3), stretched to fill its box, so a selection covers the word
    /// on the picture.
    private static func drawInvisible(_ line: RecognizedLine, pageSize: CGSize, in cg: CGContext) {
        let box = CGRect(
            x: line.box.minX * pageSize.width,
            y: line.box.minY * pageSize.height,
            width: line.box.width * pageSize.width,
            height: line.box.height * pageSize.height
        )
        guard box.width > 1, box.height > 1 else { return }
        let font = CTFontCreateWithName("Helvetica" as CFString, box.height, nil)
        let attributed = NSAttributedString(string: line.text, attributes: [.font: font])
        let ctLine = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, nil))
        guard width > 0, ascent + descent > 0 else { return }
        cg.saveGState()
        cg.setTextDrawingMode(.invisible)
        cg.textMatrix = .identity
        cg.translateBy(x: box.minX, y: box.minY)
        cg.scaleBy(x: box.width / width, y: box.height / (ascent + descent))
        cg.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(ctLine, cg)
        cg.restoreGState()
    }
}
