import Foundation

/// CSS that draws Trilium v0.106+ inline icons (`<span class="tn-icon bx bx-star"></span>`) in note web views, from the
/// bundled Boxicons and from the server's icon packs (`IconPackRegistry`).
///
/// Glyph rules are generated only for the icons a note holds, and each font used is embedded as a data URL because
/// `file://` font loads fail in WKWebView (see `GeoMapWebViewBoxiconsInjection`). A note without icons gets an empty
/// string, so ordinary notes don't carry any font.
enum TriliumInlineIconStyles {
    static let markerClass = "tn-icon"

    /// Transform classes CKEditor's icon toolbar writes beside the pack's own (`boxicons-compat.css`). Trilium applies
    /// them to any pack's icon.
    private static let transformRules = """
    .tn-icon.bx-rotate-90{transform:rotate(90deg)}
    .tn-icon.bx-rotate-180{transform:rotate(180deg)}
    .tn-icon.bx-rotate-270{transform:rotate(270deg)}
    .tn-icon.bx-flip-horizontal{transform:scaleX(-1)}
    .tn-icon.bx-flip-vertical{transform:scaleY(-1)}
    """

    /// An icon from a pack Trinote doesn't have keeps a faint placeholder rather than vanishing.
    private static let baseRules = """
    .tn-icon{display:inline-block;font-family:'boxicons'!important;font-style:normal;font-weight:normal;\
    font-variant:normal;line-height:1;vertical-align:-0.125em;text-rendering:auto;-webkit-font-smoothing:antialiased}
    .tn-icon::before{content:"\\25C6";opacity:.45}
    """

    private static let fontFace: String? = {
        let url = Bundle.main.url(forResource: "boxicons", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "boxicons", withExtension: "ttf")
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return "@font-face{font-family:'boxicons';src:url('data:font/ttf;base64,\(data.base64EncodedString())') "
            + "format('truetype');font-weight:normal;font-style:normal}"
    }()

    private static let iconClassPattern = try? NSRegularExpression(
        pattern: #"class\s*=\s*["']([^"']*\btn-icon\b[^"']*)["']"#,
        options: [.caseInsensitive]
    )

    /// The stylesheet for the icons in `html`, or `""` when it has none.
    static func css(forHTML html: String) -> String {
        guard let found = scan(html) else { return "" }
        var parts = [baseRules, transformRules]
        if !found.boxiconsRules.isEmpty, let fontFace {
            parts.append(fontFace)
        }
        parts.append(contentsOf: found.boxiconsRules)
        parts.append(contentsOf: packRules(found.packIcons))
        return parts.joined(separator: "\n")
    }

    /// One `::before` rule per distinct Boxicons glyph in `html`; `nil` when `html` holds no inline icon.
    static func glyphRules(forHTML html: String) -> [String]? {
        scan(html)?.boxiconsRules
    }

    /// The stylesheet for the pack icons among `iconClasses` (the bundled Boxicons left out): their fonts and one rule
    /// per icon, for pages that draw icons themselves (the geo map's markers). `""` when none is a pack icon.
    static func packCSS(forIconClasses iconClasses: [String]) -> String {
        var found = PackIcons()
        for iconClass in iconClasses {
            if let icon = IconClassResolver.resolve(iconClass), let pack = icon.pack {
                found.add(pack: pack, iconClass: icon.iconClass, glyph: icon.glyph)
            }
        }
        return packRules(found).joined(separator: "\n")
    }

    // MARK: - Scanning

    private struct Found {
        var boxiconsRules: [String] = []
        var packIcons = PackIcons()
    }

    /// The pack icons a page uses, grouped by pack in the order met.
    private struct PackIcons {
        var order: [String] = []
        var packs: [String: LoadedIconPack] = [:]
        var glyphs: [String: [(key: String, glyph: String)]] = [:]
        private var seen = Set<String>()

        mutating func add(pack: LoadedIconPack, iconClass: String, glyph: String) {
            guard seen.insert(iconClass).inserted else { return }
            if packs[pack.prefix] == nil {
                packs[pack.prefix] = pack
                order.append(pack.prefix)
            }
            let key = iconClass.split(separator: " ").last.map(String.init) ?? iconClass
            glyphs[pack.prefix, default: []].append((key, glyph))
        }
    }

    private static func scan(_ html: String) -> Found? {
        guard html.contains(markerClass), let iconClassPattern else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        let matches = iconClassPattern.matches(in: html, range: range)
        guard !matches.isEmpty else { return nil }

        var found = Found()
        var seenBoxicons = Set<String>()
        for match in matches {
            guard let classRange = Range(match.range(at: 1), in: html) else { continue }
            let classes = String(html[classRange])
            let tokens = classes.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.contains(markerClass) else { continue }
            if let icon = IconClassResolver.resolve(classes) {
                if let pack = icon.pack {
                    found.packIcons.add(pack: pack, iconClass: icon.iconClass, glyph: icon.glyph)
                    continue
                }
            } else if tokens.contains(where: { IconPackRegistry.shared.pack(prefix: $0) != nil && $0 != IconPackBootstrapParser.bundledPrefix }) {
                // A loaded pack's prefix with a key it doesn't have: the placeholder, as in Trilium (nothing).
                continue
            }
            // The glyph class, not a transform class such as `bx-rotate-90`: only catalog keys have a codepoint.
            guard let key = tokens.last(where: { BoxiconsCatalog.codepoints[$0] != nil }),
                  seenBoxicons.insert(key).inserted,
                  let codepoint = BoxiconsCatalog.codepoints[key]
            else { continue }
            found.boxiconsRules.append(".tn-icon.\(key)::before{content:\"\\\(String(codepoint, radix: 16))\";opacity:1}")
        }
        return found
    }

    /// Each pack's `@font-face` (with Trilium's metric overrides), its font family, and one rule per icon. A pack rule
    /// names the prefix too, so it wins over a Boxicons rule for a key of the same name (`bx3 bx-star`).
    private static func packRules(_ icons: PackIcons) -> [String] {
        var rules: [String] = []
        for prefix in icons.order {
            guard let pack = icons.packs[prefix] else { continue }
            rules.append(pack.fontFaceCSS)
            rules.append(".tn-icon.\(prefix){font-family:'\(pack.cssFontFamily)'!important}")
            for (key, glyph) in icons.glyphs[prefix] ?? [] {
                rules.append(".tn-icon.\(prefix).\(key)::before{content:\"\(IconPackManifest.cssEscapedContent(glyph))\";opacity:1}")
            }
        }
        return rules
    }
}
