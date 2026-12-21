import CoreGraphics
import Foundation

/// One icon of a Trilium icon pack: its key (the CSS class after the pack's prefix), the character it draws, and the
/// names it is searched by (the first is the one shown).
struct IconPackIcon: Codable, Equatable, Hashable, Sendable {
    let key: String
    let glyph: String
    let terms: [String]

    var name: String { terms.first(where: { !$0.isEmpty }) ?? key }
}

/// Where a pack draws its glyphs, as fractions of the em (Trilium v0.106+ `metrics`, `icon_font_metrics.ts`). A browser
/// centres a glyph in the box the font's own metrics describe; this box is the one the pack's icons were drawn in.
struct IconPackMetrics: Codable, Equatable, Hashable, Sendable {
    let ascent: Double
    let descent: Double

    /// Nil unless both are numbers a `@font-face` can carry (0…2 em), as Trilium's `iconFontFaceOverrides`.
    init?(ascent: Double?, descent: Double?) {
        guard let ascent, let descent, Self.isUsable(ascent), Self.isUsable(descent) else { return nil }
        self.ascent = ascent
        self.descent = descent
    }

    private static func isUsable(_ value: Double) -> Bool {
        value.isFinite && value >= 0 && value <= 2
    }

    /// The `@font-face` descriptors these stand for, as Trilium writes them.
    var fontFaceDescriptors: String {
        "ascent-override:\(Self.percentage(ascent))%;descent-override:\(Self.percentage(descent))%;line-gap-override:0%"
    }

    /// A fraction as a percentage with at most two decimals (Trilium's `overridePercentage`).
    static func percentage(_ value: Double) -> String {
        let rounded = (value * 10000).rounded() / 100
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(rounded)
    }

    /// How far down (points) a glyph drawn with a font whose ascender and descender (negative below the baseline) are
    /// given must move, so the middle of the pack's box sits where the middle of the font's line box is. That is where a
    /// browser puts it once the overrides make the pack's box the line box.
    func verticalOffset(size: CGFloat, fontAscender: CGFloat, fontDescender: CGFloat) -> CGFloat {
        let packMiddle = CGFloat(ascent - descent) / 2 * size
        let lineMiddle = (fontAscender + fontDescender) / 2
        return packMiddle - lineMiddle
    }
}

/// An icon pack note's JSON (Trilium v0.102+): `{"icons": {"<key>": {"glyph": "…", "terms": […]}}, "metrics": {…}}`.
enum IconPackManifest {
    struct Parsed: Equatable, Sendable {
        /// Valid icons, by key.
        var icons: [IconPackIcon]
        var metrics: IconPackMetrics?
        /// Keys Trilium skips (they can't be a CSS class name).
        var skippedKeys: [String]
    }

    /// Nil when the text isn't JSON or has no `icons` object (Trilium can't use it either).
    static func parse(_ text: String) -> Parsed? {
        parse(Data(text.utf8))
    }

    static func parse(_ data: Data) -> Parsed? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawIcons = object["icons"] as? [String: Any]
        else { return nil }
        var icons: [IconPackIcon] = []
        var skipped: [String] = []
        icons.reserveCapacity(rawIcons.count)
        for (key, value) in rawIcons {
            guard isValidClassName(key) else {
                skipped.append(key)
                continue
            }
            let entry = value as? [String: Any]
            let glyph = (entry?["glyph"] as? String).map(resolveGlyph) ?? ""
            guard !glyph.isEmpty else { continue }
            let terms = (entry?["terms"] as? [Any])?.compactMap { $0 as? String } ?? []
            icons.append(IconPackIcon(key: key, glyph: glyph, terms: terms))
        }
        icons.sort { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        let metrics = (object["metrics"] as? [String: Any]).flatMap {
            IconPackMetrics(ascent: number($0["ascent"]), descent: number($0["descent"]))
        }
        return Parsed(icons: icons, metrics: metrics, skippedKeys: skipped.sorted())
    }

    private static func number(_ value: Any?) -> Double? {
        // `as? Bool` would also match 0 and 1; JSON booleans aren't metrics.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    /// Whether `name` can be a pack prefix or icon key: letters, digits, `-`, `_` and anything outside ASCII, the
    /// characters a CSS class takes unescaped (Trilium's `CSS_CLASS_NAME_PATTERN`). Anything else could break out of
    /// the stylesheet the class is written into.
    static func isValidClassName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x80
                || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "-" || scalar == "_"
        }
    }

    /// The character a manifest's `glyph` stands for. It can be the character itself, a `\uea3f` written out as text,
    /// or a CSS escape copied from the font's stylesheet (`\ea3f`); Trilium reads all three.
    static func resolveGlyph(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        if scalars.first == "\\" {
            var digits = scalars.dropFirst()
            if digits.first == "u" || digits.first == "U" { digits = digits.dropFirst() }
            if (2...6).contains(digits.count), digits.allSatisfy(\.properties.isASCIIHexDigit),
               let value = UInt32(String(String.UnicodeScalarView(digits)), radix: 16),
               let scalar = Unicode.Scalar(value), value != 0 {
                return String(Character(scalar))
            }
        }
        return decodeHexEscapes(raw)
    }

    /// Trilium's `decodeCssEscapes`: each `\` followed by 1–6 hex digits (and one optional whitespace) becomes that code
    /// point; zero, surrogates and anything past U+10FFFF become U+FFFD. A backslash starting no hex run stays as it is.
    static func decodeHexEscapes(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        let scalars = Array(value.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\\" else {
                out.append(scalar)
                index += 1
                continue
            }
            var end = index + 1
            while end < scalars.count, end - index - 1 < 6, scalars[end].properties.isASCIIHexDigit { end += 1 }
            guard end > index + 1 else {
                out.append(scalar)
                index += 1
                continue
            }
            let hex = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            let value = UInt32(hex, radix: 16) ?? 0
            out.append(Self.cssCodePoint(value))
            index = end
            index = skipEscapeTerminator(scalars, at: index)
        }
        return String(out)
    }

    /// The code point a CSS hex escape resolves to.
    static func cssCodePoint(_ value: UInt32) -> Unicode.Scalar {
        if value == 0 || value > 0x10FFFF || (0xD800...0xDFFF).contains(value) { return "\u{FFFD}" }
        return Unicode.Scalar(value) ?? "\u{FFFD}"
    }

    /// Past the one whitespace (or CR LF) that may end a CSS hex escape.
    static func skipEscapeTerminator(_ scalars: [Unicode.Scalar], at index: Int) -> Int {
        guard index < scalars.count else { return index }
        if scalars[index] == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { return index + 2 }
        if [" ", "\t", "\n", "\r", "\u{0C}"].contains(scalars[index]) { return index + 1 }
        return index
    }

    /// `glyph` as the body of a CSS string: every character as a hex escape, so nothing in it can end the string, the
    /// rule or the `<style>` element it sits in.
    static func cssEscapedContent(_ glyph: String) -> String {
        glyph.unicodeScalars.map { "\\" + String($0.value, radix: 16) + " " }.joined()
    }
}
