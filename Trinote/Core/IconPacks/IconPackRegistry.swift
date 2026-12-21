import CoreText
import Foundation
import os
import UIKit

/// A pack as kept on the device (`packs.json`): what draws it, and where its font came from, so a refresh only
/// downloads a font that changed.
struct IconPackDefinition: Codable, Equatable, Sendable {
    var prefix: String
    var title: String
    /// The class of the icon the pack shows itself with.
    var iconClass: String?
    /// Drawn but never offered (Trilium's hidden built-in packs).
    var isHidden: Bool
    var icons: [IconPackIcon]
    var metrics: IconPackMetrics?
    var fontMime: String
    /// The font's file in the profile's folder.
    var fontFileName: String
    /// A pack note's font attachment, and the blob last downloaded from it.
    var fontAttachmentId: String?
    var fontBlobId: String?
    /// A built-in pack's font URL (it names the server's version, so a new one means a new font).
    var fontURL: String?
    /// The pack note, when known.
    var noteId: String?
}

/// A pack's font, read by CoreText straight from its bytes (WOFF2, WOFF or TrueType). It is never registered by name:
/// a pack's font can carry the same PostScript name as the bundled Boxicons (Boxicons 3 does), and the two must not mix.
final class IconPackFont: @unchecked Sendable {
    let data: Data
    let mime: String
    private let descriptor: CTFontDescriptor
    private let fonts = OSAllocatedUnfairLock<[CGFloat: UIFont]>(initialState: [:])

    init?(data: Data, mime: String) {
        guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return nil }
        self.data = data
        self.mime = mime
        self.descriptor = descriptor
    }

    func font(size: CGFloat) -> UIFont {
        let size = max(1, (size * 2).rounded() / 2)
        return fonts.withLock { cache in
            if let font = cache[size] { return font }
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil) as UIFont
            cache[size] = font
            return font
        }
    }

    /// Whether the font draws every character of `glyph` itself (rather than leaving it to a fallback font).
    func contains(_ glyph: String) -> Bool {
        let ctFont = font(size: 12) as CTFont
        var utf16 = Array(glyph.utf16)
        guard !utf16.isEmpty else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        guard CTFontGetGlyphsForCharacters(ctFont, &utf16, &glyphs, utf16.count) else { return false }
        return Self.everyCharacterHasAGlyph(glyph, glyphs: glyphs)
    }

    /// `glyphs` as `CTFontGetGlyphsForCharacters` fills it for `text`, one per UTF-16 unit. For a character above
    /// U+FFFF (all of Material Design Icons) it puts the glyph at the first unit and 0 at the second, so only first
    /// units count.
    static func everyCharacterHasAGlyph(_ text: String, glyphs: [CGGlyph]) -> Bool {
        guard !text.isEmpty, glyphs.count == text.utf16.count else { return false }
        var index = 0
        for scalar in text.unicodeScalars {
            if glyphs[index] == 0 { return false }
            index += scalar.utf16.count
        }
        return true
    }

    /// How far down (points) to move a glyph drawn at `size` so it sits where Trilium centres it. Zero without metrics.
    func verticalOffset(size: CGFloat, metrics: IconPackMetrics?) -> CGFloat {
        guard let metrics else { return 0 }
        let font = font(size: size)
        return metrics.verticalOffset(size: font.pointSize, fontAscender: font.ascender, fontDescender: font.descender)
    }

    var cssFormat: String {
        switch mime {
        case "font/woff2": return "woff2"
        case "font/woff": return "woff"
        case "font/otf": return "opentype"
        default: return "truetype"
        }
    }
}

/// An icon pack ready to draw: its definition, its font, and its glyphs by key.
final class LoadedIconPack: @unchecked Sendable {
    let definition: IconPackDefinition
    let font: IconPackFont
    /// Only icons the font really draws.
    let icons: [IconPackIcon]
    let glyphByKey: [String: String]
    private let fontFaceLock = OSAllocatedUnfairLock<String?>(initialState: nil)

    var prefix: String { definition.prefix }
    var title: String { definition.title }
    var isHidden: Bool { definition.isHidden }
    var metrics: IconPackMetrics? { definition.metrics }
    /// The family the web views know this pack's font by (Trilium's own name for a pack note's font).
    var cssFontFamily: String { "trilium-icon-pack-\(prefix)" }

    init(definition: IconPackDefinition, font: IconPackFont) {
        self.definition = definition
        self.font = font
        let drawn = definition.icons.filter { font.contains($0.glyph) }
        icons = drawn
        glyphByKey = Dictionary(drawn.map { ($0.key, $0.glyph) }, uniquingKeysWith: { first, _ in first })
    }

    convenience init?(definition: IconPackDefinition, fontData: Data) {
        guard let font = IconPackFont(data: fontData, mime: definition.fontMime) else { return nil }
        self.init(definition: definition, font: font)
    }

    func verticalOffset(size: CGFloat) -> CGFloat {
        font.verticalOffset(size: size, metrics: metrics)
    }

    /// The `@font-face` rule that embeds the font (web views can't load `file://` fonts), made once.
    var fontFaceCSS: String {
        fontFaceLock.withLock { cached in
            if let cached { return cached }
            var rule = "@font-face{font-family:'\(cssFontFamily)';src:url('data:\(font.mime);base64,"
                + font.data.base64EncodedString() + "') format('\(font.cssFormat)');font-weight:normal;font-style:normal"
            if let metrics { rule += ";" + metrics.fontFaceDescriptors }
            rule += "}"
            cached = rule
            return rule
        }
    }
}

/// The icon packs of the active server, ready to draw. Read from anywhere (rows, the cache, the web views' stylesheets);
/// `IconPackStore` fills it.
final class IconPackRegistry: @unchecked Sendable {
    static let shared = IconPackRegistry()

    private struct State {
        var packs: [String: LoadedIconPack] = [:]
        var order: [String] = []
        var revision = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func pack(prefix: String) -> LoadedIconPack? {
        state.withLock { $0.packs[prefix] }
    }

    /// Every pack, in the server's order.
    var packs: [LoadedIconPack] {
        state.withLock { state in state.order.compactMap { state.packs[$0] } }
    }

    /// The packs the icon picker offers.
    var pickablePacks: [LoadedIconPack] { packs.filter { !$0.isHidden } }

    var prefixes: [String] { state.withLock { $0.order } }

    var revision: Int { state.withLock { $0.revision } }

    var isEmpty: Bool { state.withLock { $0.order.isEmpty } }

    func replace(with packs: [LoadedIconPack]) {
        state.withLock { state in
            state.packs = Dictionary(packs.map { ($0.prefix, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            state.order = packs.map(\.prefix).filter { seen.insert($0).inserted }
            state.revision += 1
        }
    }
}
