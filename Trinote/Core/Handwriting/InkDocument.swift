import CoreGraphics
import Foundation

/// The saved content of a Trilium handwriting note (v0.108 and later), as Trilium's `ink_document.ts` reads and writes it
/// (`parseInkDocument`, `serializeInkDocument`) and `packages/commons/src/lib/handwriting.ts` encodes its strokes.
///
/// World units are CSS pixels at 96 dpi, y growing downwards. In the pages layout the first A4 sheet's top-left corner
/// is the origin.
enum InkFormat {
    /// Trilium's `HANDWRITING_FORMAT_VERSION`: the newest this edits. A later one is shown read-only, as it can't tell
    /// what a save would lose.
    static let newestVersion = 4
    /// A note is saved at the lowest version that holds what is on it, as an older Trilium only shows a note of a
    /// version it doesn't know: 2 for most, 3 with something rotated, 4 with a cropped picture (`getSavedVersion`).
    static let baseVersion = 2
    static let rotatedVersion = 3
    static let croppedVersion = 4
    /// The precision of a saved crop, in fractions of the picture.
    static let cropScale = 100_000.0
    static let positionScale = 10.0
    static let pressureScale = 255.0
    static let pageWidth = 794.0
    static let pageHeight = 1123.0
    static let pageGap = 24.0
    /// The widest stroke a note can hold: the highlighter at its largest thickness.
    static let maxStrokeSize = 60.0
    static let defaultSensitivity = 60
    static let highlighterAlpha = 0.5
    /// How much wider than the pen at the same thickness the highlighter draws.
    static let highlighterWidthFactor = 5.0
    static let textBoxPaddingX = 8.0
    static let textBoxPaddingY = 4.0
    /// The size text is shown at in a box without a size of its own: Trilium's stock text-note size.
    static let defaultFontSize = 17.6
    static let fontSizes = 4.0...400.0
    static let minSheetSide = 16.0
    static let maxSheetSide = 20000.0
    static let maxSheets = 10000

    /// JavaScript's `Math.round`: halves go up (−2.5 → −2), which Swift's `.rounded()` doesn't do.
    static func jsRound(_ value: Double) -> Double {
        (value + 0.5).rounded(.down)
    }

    /// The `p` of a saved stroke from flat `x, y, pressure` triples in world units: positions in tenths of a unit,
    /// pressure from 0 to 255, each triple after the first as the difference from the one before.
    static func encodePoints(_ points: [Double]) -> [Int] {
        var encoded: [Int] = []
        encoded.reserveCapacity(points.count)
        var previous = (0, 0, 0)
        var index = 0
        while index + 2 < points.count {
            let current = (
                Int(jsRound(points[index] * positionScale)),
                Int(jsRound(points[index + 1] * positionScale)),
                Int(jsRound(points[index + 2] * pressureScale))
            )
            encoded.append(current.0 - previous.0)
            encoded.append(current.1 - previous.1)
            encoded.append(current.2 - previous.2)
            previous = current
            index += 3
        }
        return encoded
    }

    /// The points of a saved stroke, or `nil` when one of its values is not a finite number.
    static func decodePoints(_ encoded: [Any]) -> [Double]? {
        var points: [Double] = []
        points.reserveCapacity(encoded.count)
        var current = (0.0, 0.0, 0.0)
        var index = 0
        while index + 2 < encoded.count {
            guard let dx = number(encoded[index]), let dy = number(encoded[index + 1]), let dp = number(encoded[index + 2]) else {
                return nil
            }
            current.0 += dx
            current.1 += dy
            current.2 += dp
            guard current.0.isFinite, current.1.isFinite, current.2.isFinite else { return nil }
            points.append(current.0 / positionScale)
            points.append(current.1 / positionScale)
            points.append(current.2 / pressureScale)
            index += 3
        }
        return points
    }

    /// A JSON number that is finite. A boolean is not a number, though Foundation reads both as `NSNumber`.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A new object id, as Trilium's `createObjectId`: ten letters and digits.
    static func newObjectId() -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<10).map { _ in characters[Int.random(in: 0..<characters.count)] })
    }
}

struct InkBounds: Equatable, Sendable {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    var rect: CGRect { CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    init(_ rect: CGRect) {
        self.init(minX: rect.minX, minY: rect.minY, maxX: rect.maxX, maxY: rect.maxY)
    }

    func union(_ other: InkBounds) -> InkBounds {
        InkBounds(minX: min(minX, other.minX), minY: min(minY, other.minY), maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY))
    }

    /// The bounds of a stroke's points, grown by its size on every side (Trilium's `computeBounds`).
    static func ofPoints(_ points: [Double], size: Double) -> InkBounds {
        var bounds = InkBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        var index = 0
        while index + 2 < points.count {
            bounds.minX = min(bounds.minX, points[index])
            bounds.maxX = max(bounds.maxX, points[index])
            bounds.minY = min(bounds.minY, points[index + 1])
            bounds.maxY = max(bounds.maxY, points[index + 1])
            index += 3
        }
        return InkBounds(minX: bounds.minX - size, minY: bounds.minY - size, maxX: bounds.maxX + size, maxY: bounds.maxY + size)
    }
}

/// A pen or highlighter stroke: an object of the note without `o`.
struct InkStroke: Equatable, Sendable {
    var id: String
    var isHighlighter = false
    /// A CSS colour; `nil` is ink in the theme's text colour (Trilium's "auto").
    var color: String?
    /// The width at pressure 0.5, in world units; a highlighter's actual width.
    var size: Double
    /// The pressure was simulated (a finger or a mouse): every point holds 0.5 and the width follows the speed.
    var simulatePressure = false
    /// Pressure sensitivity from 0 to 100; `nil` is the default 60. Unused by a highlighter.
    var sensitivity: Int?
    /// The stroke this is a piece of: a highlighter the partial eraser cut is saved in pieces that share it.
    var group: String?
    /// Flat `x, y, pressure` triples in world units.
    var points: [Double]

    var bounds: InkBounds { InkBounds.ofPoints(points, size: size) }

    /// The pieces of one cut highlighter are filled as one shape, so their overlaps are no darker.
    var groupKey: String? {
        guard isHighlighter, let group else { return nil }
        return "\(group)\n\(color ?? "auto")\n\(size)"
    }
}

struct InkImage: Equatable, Sendable {
    var id: String
    /// `api/attachments/{id}/image/{name}`.
    var url: String
    var attachmentId: String
    /// Where the picture lies before it is turned; the part shown, for a cropped one.
    var rect: CGRect
    /// Degrees, clockwise, around the picture's middle.
    var rotation = 0.0
    /// The part shown, as fractions of the picture; `nil` is all of it.
    var crop: CGRect?

    var shape: InkTurnedRect { InkTurnedRect(rect: rect, rotation: rotation, pivot: CGPoint(x: rect.midX, y: rect.midY)) }

    /// Where the whole picture would lie, before it is turned.
    var wholeRect: CGRect {
        guard let crop else { return rect }
        let width = rect.width / crop.width
        let height = rect.height / crop.height
        return CGRect(x: rect.minX - crop.minX * width, y: rect.minY - crop.minY * height, width: width, height: height)
    }

    /// `crop` cut at the edges of the picture, or `nil` when it shows nothing or, to the precision of a saved crop,
    /// the whole picture (Trilium's `normalizeImageCrop`).
    static func normalizedCrop(_ crop: CGRect) -> CGRect? {
        let left = min(1, max(0, crop.origin.x))
        let top = min(1, max(0, crop.origin.y))
        let width = min(crop.size.width - (left - crop.origin.x), 1 - left)
        let height = min(crop.size.height - (top - crop.origin.y), 1 - top)
        guard width > 0, height > 0 else { return nil }
        let isWhole = [left, top, 1 - left - width, 1 - top - height].allSatisfy { $0 * InkFormat.cropScale < 0.5 }
        return isWhole ? nil : CGRect(x: left, y: top, width: width, height: height)
    }
}

struct InkTextBox: Equatable, Sendable {
    var id: String
    var x: Double
    var y: Double
    var width: Double
    /// In world units; `nil` is the reader's text-note font size.
    var fontSize: Double?
    var html: String
    /// Degrees, clockwise, around the box's top-left corner.
    var rotation = 0.0

    /// The box once its text is measured: a box is as high as its text.
    func shape(height: Double) -> InkTurnedRect {
        InkTurnedRect(rect: CGRect(x: x, y: y, width: width, height: height), rotation: rotation, pivot: CGPoint(x: x, y: y))
    }
}

struct InkNoteBox: Equatable, Sendable {
    var id: String
    var noteId: String
    var rect: CGRect
    /// Degrees, clockwise, around the box's top-left corner.
    var rotation = 0.0

    var shape: InkTurnedRect { InkTurnedRect(rect: rect, rotation: rotation, pivot: rect.origin) }
}

/// A rectangle turned around a point: a picture around its middle, a box around its top-left corner.
struct InkTurnedRect: Equatable, Sendable {
    /// The rectangle before it is turned.
    var rect: CGRect
    /// Degrees, clockwise on the screen.
    var rotation = 0.0
    var pivot: CGPoint

    /// From the rectangle as it lies upright to where it is drawn.
    var transform: CGAffineTransform {
        guard rotation != 0 else { return .identity }
        return CGAffineTransform(translationX: pivot.x, y: pivot.y)
            .rotated(by: rotation * .pi / 180)
            .translatedBy(x: -pivot.x, y: -pivot.y)
    }

    /// Its corners as drawn, from the top left clockwise.
    var corners: [CGPoint] {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
        guard rotation != 0 else { return corners }
        let transform = transform
        return corners.map { $0.applying(transform) }
    }

    /// The upright rectangle around it as drawn.
    var bounds: CGRect { rotation == 0 ? rect : Self.bounds(of: corners) }

    func contains(_ point: CGPoint) -> Bool {
        rect.contains(rotation == 0 ? point : point.applying(transform.inverted()))
    }

    static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A rotation from over −180 to 180, and exactly 0 for none.
    static func normalized(_ degrees: Double) -> Double {
        var turn = degrees.truncatingRemainder(dividingBy: 360)
        if turn > 180 { turn -= 360 } else if turn <= -180 { turn += 360 }
        return abs(turn) < 1e-7 || !turn.isFinite ? 0 : turn
    }
}

struct InkSheetSpec: Equatable, Sendable {
    var width: Double
    var height: Double
    /// The page of a PDF attachment that lies on the sheet: its attachment and the page, counted from zero.
    var pdf: PDFSource?

    struct PDFSource: Hashable, Sendable {
        var attachmentId: String
        var page: Int
    }
}

/// Where the sheets of a note laid out in pages lie (Trilium's `PageLayout`): the first ones with their own sizes,
/// every sheet after them A4, in a column `pageGap` apart, each centred on the middle of an A4 sheet.
struct InkPageLayout: Equatable, Sendable {
    let sizes: [InkSheetSpec]
    private let tops: [Double]

    init(sizes: [InkSheetSpec] = []) {
        self.sizes = sizes
        var tops = [0.0]
        for sheet in sizes { tops.append(tops[tops.count - 1] + sheet.height + InkFormat.pageGap) }
        self.tops = tops
    }

    func pageTop(_ index: Int) -> Double {
        let count = sizes.count
        if index <= count { return tops[max(0, index)] }
        return tops[count] + Double(index - count) * (InkFormat.pageHeight + InkFormat.pageGap)
    }

    func sheetRect(_ index: Int) -> CGRect {
        let width = index < sizes.count ? sizes[index].width : InkFormat.pageWidth
        let height = index < sizes.count ? sizes[index].height : InkFormat.pageHeight
        return CGRect(x: (InkFormat.pageWidth - width) / 2, y: pageTop(index), width: width, height: height)
    }

    /// The sheet at `y`, the gap under a sheet counting as the sheet. Above the first sheet, it is the first.
    func index(at y: Double) -> Int {
        let count = sizes.count
        if y >= tops[count] {
            return count + Int(((y - tops[count]) / (InkFormat.pageHeight + InkFormat.pageGap)).rounded(.down))
        }
        var low = 0
        var high = count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return max(low, 0)
    }

    /// How many pages a note shows: those up to the last one holding anything, an empty one after it, and never
    /// fewer than the sheets it names.
    func pageCount(itemBounds: [InkBounds]) -> Int {
        var lastUsed = -1
        for bounds in itemBounds where bounds.maxY >= 0 {
            lastUsed = max(lastUsed, index(at: bounds.maxY))
        }
        return max(lastUsed + 2, sizes.count)
    }
}

/// A handwriting note read for showing and for writing on. Everything it doesn't understand is kept as it was read
/// and written back where it was: unknown fields of the note and of each object, objects of unknown kinds, and
/// objects it reads but doesn't change, letter for letter.
struct InkDocument {
    enum Paper: String, CaseIterable, Sendable {
        case ruled, grid, dots
        /// Made of triangles with vertical sides (Trilium v0.109).
        case isometricGrid = "isometric_grid"
        case isometricDots = "isometric_dots"
        case blank

        var isIsometric: Bool { self == .isometricGrid || self == .isometricDots }
    }
    enum Layout: String, Sendable { case pages, infinite }

    /// One entry of `objects`, in drawing order (the first at the bottom).
    struct Entry {
        enum Kind {
            case stroke(InkStroke)
            case image(InkImage)
            case text(InkTextBox)
            case note(InkNoteBox)
            /// Not understood, or not valid: never drawn, always written back.
            case opaque
        }

        /// The object as saved. A stroke made here has its own serialization.
        var raw: String
        var kind: Kind
    }

    /// Where the note was last looked at: the world point at the middle of the view, and the zoom.
    struct View: Equatable, Sendable {
        var x: Double
        var y: Double
        var zoom: Double
    }

    var version = InkFormat.baseVersion
    private(set) var paper = Paper.ruled
    private(set) var layout = Layout.pages
    private(set) var sheets: [InkSheetSpec] = []
    private(set) var view: View?
    var entries: [Entry] = []
    /// The note's fields other than `objects`, as saved and in their order: key and raw JSON value.
    private var members: [(key: String, value: String)] = []

    var pages: InkPageLayout { InkPageLayout(sizes: sheets) }
    /// Saved by a newer Trilium than this understands: shown, never saved.
    var isNewerThanSupported: Bool { version > InkFormat.newestVersion }

    /// The version the note is saved at: the lowest that holds what is on it.
    var savedVersion: Int {
        var isRotated = false
        for entry in entries {
            switch entry.kind {
            case .image(let image):
                if image.crop.flatMap(InkImage.normalizedCrop) != nil { return InkFormat.croppedVersion }
                if Self.savedRotation(image.rotation) != 0 { isRotated = true }
            case .text(let text):
                if Self.savedRotation(text.rotation) != 0 { isRotated = true }
            case .note(let note):
                if Self.savedRotation(note.rotation) != 0 { isRotated = true }
            case .stroke, .opaque:
                break
            }
        }
        return isRotated ? InkFormat.rotatedVersion : InkFormat.baseVersion
    }

    var strokes: [InkStroke] {
        entries.compactMap { if case .stroke(let stroke) = $0.kind { return stroke } else { return nil } }
    }
    var images: [InkImage] {
        entries.compactMap { if case .image(let image) = $0.kind { return image } else { return nil } }
    }
    var texts: [InkTextBox] {
        entries.compactMap { if case .text(let text) = $0.kind { return text } else { return nil } }
    }
    var notes: [InkNoteBox] {
        entries.compactMap { if case .note(let note) = $0.kind { return note } else { return nil } }
    }

    /// The bounds of everything that counts for how many pages show (Trilium's `getItems`): strokes, images, the
    /// top edge of each text box and note boxes.
    var itemBounds: [InkBounds] {
        entries.compactMap { entry in
            switch entry.kind {
            case .stroke(let stroke): return stroke.bounds
            case .image(let image): return InkBounds(image.shape.bounds)
            case .text(let text): return InkBounds(text.shape(height: 0).bounds)
            case .note(let note): return InkBounds(note.shape.bounds)
            case .opaque: return nil
            }
        }
    }

    var pageCount: Int { pages.pageCount(itemBounds: itemBounds) }

    // MARK: Reading

    /// An empty note: ruled paper laid out in pages, as Trilium reads content that is empty or not JSON.
    init() {}

    init(content: String?) {
        guard let content, !content.isEmpty,
              let members = InkJSONScanner.members(ofObject: content) else { return }
        var objectsRaw: String?
        var fields: [String: Any] = [:]
        for member in members {
            if member.key == "objects" {
                objectsRaw = member.value
                continue
            }
            self.members.append(member)
            if let value = Self.json(member.value) { fields[member.key] = value }
        }
        if let saved = InkFormat.number(fields["version"]) { version = Int(saved) }
        if let saved = (fields["paper"] as? String).flatMap(Paper.init(rawValue:)) { paper = saved }
        if let saved = (fields["layout"] as? String).flatMap(Layout.init(rawValue:)) { layout = saved }
        sheets = Self.parseSheets(fields["sheets"], pdfs: fields["pdfs"] as? [Any])
        if let saved = fields["view"] as? [String: Any], let x = InkFormat.number(saved["x"]), let y = InkFormat.number(saved["y"]),
           let zoom = InkFormat.number(saved["zoom"]), zoom > 0 {
            view = View(x: x, y: y, zoom: zoom)
        }

        var ids = Set<String>()
        let elements = objectsRaw.flatMap(InkJSONScanner.elements(ofArray:)) ?? []
        for (order, raw) in elements.enumerated() {
            // Entries that aren't objects (`null`, a number) are dropped, as in Trilium.
            guard let object = Self.json(raw) as? [String: Any] else { continue }
            entries.append(Entry(raw: raw, kind: Self.parseObject(object, order: order, ids: &ids)))
        }
    }

    private static func json(_ raw: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed])
    }

    private static func parseObject(_ object: [String: Any], order: Int, ids: inout Set<String>) -> Entry.Kind {
        // An object without an `id` of its own takes one from its place, which every reader gives alike.
        func objectId(prefix: String) -> String {
            var id = (object["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(prefix)\(order + 1)"
            while ids.contains(id) { id += "_" }
            ids.insert(id)
            return id
        }
        func rect() -> CGRect? {
            guard let x = InkFormat.number(object["x"]), let y = InkFormat.number(object["y"]),
                  let w = InkFormat.number(object["w"]), let h = InkFormat.number(object["h"]), w > 0, h > 0 else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        let rotation = InkTurnedRect.normalized(InkFormat.number(object["r"]) ?? 0)
        switch object["o"] {
        case nil:
            guard let p = object["p"] as? [Any], p.count >= 3, let points = InkFormat.decodePoints(p) else { return .opaque }
            let size = InkFormat.number(object["w"]).flatMap { $0 > 0 ? min(InkFormat.maxStrokeSize, $0) : nil } ?? 3
            let sensitivity = InkFormat.number(object["k"]).map { Int(InkFormat.jsRound(min(100, max(0, $0)))) }
            return .stroke(InkStroke(
                id: objectId(prefix: "s"),
                isHighlighter: object["t"] as? String == "h",
                color: object["c"] as? String,
                size: size,
                simulatePressure: InkFormat.number(object["s"]) == 1,
                sensitivity: sensitivity == InkFormat.defaultSensitivity ? nil : sensitivity,
                group: (object["g"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                points: points
            ))
        case let kind as String where kind == "image":
            guard let url = object["url"] as? String, let attachmentId = imageAttachmentId(url), let rect = rect() else { return .opaque }
            return .image(InkImage(
                id: objectId(prefix: "i"), url: url, attachmentId: attachmentId, rect: rect, rotation: rotation, crop: parseCrop(object["c"])
            ))
        case let kind as String where kind == "text":
            guard let html = object["html"] as? String, let x = InkFormat.number(object["x"]), let y = InkFormat.number(object["y"]),
                  let w = InkFormat.number(object["w"]), w > 0 else { return .opaque }
            let fontSize = InkFormat.number(object["s"]).flatMap { $0 > 0 ? min(InkFormat.fontSizes.upperBound, max(InkFormat.fontSizes.lowerBound, $0)) : nil }
            return .text(InkTextBox(id: objectId(prefix: "t"), x: x, y: y, width: w, fontSize: fontSize, html: html, rotation: rotation))
        case let kind as String where kind == "note":
            guard let noteId = object["noteId"] as? String, noteId.range(of: "^[a-zA-Z0-9_]+$", options: .regularExpression) != nil,
                  let rect = rect() else { return .opaque }
            return .note(InkNoteBox(id: objectId(prefix: "n"), noteId: noteId, rect: rect, rotation: rotation))
        default:
            return .opaque
        }
    }

    /// The `c` of an image: `[x, y, width, height]` in fractions of the picture.
    private static func parseCrop(_ raw: Any?) -> CGRect? {
        guard let values = (raw as? [Any])?.compactMap(InkFormat.number), values.count == 4, (raw as? [Any])?.count == 4 else { return nil }
        return InkImage.normalizedCrop(CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
    }

    /// The attachment of `api/attachments/{id}/image/{name}` (Trilium's `IMAGE_URL_PATTERN`), or `nil` for any other URL.
    static func imageAttachmentId(_ url: String) -> String? {
        guard url.range(of: #"^api/attachments/[a-zA-Z0-9_]+/image/[^/?#]*$"#, options: .regularExpression) != nil else { return nil }
        return url.split(separator: "/").dropFirst(2).first.map(String.init)
    }

    /// The URL a picture uploaded to the note is saved with: `api/attachments/{id}/image/{name}`, the name encoded as
    /// JavaScript's `encodeURIComponent` does, as Trilium's upload answers.
    static func imageURL(attachmentId: String, filename: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        let name = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? "image"
        return "api/attachments/\(attachmentId)/image/\(name)"
    }

    /// The name at the end of a picture's URL, decoded: "My photo.png" for `api/attachments/{id}/image/My%20photo.png`.
    static func imageFilename(fromURL url: String) -> String {
        let last = url.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }

    /// The attachment of `api/attachments/{id}/open` (Trilium's `PDF_URL_PATTERN`).
    static func pdfAttachmentId(_ url: String) -> String? {
        guard url.range(of: #"^api/attachments/[a-zA-Z0-9_]+/open$"#, options: .regularExpression) != nil else { return nil }
        return url.split(separator: "/").dropFirst(2).first.map(String.init)
    }

    /// `[width, height]` or `[width, height, pdfIndex, page]` rows. A row that can't be read ends the list: the
    /// sheets after it would be out of place.
    private static func parseSheets(_ raw: Any?, pdfs: [Any]?) -> [InkSheetSpec] {
        guard let rows = raw as? [Any] else { return [] }
        let pdfIds = (pdfs ?? []).map { ($0 as? String).flatMap(pdfAttachmentId) }
        var sheets: [InkSheetSpec] = []
        for row in rows.prefix(InkFormat.maxSheets) {
            guard let values = row as? [Any],
                  let width = InkFormat.number(values.first), let height = values.count > 1 ? InkFormat.number(values[1]) : nil,
                  (InkFormat.minSheetSide...InkFormat.maxSheetSide).contains(width),
                  (InkFormat.minSheetSide...InkFormat.maxSheetSide).contains(height) else { break }
            var source: InkSheetSpec.PDFSource?
            if values.count > 3, let pdf = InkFormat.number(values[2]), let page = InkFormat.number(values[3]),
               pdf == pdf.rounded(), page == page.rounded(), page >= 0, page < Double(InkFormat.maxSheets),
               Int(pdf) >= 0, Int(pdf) < pdfIds.count, let attachmentId = pdfIds[Int(pdf)] {
                source = InkSheetSpec.PDFSource(attachmentId: attachmentId, page: Int(page))
            }
            sheets.append(InkSheetSpec(width: width, height: height, pdf: source))
        }
        return sheets
    }

    // MARK: Writing

    /// The note as it is saved: its own fields as they were read, `version` as low as its objects allow, and `objects` last
    /// with every entry as it was read or, for a stroke made here, as `serialize(_:)` writes it.
    func serialized() -> String {
        let version = "\"version\":\(savedVersion)"
        var fields: [String] = []
        var wroteVersion = false
        for member in members {
            if member.key == "version" {
                fields.append(version)
                wroteVersion = true
            } else {
                fields.append("\(Self.jsonString(member.key)):\(member.value)")
            }
        }
        if !wroteVersion { fields.insert(version, at: 0) }
        if !members.contains(where: { $0.key == "paper" }) { fields.append("\"paper\":\(Self.jsonString(paper.rawValue))") }
        if !members.contains(where: { $0.key == "layout" }) { fields.append("\"layout\":\(Self.jsonString(layout.rawValue))") }
        fields.append("\"objects\":[\(entries.map(\.raw).joined(separator: ","))]")
        return "{\(fields.joined(separator: ","))}"
    }

    /// A stroke as Trilium's `serializeStroke` writes it: only what differs from the defaults.
    static func serialize(_ stroke: InkStroke, at: String? = nil) -> String {
        var fields = ["\"id\":\(jsonString(stroke.id))"]
        if let at { fields.append("\"at\":\(at)") }
        if stroke.isHighlighter { fields.append("\"t\":\"h\"") }
        if let color = stroke.color { fields.append("\"c\":\(jsonString(color))") }
        fields.append("\"w\":\(jsonNumber(stroke.size))")
        if stroke.simulatePressure { fields.append("\"s\":1") }
        if let sensitivity = stroke.sensitivity, !stroke.isHighlighter { fields.append("\"k\":\(sensitivity)") }
        if let group = stroke.group { fields.append("\"g\":\(jsonString(group))") }
        fields.append("\"p\":[\(InkFormat.encodePoints(stroke.points).map(String.init).joined(separator: ","))]")
        return "{\(fields.joined(separator: ","))}"
    }

    static func jsonString(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// A number as JavaScript prints it: no fraction for a whole number.
    static func jsonNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
        // Shortest form that reads back the same, as JavaScript prints it.
        return "\(value)"
    }

    // MARK: Changing the note

    /// Trilium's order of the note's own fields, which a field added here takes its place in.
    private static let fieldOrder = ["version", "paper", "layout", "view", "pdfs", "sheets"]

    /// Sets one of the note's own fields to `json`, or takes it out for `nil`. A field the note has keeps its place;
    /// a new one goes after the fields Trilium writes before it.
    private mutating func setField(_ key: String, json: String?) {
        if let index = members.firstIndex(where: { $0.key == key }) {
            if let json { members[index].value = json } else { members.remove(at: index) }
            return
        }
        guard let json else { return }
        let rank = Self.fieldOrder.firstIndex(of: key) ?? Self.fieldOrder.count
        var insertAt = 0
        for (index, member) in members.enumerated() {
            if let memberRank = Self.fieldOrder.firstIndex(of: member.key), memberRank < rank { insertAt = index + 1 }
        }
        members.insert((key, json), at: insertAt)
    }

    mutating func setPaper(_ paper: Paper) {
        self.paper = paper
        setField("paper", json: Self.jsonString(paper.rawValue))
    }

    mutating func setLayout(_ layout: Layout) {
        self.layout = layout
        setField("layout", json: Self.jsonString(layout.rawValue))
    }

    /// Sets the note's first sheets (and the PDFs on them), as Trilium writes them: the `pdfs` their pages come
    /// from, in the order the sheets name them, and a row per sheet.
    mutating func setSheets(_ sheets: [InkSheetSpec]) {
        self.sheets = sheets
        var pdfIds: [String] = []
        for sheet in sheets {
            if let id = sheet.pdf?.attachmentId, !pdfIds.contains(id) { pdfIds.append(id) }
        }
        setField("pdfs", json: pdfIds.isEmpty ? nil : "[" + pdfIds.map { Self.jsonString("api/attachments/\($0)/open") }.joined(separator: ",") + "]")
        let rows = sheets.map { sheet -> String in
            var values = [Self.jsonNumber(Self.round(sheet.width, 10)), Self.jsonNumber(Self.round(sheet.height, 10))]
            if let pdf = sheet.pdf, let index = pdfIds.firstIndex(of: pdf.attachmentId) {
                values += [String(index), String(pdf.page)]
            }
            return "[" + values.joined(separator: ",") + "]"
        }
        setField("sheets", json: sheets.isEmpty ? nil : "[" + rows.joined(separator: ",") + "]")
    }

    /// Where the note is being looked at, which Trilium opens it at next time.
    mutating func setView(_ view: View) {
        self.view = view
        setField(
            "view",
            json: "{\"x\":\(Self.jsonNumber(Self.round(view.x, 10))),\"y\":\(Self.jsonNumber(Self.round(view.y, 10))),\"zoom\":\(Self.jsonNumber(Self.round(view.zoom, 1000)))}"
        )
    }

    // MARK: Changing objects

    /// The id of each entry the app knows; an entry it doesn't understand has none.
    static func id(of entry: Entry) -> String? {
        switch entry.kind {
        case .stroke(let stroke): return stroke.id
        case .image(let image): return image.id
        case .text(let text): return text.id
        case .note(let note): return note.id
        case .opaque: return nil
        }
    }

    func index(ofEntry id: String) -> Int? {
        entries.firstIndex { Self.id(of: $0) == id }
    }

    func entry(id: String) -> Entry? {
        index(ofEntry: id).map { entries[$0] }
    }

    /// Adds a stroke on top of everything, as a new stroke is in Trilium. `at` is when it was made, as written.
    mutating func append(_ stroke: InkStroke, at: String? = nil) {
        entries.append(Entry(raw: Self.serialize(stroke, at: at), kind: .stroke(stroke)))
    }

    /// Adds a picture under the strokes and text boxes and over the pictures under them, as Trilium places a new one.
    mutating func insertImage(_ image: InkImage, at: String? = nil) {
        var fields = ["\"o\":\"image\"", "\"id\":\(Self.jsonString(image.id))"]
        if let at { fields.append("\"at\":\(at)") }
        fields.append("\"url\":\(Self.jsonString(image.url))")
        fields += Self.fields(Self.rectChanges(image.rect) + [("r", Self.rotationJSON(image.rotation)), ("c", Self.cropJSON(image.crop))])
        let entry = Entry(raw: "{" + fields.joined(separator: ",") + "}", kind: .image(image))
        let firstAbove = entries.firstIndex { entry in
            if case .stroke = entry.kind { return true }
            if case .text = entry.kind { return true }
            return false
        }
        entries.insert(entry, at: firstAbove ?? entries.count)
    }

    mutating func appendTextBox(_ text: InkTextBox, at: String? = nil) {
        var fields = ["\"o\":\"text\"", "\"id\":\(Self.jsonString(text.id))"]
        if let at { fields.append("\"at\":\(at)") }
        fields += [
            "\"x\":\(Self.jsonNumber(Self.round(text.x, 10)))", "\"y\":\(Self.jsonNumber(Self.round(text.y, 10)))",
            "\"w\":\(Self.jsonNumber(Self.round(text.width, 10)))",
        ]
        if let fontSize = text.fontSize { fields.append("\"s\":\(Self.jsonNumber(Self.round(fontSize, 10)))") }
        fields += Self.fields([("r", Self.rotationJSON(text.rotation))])
        fields.append("\"html\":\(Self.jsonString(text.html))")
        entries.append(Entry(raw: "{" + fields.joined(separator: ",") + "}", kind: .text(text)))
    }

    mutating func appendNoteBox(_ note: InkNoteBox, at: String? = nil) {
        var fields = ["\"o\":\"note\"", "\"id\":\(Self.jsonString(note.id))"]
        if let at { fields.append("\"at\":\(at)") }
        fields.append("\"noteId\":\(Self.jsonString(note.noteId))")
        fields += Self.fields(Self.rectChanges(note.rect) + [("r", Self.rotationJSON(note.rotation))])
        entries.append(Entry(raw: "{" + fields.joined(separator: ",") + "}", kind: .note(note)))
    }

    /// Changes an object in place: its kind's fields are written anew, everything else it holds (when it was made,
    /// fields this app doesn't know) stays as it was.
    mutating func update(_ kind: Entry.Kind, at index: Int) {
        guard entries.indices.contains(index) else { return }
        let raw = entries[index].raw
        let changes: [(String, String?)]
        switch kind {
        case .stroke(let stroke):
            changes = [
                ("c", stroke.color.map(Self.jsonString)),
                ("w", Self.jsonNumber(stroke.size)),
                ("p", "[" + InkFormat.encodePoints(stroke.points).map(String.init).joined(separator: ",") + "]"),
            ]
        case .image(let image):
            var imageChanges = Self.rectChanges(image.rect) + [("r", Self.rotationJSON(image.rotation)), ("c", Self.cropJSON(image.crop))]
            // On a server before v0.109 a picture cropped or turned is a new attachment; any other keeps its URL as written.
            if case .image(let old) = entries[index].kind, old.url != image.url {
                imageChanges.append(("url", Self.jsonString(image.url)))
            }
            changes = imageChanges
        case .text(let text):
            changes = [
                ("x", Self.jsonNumber(Self.round(text.x, 10))), ("y", Self.jsonNumber(Self.round(text.y, 10))),
                ("w", Self.jsonNumber(Self.round(text.width, 10))),
                ("s", text.fontSize.map { Self.jsonNumber(Self.round($0, 10)) }),
                ("r", Self.rotationJSON(text.rotation)),
                ("html", Self.jsonString(text.html)),
            ]
        case .note(let note):
            changes = Self.rectChanges(note.rect) + [("r", Self.rotationJSON(note.rotation))]
        case .opaque:
            return
        }
        entries[index] = Entry(raw: Self.rewrite(raw, changes), kind: kind)
    }

    /// Takes out the objects with these ids and returns them with their places.
    @discardableResult
    mutating func remove(ids: Set<String>) -> [(index: Int, entry: Entry)] {
        var removed: [(index: Int, entry: Entry)] = []
        for (index, entry) in entries.enumerated() {
            if let id = Self.id(of: entry), ids.contains(id) { removed.append((index, entry)) }
        }
        for item in removed.reversed() { entries.remove(at: item.index) }
        return removed
    }

    /// Puts `replacements` where the entry at `index` was.
    mutating func replace(at index: Int, with replacements: [Entry]) {
        guard entries.indices.contains(index) else { return }
        entries.replaceSubrange(index...index, with: replacements)
    }

    /// The raw value of one field of an object as written, such as its `at`.
    static func field(_ key: String, of raw: String) -> String? {
        InkJSONScanner.members(ofObject: raw)?.first { $0.key == key }?.value
    }

    /// An object's JSON with `changes` made (`nil` takes a field out); its other fields keep their text and place.
    static func rewrite(_ raw: String, _ changes: [(String, String?)]) -> String {
        guard var members = InkJSONScanner.members(ofObject: raw) else { return raw }
        for (key, value) in changes {
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let value { members[index].value = value } else { members.remove(at: index) }
            } else if let value {
                members.append((key, value))
            }
        }
        return "{" + members.map { "\(jsonString($0.key)):\($0.value)" }.joined(separator: ",") + "}"
    }

    /// The fields that have a value, as they are written.
    private static func fields(_ values: [(String, String?)]) -> [String] {
        values.compactMap { key, value in value.map { "\"\(key)\":\($0)" } }
    }

    /// A rotation as it is saved, in degrees to two decimals.
    private static func savedRotation(_ rotation: Double) -> Double {
        round(InkTurnedRect.normalized(rotation), 100)
    }

    /// The `r` of an object, left out for none.
    private static func rotationJSON(_ rotation: Double) -> String? {
        let saved = savedRotation(rotation)
        return saved == 0 ? nil : jsonNumber(saved)
    }

    /// The `c` of an image, left out for a whole picture.
    private static func cropJSON(_ crop: CGRect?) -> String? {
        guard let crop = crop.flatMap(InkImage.normalizedCrop) else { return nil }
        let values = [crop.minX, crop.minY, crop.width, crop.height]
        return "[" + values.map { jsonNumber(round($0, InkFormat.cropScale)) }.joined(separator: ",") + "]"
    }

    private static func rectChanges(_ rect: CGRect) -> [(String, String?)] {
        [
            ("x", jsonNumber(round(rect.minX, 10))), ("y", jsonNumber(round(rect.minY, 10))),
            ("w", jsonNumber(round(rect.width, 10))), ("h", jsonNumber(round(rect.height, 10))),
        ]
    }

    /// Rounded to a multiple of `1 / precision`, as Trilium writes positions and sizes.
    static func round(_ value: Double, _ precision: Double) -> Double {
        InkFormat.jsRound(value * precision) / precision
    }

    /// The time an object is made, as Trilium writes it: milliseconds since 1970.
    static func now() -> String {
        String(Int((Date().timeIntervalSince1970 * 1000).rounded()))
    }
}

/// Splits a JSON text into the raw texts of its parts without changing a letter of them, so that what a handwriting
/// note holds and this app doesn't change is written back exactly as it was read.
enum InkJSONScanner {
    /// The members of a JSON object, in order: each key, and its value as written. `nil` when `json` isn't an object.
    static func members(ofObject json: String) -> [(key: String, value: String)]? {
        let bytes = Array(json.utf8)
        var index = skipSpace(bytes, 0)
        guard index < bytes.count, bytes[index] == UInt8(ascii: "{") else { return nil }
        index = skipSpace(bytes, index + 1)
        var members: [(key: String, value: String)] = []
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") { return members }
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\""), let keyEnd = endOfValue(bytes, index),
                  let key = (try? JSONSerialization.jsonObject(with: Data(bytes[index..<keyEnd]), options: [.fragmentsAllowed])) as? String
            else { return nil }
            index = skipSpace(bytes, keyEnd)
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
            index = skipSpace(bytes, index + 1)
            guard let valueEnd = endOfValue(bytes, index) else { return nil }
            members.append((key, String(decoding: bytes[index..<valueEnd], as: UTF8.self)))
            index = skipSpace(bytes, valueEnd)
            guard index < bytes.count else { return nil }
            if bytes[index] == UInt8(ascii: "}") { return members }
            guard bytes[index] == UInt8(ascii: ",") else { return nil }
            index = skipSpace(bytes, index + 1)
        }
        return nil
    }

    /// The elements of a JSON array, each as written. `nil` when `json` isn't an array.
    static func elements(ofArray json: String) -> [String]? {
        let bytes = Array(json.utf8)
        var index = skipSpace(bytes, 0)
        guard index < bytes.count, bytes[index] == UInt8(ascii: "[") else { return nil }
        index = skipSpace(bytes, index + 1)
        var elements: [String] = []
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") { return elements }
        while index < bytes.count {
            guard let end = endOfValue(bytes, index) else { return nil }
            elements.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = skipSpace(bytes, end)
            guard index < bytes.count else { return nil }
            if bytes[index] == UInt8(ascii: "]") { return elements }
            guard bytes[index] == UInt8(ascii: ",") else { return nil }
            index = skipSpace(bytes, index + 1)
        }
        return nil
    }

    private static func skipSpace(_ bytes: [UInt8], _ start: Int) -> Int {
        var index = start
        while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x0A || bytes[index] == 0x0D || bytes[index] == 0x09 { index += 1 }
        return index
    }

    /// The index after the value that starts at `start`: a string, an object or array with everything in it, or a
    /// number or literal up to the next delimiter.
    private static func endOfValue(_ bytes: [UInt8], _ start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        switch bytes[start] {
        case UInt8(ascii: "\""):
            var index = start + 1
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
                if bytes[index] == UInt8(ascii: "\"") { return index + 1 }
                index += 1
            }
            return nil
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            var index = start
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\""):
                    guard let end = endOfValue(bytes, index) else { return nil }
                    index = end
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { return index + 1 }
                default:
                    break
                }
                index += 1
            }
            return nil
        default:
            var index = start
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")
                    || byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { break }
                index += 1
            }
            return index > start ? index : nil
        }
    }
}
