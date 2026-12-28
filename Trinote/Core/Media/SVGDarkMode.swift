import Foundation

/// The pictures Trilium keeps of handwriting notes and of canvas drawings that darken themselves: their own style has a
/// `@media (prefers-color-scheme: dark)` rule (handwriting since December 2026, drawings in text notes since v0.109).
/// WebKit follows it in an `<img>` too, so nothing may darken such a picture a second time.
///
/// WebKit applies a CSS filter function only to the whole picture, never to a part of it, though. Trilium darkens the
/// ink of a handwriting note and leaves its photos alone, or turns the photos of a drawing back, with filters on parts:
/// those are written out here as SVG filters, which WebKit does apply to parts.
enum SVGDarkMode {
    /// Whether the picture has colours of its own for a dark theme.
    static func followsColorScheme(_ data: Data) -> Bool {
        data.range(of: marker) != nil
    }

    /// Whether a handwriting note's picture stays light in a dark theme (`#alwaysLight`): it has the style, but no
    /// layer that it darkens. Its ink is dark, so it needs light paper under it.
    static func staysLight(_ data: Data) -> Bool {
        guard let style = styleRange(in: data) else { return false }
        let themed = Data(InkScene.themedClass.utf8)
        return data[style].range(of: themed) != nil && data[style.upperBound...].range(of: themed) == nil
    }

    private static let marker = Data("@media (prefers-color-scheme: dark)".utf8)

    /// From the start of the style with the dark rule to its end tag. The rest of a picture can be megabytes of image
    /// and font data, which isn't read as text.
    private static func styleRange(in data: Data) -> Range<Data.Index>? {
        guard let found = data.range(of: marker),
              let start = data.range(of: Data("<style".utf8), options: .backwards, in: data.startIndex..<found.lowerBound),
              let end = data.range(of: Data("</style>".utf8), in: found.upperBound..<data.endIndex) else { return nil }
        return start.lowerBound..<end.upperBound
    }

    private static let rule = try! NSRegularExpression(pattern: #"([^{};]+)\{\s*filter:\s*([^;{}]+?)\s*;?\s*\}"#)
    private static let function = try! NSRegularExpression(pattern: #"(invert|hue-rotate|saturate)\(\s*(-?[0-9.]+)(%|deg)?\s*\)"#)

    /// `data` with the filters on its parts as SVG filters; any other picture as it is.
    static func adaptedForWebKit(_ data: Data) -> Data {
        guard let range = styleRange(in: data) else { return data }
        let style = String(decoding: data[range], as: UTF8.self)
        let text = style as NSString
        var adapted = ""
        var filters = ""
        var cursor = 0
        for match in rule.matches(in: style, range: NSRange(location: 0, length: text.length)) {
            let selector = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            // A filter on the picture as a whole works as it is.
            guard let part = selector.split(separator: " ").last, !part.hasPrefix("svg"),
                  let drawn = primitives(of: text.substring(with: match.range(at: 2))) else { continue }
            let id = "trinote-dark-\(filters.components(separatedBy: "<filter ").count)"
            filters += "<filter id=\"\(id)\" x=\"0\" y=\"0\" width=\"100%\" height=\"100%\" color-interpolation-filters=\"sRGB\">\(drawn)</filter>"
            let value = match.range(at: 2)
            adapted += text.substring(with: NSRange(location: cursor, length: value.location - cursor)) + "url(#\(id))"
            cursor = value.location + value.length
        }
        guard cursor > 0 else { return data }
        adapted += text.substring(from: cursor) + "<defs>\(filters)</defs>"
        var result = data
        result.replaceSubrange(range, with: Data(adapted.utf8))
        return result
    }

    /// A list of CSS filter functions as SVG filter primitives, or `nil` when one isn't known here.
    private static func primitives(of value: String) -> String? {
        let text = value as NSString
        let matches = function.matches(in: value, range: NSRange(location: 0, length: text.length))
        let rest = function.stringByReplacingMatches(in: value, range: NSRange(location: 0, length: text.length), withTemplate: "")
        guard !matches.isEmpty, rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return matches.reduce("") { result, match in
            let unit = match.range(at: 3).location == NSNotFound ? "" : text.substring(with: match.range(at: 3))
            let amount = (Double(text.substring(with: match.range(at: 2))) ?? 0) / (unit == "%" ? 100 : 1)
            switch text.substring(with: match.range(at: 1)) {
            case "invert":
                let slope = 1 - 2 * amount
                let row = { (channel: Int) in (0..<5).map { $0 == channel ? "\(slope)" : $0 == 4 ? "\(amount)" : "0" }.joined(separator: " ") }
                return result + "<feColorMatrix type=\"matrix\" values=\"\(row(0)) \(row(1)) \(row(2)) 0 0 0 1 0\"/>"
            case "hue-rotate":
                return result + "<feColorMatrix type=\"hueRotate\" values=\"\(amount)\"/>"
            default:
                return result + "<feColorMatrix type=\"saturate\" values=\"\(amount)\"/>"
            }
        }
    }
}
