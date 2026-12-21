import Foundation

/// Reads the icon packs a Trilium server (v0.102+) hands its own web client, starting from `GET /bootstrap`. The server
/// has already applied its rules: protected packs, bad or duplicate prefixes, bad keys, and which font to use
/// (`icon_packs.ts`, `bootstrap_utils.ts`).
/// - v0.102–0.107: the reply has it all. `iconRegistry` holds the packs Trilium's icon picker offers, with every
///   icon's search terms, and `iconPackCss` is the stylesheet that draws every pack, the hidden built-in ones included.
/// - v0.108+: the reply lists the offered packs in `iconPacks` (prefix, name, icon) and `iconPackCss` only declares
///   the fonts. The glyph rules are at `iconPackGlyphCssUrl` (`api/icon-packs.css?v=…`), and the icons with their
///   terms at `GET /api/other/icon-registry`.
enum IconPackBootstrapParser {
    /// One pack as the server describes it, before its font is fetched.
    struct ParsedPack: Equatable, Sendable {
        let prefix: String
        let title: String
        /// The class of the icon the pack shows itself with (its note's icon).
        let iconClass: String?
        /// Drawn wherever a note uses it, but not offered (Trilium's `cke` and `tn-brand`, absent from the registry).
        let isHidden: Bool
        let icons: [IconPackIcon]
        let metrics: IconPackMetrics?
        /// As written in the stylesheet: `api/attachments/download/<id>` for a pack note's font, or a path under the
        /// server's assets for a built-in one. Relative to the page.
        let fontURL: String
        let fontMime: String

        /// The font attachment of a pack note, when the font is one.
        var fontAttachmentId: String? { IconPackBootstrapParser.attachmentId(fromFontURL: fontURL) }
    }

    /// The bundled Boxicons draw `bx`; the server's copy of it is never fetched.
    static let bundledPrefix = "bx"

    /// What a `/bootstrap` reply says about icon packs.
    struct BootstrapIconConfig {
        /// `iconPackCss`: every pack's font, and before v0.108 every glyph too.
        let css: String
        /// `iconRegistry.sources`, before v0.108.
        let registrySources: [[String: Any]]?
        /// `iconPacks` (v0.108+): the offered packs, without their icons.
        let packList: [[String: Any]]
        /// `iconPackGlyphCssUrl` (v0.108+), relative to the page.
        let glyphCSSURL: String?

        /// Whether the server offers packs besides Boxicons, whose icons Trinote then needs to know.
        var offersPacksOfItsOwn: Bool {
            packList.contains { ($0["prefix"] as? String).map { $0 != IconPackBootstrapParser.bundledPrefix } ?? false }
        }

        /// The glyphs are at `glyphCSSURL` (v0.108+), not in `css`.
        var needsGlyphStylesheet: Bool { registrySources == nil && glyphCSSURL != nil }
    }

    /// The icon pack part of a `/bootstrap` reply, or nil when it carries none (a server before v0.102, or a reply for
    /// a signed-out session).
    static func iconConfig(fromBootstrapJSON data: Data) -> BootstrapIconConfig? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if json["loggedIn"] as? Bool == false { return nil }
        guard let css = json["iconPackCss"] as? String else { return nil }
        let glyphURL = (json["iconPackGlyphCssUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var registry = (json["iconRegistry"] as? [String: Any])?["sources"] as? [[String: Any]]
        if registry == nil, glyphURL == nil { registry = [] }
        return BootstrapIconConfig(
            css: css,
            registrySources: registry,
            packList: (json["iconPacks"] as? [[String: Any]]) ?? [],
            glyphCSSURL: glyphURL
        )
    }

    /// The packs of `config`. On v0.108+ pass the stylesheet at its `glyphCSSURL` and the sources of
    /// `/api/other/icon-registry`; without those sources the offered packs come from `iconPacks`, with no search terms.
    static func packs(config: BootstrapIconConfig, glyphCSS: String?, registrySources: [[String: Any]]?) -> [ParsedPack] {
        let css = glyphCSS.map { config.css + "\n" + $0 } ?? config.css
        return packs(registrySources: config.registrySources ?? registrySources ?? config.packList, css: css)
    }

    /// The packs in a `/bootstrap` reply that carries them whole (before v0.108), or nil when it carries none.
    static func packs(fromBootstrapJSON data: Data) -> [ParsedPack]? {
        iconConfig(fromBootstrapJSON: data).map { packs(config: $0, glyphCSS: nil, registrySources: nil) }
    }

    static func packs(registrySources: [[String: Any]], css: String) -> [ParsedPack] {
        let sheet = parseStylesheet(css)
        var result: [ParsedPack] = []
        var seen: Set<String> = [bundledPrefix]

        func font(for prefix: String) -> FontFace? {
            guard let family = sheet.familyByPrefix[prefix] else { return nil }
            return sheet.fontFaces[family]
        }

        for source in registrySources {
            guard let prefix = source["prefix"] as? String, IconPackManifest.isValidClassName(prefix),
                  seen.insert(prefix).inserted,
                  let glyphs = sheet.glyphsByPrefix[prefix], let face = font(for: prefix)
            else { continue }
            var icons: [IconPackIcon] = []
            if let entries = source["icons"] as? [[String: Any]] {
                for entry in entries {
                    guard let id = entry["id"] as? String else { continue }
                    let key = Self.key(fromIconId: id, prefix: prefix)
                    guard IconPackManifest.isValidClassName(key), let glyph = glyphs.byKey[key] else { continue }
                    let terms = (entry["terms"] as? [Any])?.compactMap { $0 as? String } ?? []
                    icons.append(IconPackIcon(key: key, glyph: glyph, terms: terms))
                }
            } else {
                // A v0.108 `iconPacks` entry: every glyph in the stylesheet, found by its name only.
                icons = Self.icons(from: glyphs)
            }
            guard !icons.isEmpty else { continue }
            let name = (source["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? prefix
            let icon = (source["icon"] as? String).flatMap(Self.packIconClass)
            result.append(ParsedPack(
                prefix: prefix, title: name, iconClass: icon, isHidden: false, icons: icons,
                metrics: face.metrics, fontURL: face.url, fontMime: face.mime
            ))
        }

        // In the stylesheet but not offered: Trilium's hidden built-in packs.
        for prefix in sheet.prefixOrder where !seen.contains(prefix) {
            guard IconPackManifest.isValidClassName(prefix), let glyphs = sheet.glyphsByPrefix[prefix],
                  let face = font(for: prefix)
            else { continue }
            seen.insert(prefix)
            let icons = Self.icons(from: glyphs)
            guard !icons.isEmpty else { continue }
            result.append(ParsedPack(
                prefix: prefix, title: prefix, iconClass: nil, isHidden: true, icons: icons,
                metrics: face.metrics, fontURL: face.url, fontMime: face.mime
            ))
        }
        return result
    }

    private static func icons(from glyphs: Glyphs) -> [IconPackIcon] {
        glyphs.order.compactMap { key in
            IconPackManifest.isValidClassName(key) ? glyphs.byKey[key].map { IconPackIcon(key: key, glyph: $0, terms: []) } : nil
        }
    }

    /// A pack's own icon as Trilium gives it: a pack note's comes as `"tn-icon <prefix> <key>"`, which is not a class
    /// a note would carry.
    private static func packIconClass(_ value: String) -> String? {
        let tokens = value.split(whereSeparator: \.isWhitespace).filter { $0 != "tn-icon" }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    /// `"ph ph-acorn"` → `"ph-acorn"`.
    private static func key(fromIconId id: String, prefix: String) -> String {
        let tokens = id.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count >= 2, tokens[0] == prefix { return tokens[1] }
        return tokens.last ?? id
    }

    /// `api/attachments/download/<id>` (as Trilium writes a pack note's font URL) → `<id>`.
    static func attachmentId(fromFontURL url: String) -> String? {
        var path = url
        if let parsed = URL(string: url), parsed.scheme != nil { path = parsed.path }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, let index = parts.lastIndex(of: "download"), index == parts.count - 2,
              index >= 2, parts[index - 1] == "attachments", parts[index - 2] == "api"
        else { return nil }
        let id = parts[parts.count - 1]
        return id.isEmpty ? nil : id
    }

    // MARK: - The stylesheet

    struct FontFace: Equatable {
        let family: String
        let url: String
        let mime: String
        let metrics: IconPackMetrics?
    }

    struct Glyphs: Equatable {
        var byKey: [String: String] = [:]
        var order: [String] = []
    }

    struct Stylesheet: Equatable {
        var fontFaces: [String: FontFace] = [:]
        var familyByPrefix: [String: String] = [:]
        var glyphsByPrefix: [String: Glyphs] = [:]
        /// Prefixes in the order their glyph rules first appear.
        var prefixOrder: [String] = []
    }

    // Trilium generates this stylesheet (`generateCss`), so it has a fixed shape: `@font-face { … }` blocks, a
    // `.prefix { font-family: '…' !important; … }` rule per pack, and a `.prefix.key::before { content: "…"; }` rule
    // per icon. Older servers (v0.102–0.105) wrote the glyph unescaped and no metric overrides.
    private static let fontFacePattern = try! NSRegularExpression(pattern: #"@font-face\s*\{([^}]*)\}"#)
    private static let familyPattern = try! NSRegularExpression(pattern: #"font-family\s*:\s*(['"])(.*?)\1"#)
    private static let srcPattern = try! NSRegularExpression(
        pattern: #"src\s*:\s*url\(\s*(['"]?)(.*?)\1\s*\)(?:\s*format\(\s*['"]?([^'")]+)['"]?\s*\))?"#
    )
    private static let ascentPattern = try! NSRegularExpression(pattern: #"ascent-override\s*:\s*([0-9.]+)%"#)
    private static let descentPattern = try! NSRegularExpression(pattern: #"descent-override\s*:\s*([0-9.]+)%"#)
    private static let prefixRulePattern = try! NSRegularExpression(pattern: #"(?<![^\s};])\.([^\s.{}:,\[\]]+)\s*\{([^}]*)\}"#)
    private static let glyphRulePattern = try! NSRegularExpression(
        pattern: #"\.([^\s.{}:,\[\]]+)\.([^\s.{}:,\[\]]+)::?before\s*\{\s*content\s*:\s*"((?:[^"\\]|\\[\s\S])*)"\s*;?\s*\}"#
    )

    static func parseStylesheet(_ css: String) -> Stylesheet {
        var sheet = Stylesheet()
        let ns = css as NSString
        let whole = NSRange(location: 0, length: ns.length)

        for match in fontFacePattern.matches(in: css, range: whole) {
            let body = ns.substring(with: match.range(at: 1))
            guard let family = firstCapture(familyPattern, in: body, group: 2),
                  let srcMatch = srcPattern.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length))
            else { continue }
            let bodyNS = body as NSString
            let url = bodyNS.substring(with: srcMatch.range(at: 2))
            let format = srcMatch.range(at: 3).location == NSNotFound ? nil : bodyNS.substring(with: srcMatch.range(at: 3))
            let ascent = firstCapture(ascentPattern, in: body, group: 1).flatMap(Double.init).map { $0 / 100 }
            let descent = firstCapture(descentPattern, in: body, group: 1).flatMap(Double.init).map { $0 / 100 }
            sheet.fontFaces[family] = FontFace(
                family: family, url: url, mime: mime(forFormat: format, url: url),
                metrics: IconPackMetrics(ascent: ascent, descent: descent)
            )
        }

        for match in prefixRulePattern.matches(in: css, range: whole) {
            let prefix = ns.substring(with: match.range(at: 1))
            let body = ns.substring(with: match.range(at: 2))
            guard sheet.familyByPrefix[prefix] == nil,
                  let family = firstCapture(familyPattern, in: body, group: 2)
            else { continue }
            sheet.familyByPrefix[prefix] = family
        }

        for match in glyphRulePattern.matches(in: css, range: whole) {
            let prefix = ns.substring(with: match.range(at: 1))
            let key = ns.substring(with: match.range(at: 2))
            let glyph = unescapeCSSString(ns.substring(with: match.range(at: 3)))
            guard !glyph.isEmpty else { continue }
            if sheet.glyphsByPrefix[prefix] == nil {
                sheet.glyphsByPrefix[prefix] = Glyphs()
                sheet.prefixOrder.append(prefix)
            }
            if sheet.glyphsByPrefix[prefix]?.byKey[key] == nil {
                sheet.glyphsByPrefix[prefix]?.order.append(key)
            }
            sheet.glyphsByPrefix[prefix]?.byKey[key] = glyph
        }
        return sheet
    }

    /// The text of a CSS string: hex escapes become their code points, an escaped newline goes, and any other
    /// escaped character stands for itself.
    static func unescapeCSSString(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        let scalars = Array(value.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\\", index + 1 < scalars.count else {
                out.append(scalar)
                index += 1
                continue
            }
            var end = index + 1
            while end < scalars.count, end - index - 1 < 6, scalars[end].properties.isASCIIHexDigit { end += 1 }
            if end > index + 1 {
                let hex = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
                out.append(IconPackManifest.cssCodePoint(UInt32(hex, radix: 16) ?? 0))
                index = IconPackManifest.skipEscapeTerminator(scalars, at: end)
            } else if scalars[index + 1] == "\n" {
                index += 2
            } else {
                out.append(scalars[index + 1])
                index += 2
            }
        }
        return String(out)
    }

    static func mime(forFormat format: String?, url: String) -> String {
        switch format?.lowercased() {
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "truetype", "ttf": return "font/ttf"
        case "opentype", "otf": return "font/otf"
        default: break
        }
        let lower = url.lowercased()
        if lower.hasSuffix(".woff2") { return "font/woff2" }
        if lower.hasSuffix(".woff") { return "font/woff" }
        if lower.hasSuffix(".otf") { return "font/otf" }
        return "font/ttf"
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String, group: Int) -> String? {
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range(at: group).location != NSNotFound
        else { return nil }
        return ns.substring(with: match.range(at: group))
    }
}
