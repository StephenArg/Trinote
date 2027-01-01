import UIKit

/// A handwriting note as a file to share or print, as Trilium's export draws it: the sheets of a note with pages, up to
/// the last one used, or everything on a canvas without bounds; on white paper with its lines, in the light theme's
/// ink, and without the boxes that show other notes.
@MainActor
struct InkExport {
    /// The gap between two pages of a picture.
    static let pageGap: CGFloat = 16
    /// Around the content of a canvas without bounds, as around the saved picture.
    private static let canvasMargin: CGFloat = 16
    /// A picture has two pixels per unit, or fewer to stay within what every app opens.
    private static let pictureScale: CGFloat = 2
    private static let maxPixels: CGFloat = 38_000_000
    private static let maxPixelSide: CGFloat = 16_000

    private let scene: InkScene
    /// The part of the note each page shows; empty for a canvas with nothing on it.
    let pages: [CGRect]

    init(document: InkDocument, assets: InkAssetStore) {
        scene = InkScene(document: document, assets: assets, appearance: InkAppearance(isDark: false))
        switch document.layout {
        case .infinite:
            pages = scene.contentBounds.map { [$0.insetBy(dx: -Self.canvasMargin, dy: -Self.canvasMargin)] } ?? []
        case .pages:
            let layout = document.pages
            let used = scene.contentBounds.flatMap { $0.maxY >= 0 ? layout.index(at: $0.maxY) + 1 : nil } ?? 0
            pages = (0..<max(used, document.sheets.count, 1)).map { layout.sheetRect($0) }
        }
    }

    private static let options = InkScene.Options(drawsPaper: true, drawsNoteBoxes: false, drawsPagesAtFullSize: true)

    private var width: CGFloat { pages.map(\.width).max() ?? 0 }
    private var height: CGFloat { pages.map(\.height).reduce(0, +) + Self.pageGap * CGFloat(max(0, pages.count - 1)) }

    /// Each page with where it lies in a picture of them all, one under another and centred.
    private var stacked: [(page: CGRect, place: CGRect)] {
        var y: CGFloat = 0
        return pages.map { page in
            defer { y += page.height + Self.pageGap }
            return (page, CGRect(x: (width - page.width) / 2, y: y, width: page.width, height: page.height))
        }
    }

    /// One page each, of the size of its sheet, with sharp ink and text.
    func pdf(title: String) -> Data? {
        guard let first = pages.first else { return nil }
        // The world's units are CSS pixels, 96 to the inch; a PDF's are points, 72.
        let points: CGFloat = 72.0 / 96
        func bounds(_ page: CGRect) -> CGRect { CGRect(x: 0, y: 0, width: page.width * points, height: page.height * points) }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title]
        return UIGraphicsPDFRenderer(bounds: bounds(first), format: format).pdfData { renderer in
            for page in pages {
                renderer.beginPage(withBounds: bounds(page), pageInfo: [:])
                draw(page, in: renderer.cgContext, scale: points)
            }
        }
    }

    func png() -> Data? {
        guard !pages.isEmpty else { return nil }
        let scale = min(Self.pictureScale, Self.maxPixelSide / max(width, height), (Self.maxPixels / (width * height)).squareRoot())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: (width * scale).rounded(.up), height: (height * scale).rounded(.up))
        return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            let context = renderer.cgContext
            for (page, place) in stacked {
                context.saveGState()
                context.translateBy(x: place.minX * scale, y: place.minY * scale)
                draw(page, in: context, scale: scale)
                context.restoreGState()
            }
        }
    }

    private func draw(_ page: CGRect, in context: CGContext, scale: CGFloat) {
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -page.minX, y: -page.minY)
        context.clip(to: page)
        scene.draw(in: context, dirty: page, hairline: 1, options: Self.options)
        context.restoreGState()
    }

    // MARK: SVG

    /// The pages one under another, the ink as shapes, text as text, and pictures inside the file.
    func svg() -> String? {
        guard !pages.isEmpty else { return nil }
        var text = "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(Self.number(width))\" height=\"\(Self.number(height))\" viewBox=\"0 0 \(Self.number(width)) \(Self.number(height))\">"
        // A picture on several sheets is in the file once.
        var pictures: [String: String] = [:]
        var definitions = ""
        func reference(_ image: CGImage, of picture: InkScene.Picture) -> String? {
            // A page's picture may be gone by the next page, and another then lie at its address.
            let key = picture.page?.identifier ?? "\(ObjectIdentifier(image))"
            if let id = pictures[key] { return id }
            guard let png = UIImage(cgImage: image).pngData() else { return nil }
            let id = "picture-\(pictures.count + 1)"
            pictures[key] = id
            definitions += "<image id=\"\(id)\" width=\"\(image.width)\" height=\"\(image.height)\" xlink:href=\"data:image/png;base64,\(png.base64EncodedString())\"/>"
            return id
        }
        var body = ""
        for (index, item) in stacked.enumerated() {
            let page = item.page
            body += "<svg x=\"\(Self.number(item.place.minX))\" y=\"\(Self.number(item.place.minY))\" width=\"\(Self.number(page.width))\" height=\"\(Self.number(page.height))\" viewBox=\"\(Self.numbers(page))\" style=\"isolation:isolate\">"
            body += "<rect \(Self.attributes(page)) fill=\"#fff\"/>"
            body += paper(on: page)
            for (number, picture) in (scene.pdfPages + scene.pictures).enumerated() where picture.bounds.intersects(page) {
                guard let image = picture.image ?? picture.page?.image(isDark: false), let id = reference(image, of: picture) else { continue }
                body += element(picture, image: image, id: id, clipID: "crop-\(index + 1)-\(number + 1)")
            }
            for shape in scene.shapes where shape.bounds.intersects(page) {
                let color = shape.color.map { InkColor.adapted($0, isDark: false) }.flatMap(InkColor.cgColor)
                body += "<path d=\"\(Self.pathData(shape.path))\" fill=\"\(Self.hex(color))\""
                if shape.isHighlighter { body += " fill-opacity=\"\(Self.number(InkFormat.highlighterAlpha))\" style=\"mix-blend-mode:darken\"" }
                body += "/>"
            }
            for box in scene.texts where box.shape.bounds.intersects(page) { body += element(box) }
            body += "</svg>"
        }
        if !definitions.isEmpty { text += "<defs>\(definitions)</defs>" }
        return text + body + "</svg>"
    }

    private func paper(on page: CGRect) -> String {
        let isSheet = scene.layout == .pages
        let pattern = scene.pattern(clip: page, origin: isSheet ? page.origin : .zero, sheet: isSheet ? page.size : nil, hairline: 1)
        return pattern.pieces.map { piece in
            let color = Self.hex(piece.color), alpha = Self.number(piece.color.alpha)
            let paint = piece.lineWidth.map { "fill=\"none\" stroke=\"\(color)\" stroke-opacity=\"\(alpha)\" stroke-width=\"\(Self.number($0))\"" }
                ?? "fill=\"\(color)\" fill-opacity=\"\(alpha)\""
            return "<path d=\"\(Self.pathData(piece.path))\" \(paint)/>"
        }.joined()
    }

    private func element(_ picture: InkScene.Picture, image: CGImage, id: String, clipID: String) -> String {
        let rect = picture.wholeRect ?? picture.shape.rect
        let scale = "matrix(\(Self.precise(rect.width / CGFloat(image.width))) 0 0 \(Self.precise(rect.height / CGFloat(image.height))) \(Self.number(rect.minX)) \(Self.number(rect.minY)))"
        let use = "<use href=\"#\(id)\" xlink:href=\"#\(id)\" transform=\"\(scale)\"/>"
        guard picture.wholeRect != nil else { return "<g\(Self.turn(picture.shape))>\(use)</g>" }
        return "<g\(Self.turn(picture.shape))><clipPath id=\"\(clipID)\"><rect \(Self.attributes(picture.shape.rect))/></clipPath><g clip-path=\"url(#\(clipID))\">\(use)</g></g>"
    }

    /// The box's text, written anew from the runs it is drawn in: none of the note's own HTML ends up in the file.
    private func element(_ box: InkScene.Text) -> String {
        var runs = ""
        let whole = NSRange(location: 0, length: box.string.length)
        box.string.enumerateAttributes(in: whole) { attributes, range, _ in
            var styles: [String] = []
            if let font = attributes[.font] as? UIFont {
                styles.append("font-size:\(Self.number(font.pointSize))px")
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.traitBold) { styles.append("font-weight:bold") }
                if traits.contains(.traitItalic) { styles.append("font-style:italic") }
                if traits.contains(.traitMonoSpace) { styles.append("font-family:monospace") }
            }
            if let color = attributes[.foregroundColor] as? UIColor { styles.append("color:\(Self.hex(color.cgColor))") }
            var lines: [String] = []
            if (attributes[.underlineStyle] as? Int ?? 0) != 0 { lines.append("underline") }
            if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { lines.append("line-through") }
            if !lines.isEmpty { styles.append("text-decoration:\(lines.joined(separator: " "))") }
            let text = (box.string.string as NSString).substring(with: range).replacingOccurrences(of: "\u{2028}", with: "\n")
            runs += "<span style=\"\(styles.joined(separator: ";"))\">\(Self.escaped(text))</span>"
        }
        // Another font may need more room than the one the box was measured with.
        let rect = CGRect(x: box.rect.minX, y: box.rect.minY, width: box.rect.width, height: box.rect.height * 1.5 + 20)
        return "<foreignObject \(Self.attributes(rect))\(Self.turn(box.shape))><div xmlns=\"http://www.w3.org/1999/xhtml\" style=\"font-family:system-ui,sans-serif;white-space:pre-wrap;overflow-wrap:break-word\">\(runs)</div></foreignObject>"
    }

    private static func turn(_ shape: InkTurnedRect) -> String {
        shape.rotation == 0 ? "" : " transform=\"rotate(\(precise(shape.rotation)) \(number(shape.pivot.x)) \(number(shape.pivot.y)))\""
    }

    private static func attributes(_ rect: CGRect) -> String {
        "x=\"\(number(rect.minX))\" y=\"\(number(rect.minY))\" width=\"\(number(rect.width))\" height=\"\(number(rect.height))\""
    }

    private static func numbers(_ rect: CGRect) -> String {
        [rect.minX, rect.minY, rect.width, rect.height].map(number).joined(separator: " ")
    }

    nonisolated static func pathData(_ path: CGPath) -> String {
        var data = ""
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            func points(_ count: Int) -> String {
                (0..<count).map { "\(number(element.points[$0].x)) \(number(element.points[$0].y))" }.joined(separator: " ")
            }
            switch element.type {
            case .moveToPoint: data += "M" + points(1)
            case .addLineToPoint: data += "L" + points(1)
            case .addQuadCurveToPoint: data += "Q" + points(2)
            case .addCurveToPoint: data += "C" + points(3)
            case .closeSubpath: data += "Z"
            @unknown default: break
            }
        }
        return data
    }

    private static func hex(_ color: CGColor?) -> String {
        guard let color = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let parts = color.components, parts.count >= 3 else { return "#000000" }
        return "#" + parts.prefix(3).map { String(format: "%02x", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    private static func escaped(_ text: String) -> String {
        text.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\n" || $0 == "\t" }.map(String.init).joined()
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Two decimals, a hundredth of a pixel, and no more digits than needed.
    nonisolated static func number(_ value: CGFloat) -> String {
        let hundredths = (value * 100).rounded()
        guard hundredths.isFinite, abs(hundredths) < 1e15 else { return "0" }
        let whole = Int64(hundredths)
        if whole % 100 == 0 { return String(whole / 100) }
        let sign = whole < 0 ? "-" : ""
        let magnitude = abs(whole)
        let fraction = magnitude % 100
        return "\(sign)\(magnitude / 100)." + (fraction % 10 == 0 ? String(fraction / 10) : (fraction < 10 ? "0\(fraction)" : String(fraction)))
    }

    private static func precise(_ value: CGFloat) -> String { String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), Double(value)) }
}
