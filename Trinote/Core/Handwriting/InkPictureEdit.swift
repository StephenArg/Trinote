import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A picture on a handwriting note turned by quarter turns and cut down to a part of it. A picture in Trilium's
/// handwriting format is a URL and a rectangle, with no turn or crop of its own, so an edit is saved as a new
/// picture: the pixels turned and cut, uploaded as an attachment of the note, in place of the old one, which Trilium
/// erases once the note no longer uses it.
struct InkPictureEdit: Equatable, Sendable {
    /// What a drag in the crop screen moves: a corner, an edge, or the whole frame.
    enum CropHandle: Equatable, Sendable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, middle
    }

    /// The picture as it came, the whole of it kept.
    static let wholePicture = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The longest side of an edited picture, in pixels: sharp when zoomed in, and small enough to upload. A larger
    /// photo comes out at this size.
    static let maxPixelSide: CGFloat = 4096

    /// Quarter turns to the right, from 0 to 3.
    private(set) var quarterTurns: Int
    /// The part kept, as fractions of the turned picture's width and height.
    var crop: CGRect

    init(quarterTurns: Int = 0, crop: CGRect = InkPictureEdit.wholePicture) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.crop = crop
    }

    var isUnchanged: Bool {
        quarterTurns == 0 && Self.isWhole(crop)
    }

    /// Whether the turned picture lies on its side, its width and height swapped.
    var isSideways: Bool { quarterTurns % 2 == 1 }

    private static func isWhole(_ crop: CGRect) -> Bool {
        let tolerance = 1e-4
        return abs(crop.minX) < tolerance && abs(crop.minY) < tolerance
            && abs(crop.width - 1) < tolerance && abs(crop.height - 1) < tolerance
    }

    // MARK: Turning

    /// Turns the picture a quarter turn to the right; the part kept turns with it.
    mutating func turnRight() {
        crop = Self.turnedRight(crop)
        quarterTurns = (quarterTurns + 1) % 4
    }

    /// Turns the picture a quarter turn to the left; the part kept turns with it.
    mutating func turnLeft() {
        crop = Self.turnedLeft(crop)
        quarterTurns = (quarterTurns + 3) % 4
    }

    /// A part of a picture (in fractions) once the picture is turned a quarter turn to the right: a point `(u, v)`
    /// goes to `(1 - v, u)`.
    static func turnedRight(_ rect: CGRect) -> CGRect {
        CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
    }

    /// A part of a picture (in fractions) once the picture is turned a quarter turn to the left: a point `(u, v)`
    /// goes to `(v, 1 - u)`.
    static func turnedLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
    }

    /// The part kept, as fractions of the picture before it is turned.
    var sourceCrop: CGRect {
        var rect = crop
        for _ in 0..<quarterTurns { rect = Self.turnedLeft(rect) }
        return rect
    }

    /// A picture's size once turned.
    func turnedSize(_ size: CGSize) -> CGSize {
        isSideways ? CGSize(width: size.height, height: size.width) : size
    }

    /// Where the edited picture lies on the paper, from where the picture lies: turned about its middle, then cut
    /// down, so the part kept stays where it was.
    func worldRect(from rect: CGRect) -> CGRect {
        let turned = isSideways
            ? CGRect(x: rect.midX - rect.height / 2, y: rect.midY - rect.width / 2, width: rect.height, height: rect.width)
            : rect
        return CGRect(
            x: turned.minX + crop.minX * turned.width,
            y: turned.minY + crop.minY * turned.height,
            width: crop.width * turned.width,
            height: crop.height * turned.height
        )
    }

    // MARK: Cropping

    /// The part kept after `handle` is dragged by `delta` (fractions of the turned picture) from `start`. An edge or
    /// a corner stays on the picture and no nearer the opposite side than `minSize`; the middle moves the whole
    /// part, kept on the picture.
    static func dragged(_ start: CGRect, handle: CropHandle, by delta: CGSize, minSize: CGSize) -> CGRect {
        if handle == .middle {
            let dx = min(max(delta.width, -start.minX), 1 - start.maxX)
            let dy = min(max(delta.height, -start.minY), 1 - start.maxY)
            return start.offsetBy(dx: dx, dy: dy)
        }
        let minWidth = min(minSize.width, start.width)
        let minHeight = min(minSize.height, start.height)
        var minX = start.minX
        var minY = start.minY
        var maxX = start.maxX
        var maxY = start.maxY
        if [.topLeft, .left, .bottomLeft].contains(handle) {
            minX = min(max(0, start.minX + delta.width), maxX - minWidth)
        }
        if [.topRight, .right, .bottomRight].contains(handle) {
            maxX = max(min(1, start.maxX + delta.width), minX + minWidth)
        }
        if [.topLeft, .top, .topRight].contains(handle) {
            minY = min(max(0, start.minY + delta.height), maxY - minHeight)
        }
        if [.bottomLeft, .bottom, .bottomRight].contains(handle) {
            maxY = max(min(1, start.maxY + delta.height), minY + minHeight)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// What a touch at `point` takes hold of, with the frame at `frame` (both in screen points): a corner within
    /// `reach`, else an edge within `reach`, else the frame itself from inside it; `nil` elsewhere.
    static func handle(at point: CGPoint, frame: CGRect, reach: CGFloat) -> CropHandle? {
        let corners: [(CropHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: frame.minX, y: frame.minY)), (.topRight, CGPoint(x: frame.maxX, y: frame.minY)),
            (.bottomLeft, CGPoint(x: frame.minX, y: frame.maxY)), (.bottomRight, CGPoint(x: frame.maxX, y: frame.maxY)),
        ]
        let nearest = corners.min { hypot($0.1.x - point.x, $0.1.y - point.y) < hypot($1.1.x - point.x, $1.1.y - point.y) }
        if let nearest, hypot(nearest.1.x - point.x, nearest.1.y - point.y) <= reach { return nearest.0 }
        let withinX = point.x >= frame.minX - reach && point.x <= frame.maxX + reach
        let withinY = point.y >= frame.minY - reach && point.y <= frame.maxY + reach
        // An edge of a small frame is reached from inside it only within a third of its size.
        let inwardX = min(reach, frame.width / 3)
        let inwardY = min(reach, frame.height / 3)
        if withinX, point.y >= frame.minY - reach, point.y <= frame.minY + inwardY { return .top }
        if withinX, point.y <= frame.maxY + reach, point.y >= frame.maxY - inwardY { return .bottom }
        if withinY, point.x >= frame.minX - reach, point.x <= frame.minX + inwardX { return .left }
        if withinY, point.x <= frame.maxX + reach, point.x >= frame.maxX - inwardX { return .right }
        return frame.contains(point) ? .middle : nil
    }

    // MARK: Pixels

    /// `image`, upright, with this edit: the part kept cut out and turned. `nil` when that part is under a pixel.
    func apply(to image: CGImage) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let source = sourceCrop
        let pixels = CGRect(x: source.minX * width, y: source.minY * height, width: source.width * width, height: source.height * height)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1, let cut = image.cropping(to: pixels) else { return nil }
        guard quarterTurns != 0 else { return cut }
        let cutSize = CGSize(width: cut.width, height: cut.height)
        let size = turnedSize(cutSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !Self.hasAlpha(cut)
        format.preferredRange = .standard
        let turned = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let graphics = context.cgContext
            graphics.translateBy(x: size.width / 2, y: size.height / 2)
            // UIKit's y axis points down, so a positive angle turns to the right.
            graphics.rotate(by: CGFloat(quarterTurns) * .pi / 2)
            UIImage(cgImage: cut).draw(in: CGRect(x: -cutSize.width / 2, y: -cutSize.height / 2, width: cutSize.width, height: cutSize.height))
        }
        return turned.cgImage
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// A picture's file as an upright image to edit, at most `maxPixelSide` across, with the turn its EXIF data
    /// notes applied; `nil` for a file ImageIO can't read, such as an SVG.
    static func editableImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// An edited picture, ready to upload and to draw.
    struct Rendered: @unchecked Sendable {
        /// The file to upload, and its type and name.
        let file: Data
        let mime: String
        let filename: String
        /// The picture to draw, at most `maxDisplaySide` across.
        let picture: CGImage
    }

    /// The edited picture from the picture's file (`originalData`), or, when that can't be read (an SVG, or a file
    /// not at hand), from the picture as drawn (`fallback`). A photo stays a JPEG; anything else becomes a PNG,
    /// which keeps sharp edges and see-through parts. It keeps the picture's name, with the extension of its type.
    static func render(
        _ edit: InkPictureEdit,
        originalData: Data?,
        fallback: CGImage?,
        originalName: String,
        maxDisplaySide: CGFloat
    ) -> Rendered? {
        let decoded = originalData.flatMap(editableImage(from:))
        guard let source = decoded ?? fallback, let edited = edit.apply(to: source) else { return nil }
        let isPhoto = decoded != nil && originalData.map(isPhotoFile) == true && !hasAlpha(edited)
        let image = UIImage(cgImage: edited)
        guard let file = isPhoto ? image.jpegData(compressionQuality: 0.9) : image.pngData() else { return nil }
        return Rendered(
            file: file,
            mime: isPhoto ? "image/jpeg" : "image/png",
            filename: filename(basedOn: originalName, extension: isPhoto ? "jpg" : "png"),
            picture: downscaled(edited, maxSide: maxDisplaySide)
        )
    }

    /// Whether a file is a photo: a JPEG or a HEIC.
    static func isPhotoFile(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier) else { return false }
        return type.conforms(to: .jpeg) || type.conforms(to: .heic) || type.conforms(to: .heif)
    }

    /// `name` with its extension replaced by `pathExtension`, or "Picture" with it when `name` has nothing else.
    static func filename(basedOn name: String, extension pathExtension: String) -> String {
        let base = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "Picture" : base) + "." + pathExtension
    }

    private static func downscaled(_ image: CGImage, maxSide: CGFloat) -> CGImage {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > maxSide else { return image }
        let scale = maxSide / longest
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !hasAlpha(image)
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage ?? image
    }
}
