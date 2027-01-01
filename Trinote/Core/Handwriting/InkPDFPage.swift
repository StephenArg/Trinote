import PDFKit
import UIKit

/// A PDF whose pages lie on the sheets of a handwriting note. Opening one draws nothing: a manual can have hundreds of
/// pages, and each takes about 16 MB once drawn.
final class InkPDFFile: @unchecked Sendable {
    fileprivate let id = UUID().uuidString
    private let document: PDFDocument
    /// PDFKit draws one page of a document at a time, and the tiles of a note are drawn on several threads.
    private let drawing = NSLock()
    /// The size of each page as it is shown, turned pages turned, in points. Read once: every scene asks for them.
    private let sizes: [CGSize]

    init(document: PDFDocument) {
        self.document = document
        sizes = (0..<document.pageCount).map { document.page(at: $0).map(Self.shownSize(of:)) ?? .zero }
    }

    /// `nil` for a page the PDF doesn't have.
    func page(_ index: Int) -> InkPDFPage? {
        guard sizes.indices.contains(index), sizes[index].width > 0, sizes[index].height > 0 else { return nil }
        return InkPDFPage(file: self, index: index, size: sizes[index])
    }

    static func shownSize(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .mediaBox).size
        return (page.rotation / 90) % 2 != 0 ? CGSize(width: size.height, height: size.width) : size
    }

    /// The page on white, `longestSide` pixels long, from `cached` when another thread has drawn it meanwhile.
    fileprivate func draw(_ index: Int, longestSide: CGFloat, cached: () -> CGImage?, keep: (CGImage) -> CGImage) -> CGImage? {
        drawing.withLock {
            if let image = cached() { return image }
            guard let page = document.page(at: index) else { return nil }
            let scale = longestSide / max(sizes[index].width, sizes[index].height)
            let width = max(1, Int((sizes[index].width * scale).rounded()))
            let height = max(1, Int((sizes[index].height * scale).rounded()))
            return autoreleasepool {
                guard let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return nil }
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.interpolationQuality = .high
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
                return context.makeImage().map(keep)
            }
        }
    }
}

/// One page of a PDF on a note's sheet, drawn when something first shows it (Trilium's `ink_pdf.ts`), on whichever
/// thread that is. Its picture is kept only while there is room for it.
struct InkPDFPage: Sendable {
    private let file: InkPDFFile
    private let index: Int
    /// As the page is shown, in points.
    let size: CGSize

    fileprivate init(file: InkPDFFile, index: Int, size: CGSize) {
        self.file = file
        self.index = index
        self.size = size
    }

    /// The longest side of a page's picture, in pixels, by how large the page is shown. The last is Trilium's
    /// `MAX_PAGE_PIXELS`: a page is never drawn larger, however far the note is zoomed in.
    static let pixelSteps: [CGFloat] = [600, 1200, 2400]
    /// How much a picture is stretched before a larger one is drawn (Trilium's `SHARPEN_FACTOR`).
    private static let maxStretch: CGFloat = 1.3
    /// What the pictures of all pages hold together, in bytes: four to five pages at their largest (Trilium's
    /// `MAX_CACHED_PIXELS`), or every page on screen when the note is zoomed out.
    static let maxKeptBytes = 20_000_000 * 4

    /// Shared by every note, so several open ones stay within the same room.
    nonisolated(unsafe) private static let pictures: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = maxKeptBytes
        return cache
    }()

    /// The same for every use of the page, and for no other page.
    var identifier: String { "\(file.id)#\(index)" }

    static func pixelStep(for pixels: CGFloat) -> CGFloat {
        pixelSteps.first { $0 * maxStretch >= pixels } ?? pixelSteps[pixelSteps.count - 1]
    }

    /// The page for showing at `pixels` along its longest side, or at its largest. `isDark` gives it as Trilium shows
    /// it in a dark theme.
    func image(isDark: Bool, pixels: CGFloat = .infinity) -> CGImage? {
        let step = Self.pixelStep(for: pixels)
        if let kept = kept(isDark: isDark, step: step) { return kept }
        return file.draw(index, longestSide: step, cached: { kept(isDark: isDark, step: step) }, keep: { image in
            // Only the picture that is shown is kept, not the light one a dark one is made from.
            let shown = isDark ? InkAssetStore.darkened(image) ?? image : image
            Self.pictures.setObject(shown, forKey: key(isDark: isDark, step: step), cost: shown.bytesPerRow * shown.height)
            return shown
        })
    }

    /// The page's picture if it has been drawn and still has room.
    func kept(isDark: Bool, step: CGFloat) -> CGImage? {
        Self.pictures.object(forKey: key(isDark: isDark, step: step))
    }

    private func key(isDark: Bool, step: CGFloat) -> NSString {
        "\(identifier)#\(Int(step))#\(isDark)" as NSString
    }
}
