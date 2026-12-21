import CoreImage
import PDFKit
import UIKit

/// The colours a handwriting note is drawn in. Trilium uses the theme's text colour for ink without a colour of its
/// own and its background for the paper; these are its light theme's and its dark theme's.
struct InkAppearance: Equatable, Sendable {
    var isDark: Bool

    var paper: CGColor {
        isDark ? CGColor(srgbRed: 0x1c / 255.0, green: 0x1c / 255.0, blue: 0x1e / 255.0, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }
    var text: CGColor {
        isDark ? CGColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1) : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    }
    func text(alpha: CGFloat) -> CGColor { text.copy(alpha: alpha) ?? text }
}

/// The pictures a handwriting note shows, once loaded: its images by attachment, and the PDF pages that lie on its
/// sheets by PDF and page. A PDF page is the paper written on, so it is also kept as Trilium shows it in a dark theme
/// (`invert(93%) hue-rotate(180deg)`), where the ink turns light. An image is drawn as it is in either theme: Trilium
/// darkens images too, which turns a photo into its negative.
final class InkAssetStore {
    private var images: [String: CGImage] = [:]
    private var pdfPages: [InkSheetSpec.PDFSource: CGImage] = [:]
    private var darkPDFPages: [InkSheetSpec.PDFSource: CGImage] = [:]
    private var textCache: [String: NSAttributedString] = [:]
    /// The shape of each stroke by the stroke as saved: one moved or restyled is saved anew and so gets a new shape.
    private var paths: [String: CGPath] = [:]

    func setImage(_ image: CGImage, attachmentId: String) {
        images[attachmentId] = image
    }

    func setPDFPage(_ image: CGImage, source: InkSheetSpec.PDFSource) {
        pdfPages[source] = image
        darkPDFPages[source] = nil
    }

    func image(attachmentId: String) -> CGImage? {
        images[attachmentId]
    }

    func pdfPage(_ source: InkSheetSpec.PDFSource, isDark: Bool) -> CGImage? {
        guard let image = pdfPages[source] else { return nil }
        guard isDark else { return image }
        if let dark = darkPDFPages[source] { return dark }
        let dark = Self.darkened(image) ?? image
        darkPDFPages[source] = dark
        return dark
    }

    func path(for stroke: InkStroke, saved: String) -> CGPath {
        if let path = paths[saved] { return path }
        let path = InkStrokeOutline.path(for: stroke)
        // A long session would keep every shape it ever drew; past this many it starts again.
        if paths.count > 20000 { paths.removeAll() }
        paths[saved] = path
        return path
    }

    /// A text box's HTML as text to draw. Read on the main thread, where HTML is parsed.
    func text(html: String, fontSize: Double?, color: CGColor) -> NSAttributedString {
        let components = color.components ?? [0, 0, 0, 1]
        let key = "\(fontSize ?? -1)|\(components)|\(html)"
        if let cached = textCache[key] { return cached }
        let string = Self.attributedText(html: html, fontSize: fontSize, color: color)
        textCache[key] = string
        return string
    }

    private static let filterContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// Trilium's dark-theme PDF page: each channel inverted by 93 %, then the hue turned half-way round, which keeps
    /// a page's colours while its white paper goes dark.
    static func darkened(_ image: CGImage) -> CGImage? {
        guard let filter = CIFilter(name: "CIColorMatrix") else { return nil }
        let input = CIImage(cgImage: image)
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: -0.86 * -0.574, y: -0.86 * 1.43, z: -0.86 * 0.144, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: -0.86 * 0.426, y: -0.86 * 0.43, z: -0.86 * 0.144, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: -0.86 * 0.426, y: -0.86 * 1.43, z: -0.86 * -0.856, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: 0.93, y: 0.93, z: 0.93, w: 0), forKey: "inputBiasVector")
        guard let output = filter.outputImage else { return nil }
        return filterContext.createCGImage(output, from: input.extent)
    }

    private static let formula = try! NSRegularExpression(
        pattern: #"<span[^>]*class="[^"]*math-tex[^"]*"[^>]*>\s*\\[(\[]([\s\S]*?)\\[)\]]\s*</span>"#
    )
    private static let texWrapper = try! NSRegularExpression(pattern: #"\\(?:text|mathrm|mathbf|mathit|operatorname)\s*\{([^{}]*)\}"#)
    private static let texSymbols: [(String, String)] = [
        ("\\cdot", "·"), ("\\times", "×"), ("\\div", "÷"), ("\\pm", "±"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"),
        ("\\approx", "≈"), ("\\Rightarrow", "⇒"), ("\\rightarrow", "→"), ("\\to", "→"), ("\\perp", "⊥"), ("\\subset", "⊂"),
        ("\\triangle", "△"), ("\\angle", "∠"), ("\\sqrt", "√"), ("\\pi", "π"), ("\\infty", "∞"), ("\\,", " "), ("\\;", " "),
        ("\\!", ""), ("\\ ", " "), ("\\\\", " "),
    ]

    /// A text box's formulas as text that reads: Trilium saves each as TeX (`<span class="math-tex">\(VO = \text{8 cm}\)</span>`)
    /// and draws it with KaTeX. Here the markers go, `\text{…}` gives its text and common symbols their signs; what
    /// is left of the TeX shows as written, in italics.
    static func readableFormulas(in html: String) -> String {
        guard html.contains("math-tex") else { return html }
        let ns = html as NSString
        var result = ""
        var cursor = 0
        for match in formula.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            var tex = ns.substring(with: match.range(at: 1))
            for _ in 0..<3 {
                let range = NSRange(location: 0, length: (tex as NSString).length)
                tex = texWrapper.stringByReplacingMatches(in: tex, range: range, withTemplate: "$1")
            }
            for (symbol, sign) in texSymbols { tex = tex.replacingOccurrences(of: symbol, with: sign) }
            result += "<i>\(tex.trimmingCharacters(in: .whitespaces))</i>"
        }
        return result + ns.substring(from: cursor)
    }

    /// The reader's text-note font size and line height stand in for a box without a size of its own: Trilium's
    /// stock 17.6 px at 1.5; a box with a size has lines 1.25 apart and no space between paragraphs.
    static func attributedText(html: String, fontSize: Double?, color: CGColor) -> NSAttributedString {
        let size = fontSize ?? 17.6
        let lineHeight = fontSize == nil ? 1.5 : 1.25
        let components = color.components ?? [0, 0, 0, 1]
        let rgb = components.count >= 3 ? components : [components[0], components[0], components[0], 1]
        let css = "rgb(\(Int(rgb[0] * 255)),\(Int(rgb[1] * 255)),\(Int(rgb[2] * 255)))"
        let page = """
        <html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system; font-size: \(size)px; line-height: \(lineHeight); color: \(css); margin: 0; }
        p { margin: \(fontSize == nil ? "0 0 0.6em" : "0"); }
        body > :last-child { margin-bottom: 0; }
        </style></head><body>\(readableFormulas(in: html))</body></html>
        """
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        guard let data = page.data(using: .utf8),
              let parsed = try? NSMutableAttributedString(data: data, options: options, documentAttributes: nil) else {
            return NSAttributedString(string: NotePlainText.fromHTML(html), attributes: [
                .font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor(cgColor: color),
            ])
        }
        // The parser ends every paragraph with a line break, which would add an empty line under the last one.
        while parsed.string.hasSuffix("\n") {
            parsed.deleteCharacters(in: NSRange(location: parsed.length - 1, length: 1))
        }
        return parsed
    }
}

/// A handwriting note ready to draw: every shape worked out, every picture loaded, nothing left to compute. It never
/// changes, so any thread can draw from it; an edit makes a new one.
final class InkScene: @unchecked Sendable {
    struct Shape {
        let path: CGPath
        /// The saved colour; `nil` is ink in the theme's text colour.
        let color: String?
        let isHighlighter: Bool
        let bounds: CGRect
    }

    struct Picture {
        let rect: CGRect
        let image: CGImage?
    }

    struct Text {
        let id: String
        /// Where the text is drawn: inside the box's padding.
        let rect: CGRect
        let string: NSAttributedString
    }

    struct NoteBox {
        let id: String
        let rect: CGRect
        let title: String
    }

    struct Options {
        /// Draws the paper, the sheets and the desk around them. Off for the picture saved with the note.
        var drawsPaper = true
        /// Draws ink as saved, the theme's ink black: the saved picture is darkened by whoever shows it.
        var adaptsColors = true
        /// What is drawn besides the paper: the saved picture draws each part as a layer of its own.
        var parts: Parts = .all
    }

    /// The parts of a note, from the bottom up.
    struct Parts: OptionSet {
        let rawValue: Int
        /// The pages of PDFs that lie on the sheets.
        static let pdfPages = Parts(rawValue: 1 << 0)
        /// The pictures placed on the note.
        static let pictures = Parts(rawValue: 1 << 1)
        /// Strokes, text boxes and note boxes.
        static let ink = Parts(rawValue: 1 << 2)
        static let all: Parts = [.pdfPages, .pictures, .ink]
    }

    let paper: InkDocument.Paper
    let layout: InkDocument.Layout
    let pages: InkPageLayout
    let pageCount: Int
    let appearance: InkAppearance
    let shapes: [Shape]
    let pictures: [Picture]
    let pdfPages: [Picture]
    let texts: [Text]
    let noteBoxes: [NoteBox]
    /// The bounds of everything in the note, `nil` when it holds nothing.
    let contentBounds: CGRect?
    /// Where each text box lies, padding included, by id: its height comes from its text.
    let textBoxFrames: [String: CGRect]

    /// The space left around the sheets, and around the content of a canvas without bounds.
    static let deskMargin: CGFloat = 24

    /// - Parameter excluding: Objects left out, by id: a selection being dragged, which is drawn above the note.
    @MainActor
    init(
        document: InkDocument, assets: InkAssetStore, appearance: InkAppearance, excluding: Set<String> = [],
        noteTitle: (String) -> String? = { _ in nil }
    ) {
        paper = document.paper
        layout = document.layout
        pages = document.pages
        pageCount = document.pageCount
        self.appearance = appearance

        var shapes: [Shape] = []
        var pictures: [Picture] = []
        var texts: [Text] = []
        var noteBoxes: [NoteBox] = []
        var textBoxFrames: [String: CGRect] = [:]
        // The pieces of one cut highlighter are one shape, at the place of the first.
        var groupIndex: [String: Int] = [:]
        var content: CGRect?
        func include(_ rect: CGRect) { content = content?.union(rect) ?? rect }

        for entry in document.entries {
            if let id = InkDocument.id(of: entry), excluding.contains(id) { continue }
            switch entry.kind {
            case .stroke(let stroke):
                let path = assets.path(for: stroke, saved: entry.raw)
                let bounds = stroke.bounds.rect
                include(bounds)
                if let key = stroke.groupKey {
                    if let index = groupIndex[key] {
                        let joined = CGMutablePath()
                        joined.addPath(shapes[index].path)
                        joined.addPath(path)
                        let existing = shapes[index]
                        shapes[index] = Shape(path: joined, color: existing.color, isHighlighter: true, bounds: existing.bounds.union(bounds))
                        continue
                    }
                    groupIndex[key] = shapes.count
                }
                shapes.append(Shape(path: path, color: stroke.color, isHighlighter: stroke.isHighlighter, bounds: bounds))
            case .image(let image):
                include(image.rect)
                pictures.append(Picture(rect: image.rect, image: assets.image(attachmentId: image.attachmentId)))
            case .text(let text):
                let string = assets.text(html: text.html, fontSize: text.fontSize, color: appearance.text)
                let width = max(1, text.width - 2 * InkFormat.textBoxPaddingX)
                let measured = string.boundingRect(
                    with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
                )
                let rect = CGRect(
                    x: text.x + InkFormat.textBoxPaddingX, y: text.y + InkFormat.textBoxPaddingY, width: width, height: ceil(measured.height)
                )
                let frame = CGRect(x: text.x, y: text.y, width: text.width, height: rect.height + 2 * InkFormat.textBoxPaddingY)
                include(frame)
                textBoxFrames[text.id] = frame
                texts.append(Text(id: text.id, rect: rect, string: string))
            case .note(let note):
                include(note.rect)
                noteBoxes.append(NoteBox(id: note.id, rect: note.rect, title: noteTitle(note.noteId) ?? note.noteId))
            case .opaque:
                break
            }
        }
        self.shapes = shapes
        self.pictures = pictures
        self.texts = texts
        self.noteBoxes = noteBoxes
        self.textBoxFrames = textBoxFrames
        contentBounds = content

        var pdfPages: [Picture] = []
        if document.layout == .pages {
            for (index, sheet) in document.sheets.enumerated() {
                guard let source = sheet.pdf, let image = assets.pdfPage(source, isDark: appearance.isDark) else { continue }
                pdfPages.append(Picture(rect: Self.fit(CGSize(width: image.width, height: image.height), in: document.pages.sheetRect(index)), image: image))
            }
        }
        self.pdfPages = pdfPages
    }

    /// A PDF page on its sheet: as large as fits, at the top, centred across (Trilium's `fitPage`).
    static func fit(_ size: CGSize, in sheet: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return sheet }
        let scale = min(sheet.width / size.width, sheet.height / size.height)
        return CGRect(x: sheet.minX + (sheet.width - size.width * scale) / 2, y: sheet.minY, width: size.width * scale, height: size.height * scale)
    }

    /// The part of the world a view shows: every sheet with the desk around them, or a canvas's content with
    /// `canvasMargin` of room on every side (more while writing, so there is somewhere to write).
    func worldRect(canvasMargin: CGFloat = InkScene.deskMargin) -> CGRect {
        switch layout {
        case .pages:
            var rect = pages.sheetRect(0)
            for index in 1..<max(pageCount, 1) { rect = rect.union(pages.sheetRect(index)) }
            // Ink beside the sheets is still the note's.
            if let contentBounds { rect = rect.union(contentBounds.intersection(rect.insetBy(dx: -2000, dy: 0))) }
            return rect.insetBy(dx: -Self.deskMargin, dy: -Self.deskMargin)
        case .infinite:
            let base = contentBounds ?? CGRect(x: 0, y: 0, width: InkFormat.pageWidth, height: 600)
            return base.insetBy(dx: -canvasMargin, dy: -canvasMargin)
        }
    }

    // MARK: Drawing

    /// Draws what lies in `dirty` (world units) into `context`, whose coordinates are world units already.
    /// `hairline` is the width of one screen point there, which the paper's lines keep at any zoom.
    func draw(in context: CGContext, dirty: CGRect, hairline: CGFloat, options: Options = Options()) {
        if options.drawsPaper { drawPaper(in: context, dirty: dirty, hairline: hairline) }

        context.interpolationQuality = .high
        let underInk = (options.parts.contains(.pdfPages) ? pdfPages : []) + (options.parts.contains(.pictures) ? pictures : [])
        for picture in underInk where picture.rect.intersects(dirty) {
            if let image = picture.image {
                // Core Graphics draws images bottom up.
                context.saveGState()
                context.translateBy(x: picture.rect.minX, y: picture.rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: picture.rect.size))
                context.restoreGState()
            } else if options.drawsPaper {
                // Not loaded: Trilium's placeholder, the text colour at 8 %.
                context.setFillColor(appearance.text(alpha: 0.08))
                context.fill(picture.rect)
            }
        }
        guard options.parts.contains(.ink) else { return }

        let autoInk = options.adaptsColors ? appearance.text : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        for shape in shapes where shape.bounds.intersects(dirty) {
            var color = autoInk
            if let saved = shape.color {
                let drawn = options.adaptsColors ? InkColor.adapted(saved, isDark: appearance.isDark) : saved
                color = InkColor.cgColor(drawn) ?? autoInk
            }
            context.setFillColor(color)
            context.setAlpha(shape.isHighlighter ? InkFormat.highlighterAlpha : 1)
            context.addPath(shape.path)
            context.fillPath(using: .winding)
        }
        context.setAlpha(1)

        if options.drawsPaper {
            for box in noteBoxes where box.rect.intersects(dirty) { draw(box, in: context, hairline: hairline) }
        }
        if !texts.isEmpty {
            UIGraphicsPushContext(context)
            for text in texts where text.rect.insetBy(dx: -8, dy: -8).intersects(dirty) {
                text.string.draw(with: text.rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
            UIGraphicsPopContext()
        }
    }

    /// A box showing another note: here its outline and the note's title, where Trilium draws the note itself.
    private func draw(_ box: NoteBox, in context: CGContext, hairline: CGFloat) {
        context.setFillColor(appearance.text(alpha: 0.04))
        context.setStrokeColor(appearance.text(alpha: 0.3))
        context.setLineWidth(hairline)
        let outline = CGPath(roundedRect: box.rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        context.addPath(outline)
        context.drawPath(using: .fillStroke)
        let title = NSAttributedString(string: box.title, attributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor(cgColor: appearance.text(alpha: 0.8)),
        ])
        UIGraphicsPushContext(context)
        title.draw(with: box.rect.insetBy(dx: 12, dy: 10), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        UIGraphicsPopContext()
    }

    // MARK: Paper

    /// The closest the paper's lines or dots come on screen, in points, before they are left out.
    static let minPatternSpacing: CGFloat = 4
    private static let ruledStep: CGFloat = 32
    private static let ruledHeader: CGFloat = 80 * 96 / 72
    private static let ruledFooter: CGFloat = 60 * 96 / 72
    private static let gridStep: CGFloat = 32
    private static let dotStep = CGFloat(InkFormat.pageWidth) / 42
    private static let edgeClearance: CGFloat = 0.5

    private func drawPaper(in context: CGContext, dirty: CGRect, hairline: CGFloat) {
        context.setFillColor(appearance.paper)
        context.fill(dirty)
        guard layout == .pages else {
            drawPattern(in: context, clip: dirty, origin: .zero, sheet: nil, hairline: hairline)
            return
        }
        // The desk around the sheets: the text colour at 6 % over the paper.
        context.setFillColor(appearance.text(alpha: 0.06))
        context.fill(dirty)
        let first = max(0, pages.index(at: dirty.minY))
        guard first < pageCount else { return }
        for index in first..<pageCount {
            let sheet = pages.sheetRect(index)
            if sheet.minY - hairline >= dirty.maxY { break }
            guard sheet.insetBy(dx: -hairline, dy: -hairline).intersects(dirty) else { continue }
            context.setFillColor(appearance.text(alpha: 0.18))
            context.fill(sheet.insetBy(dx: -hairline, dy: -hairline))
            context.setFillColor(appearance.paper)
            context.fill(sheet)
            let clip = sheet.intersection(dirty)
            guard !clip.isEmpty else { continue }
            context.saveGState()
            context.clip(to: clip)
            drawPattern(in: context, clip: clip, origin: sheet.origin, sheet: sheet.size, hairline: hairline)
            context.restoreGState()
        }
    }

    /// The paper's lines in `clip`: measured from each sheet's corner in pages, from the world's origin on a canvas
    /// without bounds. As Trilium draws them (`ink_paper.ts`): rules 32 apart under a header, a 32 grid in pale
    /// blue, or dots on 5 mm squares, none on a sheet's edge.
    private func drawPattern(in context: CGContext, clip: CGRect, origin: CGPoint, sheet: CGSize?, hairline: CGFloat) {
        guard paper != .blank else { return }
        // Zoomed far out the lines would run together into a grey wash, and take long to draw: they go.
        let step: CGFloat = paper == .dots ? Self.dotStep : paper == .grid ? Self.gridStep : Self.ruledStep
        guard step / max(hairline, 0.0001) >= Self.minPatternSpacing else { return }
        func positions(from: CGFloat, to: CGFloat, start: CGFloat, step: CGFloat, lowest: CGFloat, highest: CGFloat) -> [CGFloat] {
            var k = max(((from - hairline - start) / step).rounded(.up), ((lowest - start) / step).rounded(.up))
            var result: [CGFloat] = []
            while start + k * step <= highest {
                let position = start + k * step
                if position >= to { break }
                result.append(position)
                k += 1
                if result.count > 4000 { break }
            }
            return result
        }
        func gridPositions(from: CGFloat, to: CGFloat, length: CGFloat?, step: CGFloat) -> [CGFloat] {
            if let length {
                return positions(from: from, to: to, start: 0, step: step, lowest: Self.edgeClearance, highest: length - Self.edgeClearance)
            }
            return positions(from: from, to: to, start: 0, step: step, lowest: -.infinity, highest: .infinity)
        }
        // Positions are measured from `origin`.
        let local = clip.offsetBy(dx: -origin.x, dy: -origin.y)

        switch paper {
        case .ruled:
            context.setFillColor(appearance.text(alpha: 0.16))
            let rules = sheet.map {
                positions(from: local.minY, to: local.maxY, start: Self.ruledHeader, step: Self.ruledStep, lowest: Self.ruledHeader, highest: $0.height - Self.ruledFooter)
            } ?? positions(from: local.minY, to: local.maxY, start: 0, step: Self.ruledStep, lowest: -.infinity, highest: .infinity)
            for y in rules {
                context.fill(CGRect(x: clip.minX, y: origin.y + y, width: clip.width, height: hairline))
            }
        case .grid:
            context.setFillColor(CGColor(srgbRed: 0, green: 130 / 255.0, blue: 1, alpha: 0.2))
            for y in gridPositions(from: local.minY, to: local.maxY, length: sheet?.height, step: Self.gridStep) {
                context.fill(CGRect(x: clip.minX, y: origin.y + y, width: clip.width, height: hairline))
            }
            for x in gridPositions(from: local.minX, to: local.maxX, length: sheet?.width, step: Self.gridStep) {
                context.fill(CGRect(x: origin.x + x, y: clip.minY, width: hairline, height: clip.height))
            }
        case .dots:
            context.setFillColor(appearance.text(alpha: 0.16))
            let rows = gridPositions(from: local.minY, to: local.maxY, length: sheet?.height, step: Self.dotStep)
            let dot = hairline * 2
            for x in gridPositions(from: local.minX, to: local.maxX, length: sheet?.width, step: Self.dotStep) {
                for y in rows {
                    context.fill(CGRect(x: origin.x + x, y: origin.y + y, width: dot, height: dot))
                }
            }
        case .blank:
            break
        }
    }

    // MARK: Pictures of the note

    /// The note drawn into an image: `worldRect` at `scale` pixels per world unit.
    func image(of worldRect: CGRect, scale: CGFloat, options: Options = Options()) -> UIImage? {
        let size = CGSize(width: (worldRect.width * scale).rounded(.up), height: (worldRect.height * scale).rounded(.up))
        guard size.width >= 1, size.height >= 1, size.width * size.height < 40_000_000 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -worldRect.minX, y: -worldRect.minY)
            draw(in: context, dirty: worldRect, hairline: 1 / scale, options: options)
        }
    }

    /// The class of the layers of the saved picture that a dark theme darkens (Trilium's `THEMED_CLASS`).
    static let themedClass = "handwriting-themed"

    /// The picture Trilium keeps of the note as `handwriting-export.svg`, as its `ink_thumbnail.ts` draws it since
    /// December 2026: the first sheet, or everything on a canvas without bounds with 16 around it, at most 600 by 849
    /// and never enlarged, without the paper. It lies in layers of the same size, from the bottom up: the PDF page,
    /// the pictures, then the ink and the text boxes (on the PDF page's layer when no picture lies between them).
    /// A dark theme darkens the layers of the `handwriting-themed` class and leaves the pictures in their own colours,
    /// as Trilium's editor and Trinote show them. Before, one layer held everything and photos were darkened too.
    func thumbnailSVG() -> String {
        let empty = #"<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0"></svg>"#
        let area: CGRect
        if layout == .pages {
            area = pages.sheetRect(0)
        } else if let contentBounds {
            area = contentBounds.insetBy(dx: -16, dy: -16)
        } else {
            return empty
        }
        let maxWidth: CGFloat = 600
        let maxHeight = (maxWidth * CGFloat(InkFormat.pageHeight) / CGFloat(InkFormat.pageWidth)).rounded()
        let scale = min(1, maxWidth / area.width, maxHeight / area.height)

        let hasPDFPage = pdfPages.contains { $0.image != nil && $0.rect.intersects(area) }
        let hasPictures = pictures.contains { $0.image != nil && $0.rect.intersects(area) }
        var layers: [(parts: Parts, themed: Bool)] = []
        if hasPDFPage { layers.append((hasPictures ? .pdfPages : [.pdfPages, .ink], true)) }
        if hasPictures { layers.append((.pictures, false)) }
        if !hasPDFPage || hasPictures { layers.append((.ink, true)) }

        var width = 0
        var height = 0
        var images = ""
        for layer in layers {
            let options = Options(drawsPaper: false, adaptsColors: false, parts: layer.parts)
            guard let picture = image(of: area, scale: scale, options: options), let png = picture.pngData() else { return empty }
            width = Int(picture.size.width)
            height = Int(picture.size.height)
            let themed = layer.themed ? "class=\"\(Self.themedClass)\" " : ""
            images += "<image \(themed)href=\"data:image/png;base64,\(png.base64EncodedString())\" width=\"\(width)\" height=\"\(height)\"/>"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(width) \(height)\">"
            + "<style>@media (prefers-color-scheme: dark) { .\(Self.themedClass) { filter: invert(93%) hue-rotate(180deg); } }</style>"
            + images + "</svg>"
    }
}
