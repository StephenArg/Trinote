import XCTest
@testable import Trinote

/// Reading Trilium icon packs: a pack note's JSON, and the registry and stylesheet `/bootstrap` hands out (v0.102+).
final class IconPackParsingTests: XCTestCase {

    // MARK: - Manifest

    func testManifestReadsEveryGlyphForm() throws {
        let json = #"""
        {"icons": {
            "ph-acorn": {"glyph": "\uea3f", "terms": ["acorn", "nut"]},
            "ph-book": {"glyph": "\\ea40", "terms": ["book"]},
            "ph-cat": {"glyph": "\\uea41", "terms": []},
            "ph-dog": {"glyph": "\\30 ", "terms": ["zero"]}
        }}
        """#
        let parsed = try XCTUnwrap(IconPackManifest.parse(json))
        let byKey = Dictionary(uniqueKeysWithValues: parsed.icons.map { ($0.key, $0) })
        XCTAssertEqual(byKey["ph-acorn"]?.glyph, "\u{EA3F}")
        XCTAssertEqual(byKey["ph-acorn"]?.name, "acorn")
        XCTAssertEqual(byKey["ph-book"]?.glyph, "\u{EA40}", "a CSS escape copied from the font's stylesheet")
        XCTAssertEqual(byKey["ph-cat"]?.glyph, "\u{EA41}", "\\u written out as text")
        XCTAssertEqual(byKey["ph-cat"]?.name, "ph-cat", "no terms: the key is the name")
        XCTAssertEqual(byKey["ph-dog"]?.glyph, "0", "a short CSS escape ends at its space")
        XCTAssertEqual(parsed.icons.map(\.key), ["ph-acorn", "ph-book", "ph-cat", "ph-dog"])
        XCTAssertNil(parsed.metrics)
    }

    func testManifestSkipsKeysThatCantBeAClassAndEmptyGlyphs() throws {
        let json = #"""
        {"icons": {
            "ok-1": {"glyph": "a"},
            "bad key": {"glyph": "b"},
            "x</style><script>": {"glyph": "c"},
            "dotted.key": {"glyph": "d"},
            "émoji-ok": {"glyph": "e"},
            "no-glyph": {"terms": ["x"]}
        }}
        """#
        let parsed = try XCTUnwrap(IconPackManifest.parse(json))
        XCTAssertEqual(Set(parsed.icons.map(\.key)), ["ok-1", "émoji-ok"])
        XCTAssertEqual(parsed.skippedKeys, ["bad key", "dotted.key", "x</style><script>"])
    }

    func testManifestNeedsAnIconsObject() {
        XCTAssertNil(IconPackManifest.parse("not json"))
        XCTAssertNil(IconPackManifest.parse(#"{"ph-acorn": {"glyph": "a"}}"#), "Trilium needs the icons wrapper too")
        XCTAssertEqual(IconPackManifest.parse(#"{"icons": {}}"#)?.icons, [])
    }

    func testManifestMetricsMustBeUsable() {
        XCTAssertEqual(IconPackManifest.parse(#"{"icons": {}, "metrics": {"ascent": 0.85, "descent": 0.15}}"#)?.metrics,
                       IconPackMetrics(ascent: 0.85, descent: 0.15))
        XCTAssertNil(IconPackManifest.parse(#"{"icons": {}, "metrics": {"ascent": 3, "descent": 0.15}}"#)?.metrics)
        XCTAssertNil(IconPackManifest.parse(#"{"icons": {}, "metrics": {"ascent": "0.8", "descent": 0.2}}"#)?.metrics)
        XCTAssertNil(IconPackManifest.parse(#"{"icons": {}, "metrics": {"ascent": true, "descent": 0.2}}"#)?.metrics)
    }

    func testPrefixRule() {
        XCTAssertTrue(IconPackManifest.isValidClassName("ph"))
        XCTAssertTrue(IconPackManifest.isValidClassName("tn-brand"))
        XCTAssertTrue(IconPackManifest.isValidClassName("my_pack-2"))
        XCTAssertTrue(IconPackManifest.isValidClassName("图标"))
        XCTAssertFalse(IconPackManifest.isValidClassName(""))
        XCTAssertFalse(IconPackManifest.isValidClassName("a b"))
        XCTAssertFalse(IconPackManifest.isValidClassName("a.b"))
        XCTAssertFalse(IconPackManifest.isValidClassName("a\"b"))
    }

    func testDecodeHexEscapesLikeTrilium() {
        XCTAssertEqual(IconPackManifest.decodeHexEscapes(#"\f015"#), "\u{F015}")
        XCTAssertEqual(IconPackManifest.decodeHexEscapes(#"\0"#), "\u{FFFD}", "zero becomes U+FFFD")
        XCTAssertEqual(IconPackManifest.decodeHexEscapes(#"\d800"#), "\u{FFFD}", "a surrogate becomes U+FFFD")
        XCTAssertEqual(IconPackManifest.decodeHexEscapes(#"\zz"#), #"\zz"#, "no hex: the backslash stays")
        XCTAssertEqual(IconPackManifest.decodeHexEscapes("plain"), "plain")
    }

    func testCSSEscapedContentEscapesEverything() {
        XCTAssertEqual(IconPackManifest.cssEscapedContent("\u{EA3F}"), #"\ea3f "#)
        XCTAssertEqual(IconPackManifest.cssEscapedContent("\"<"), #"\22 \3c "#)
    }

    // MARK: - Metrics

    func testMetricPercentagesAsTriliumWritesThem() throws {
        let metrics = try XCTUnwrap(IconPackMetrics(ascent: 0.85, descent: 0.15))
        XCTAssertEqual(metrics.fontFaceDescriptors, "ascent-override:85%;descent-override:15%;line-gap-override:0%")
        XCTAssertEqual(IconPackMetrics.percentage(0.9375), "93.75")
        XCTAssertEqual(IconPackMetrics.percentage(0.123456), "12.35")
        XCTAssertNil(IconPackMetrics(ascent: -0.1, descent: 0.5))
        XCTAssertNil(IconPackMetrics(ascent: .nan, descent: 0.5))
        XCTAssertNil(IconPackMetrics(ascent: 0.5, descent: nil))
    }

    func testVerticalOffsetCentresThePacksBox() throws {
        // The pack's box runs from 0.15 em below the baseline to 0.85 above: its middle is 0.35 em up. A font whose
        // line box is 1.0 em up and 0.3 em down has its middle 0.35 em up too: nothing to move.
        let metrics = try XCTUnwrap(IconPackMetrics(ascent: 0.85, descent: 0.15))
        XCTAssertEqual(metrics.verticalOffset(size: 20, fontAscender: 20, fontDescender: -6), 0, accuracy: 0.0001)
        // A font padded above (ascender 1.2 em): its middle sits higher than the pack's, so the glyph moves up.
        XCTAssertEqual(metrics.verticalOffset(size: 20, fontAscender: 24, fontDescender: -6), -2, accuracy: 0.0001)
        // Padded below: the glyph moves down.
        XCTAssertEqual(metrics.verticalOffset(size: 20, fontAscender: 20, fontDescender: -10), 2, accuracy: 0.0001)
    }

    // MARK: - Bootstrap

    /// The stylesheet a current server (v0.106+) generates: Boxicons, a pack note's pack, a hidden built-in pack and the
    /// task-state rules that follow them.
    private static let currentCSS = """
                @font-face {
                    font-family: 'boxicons';
                    font-weight: normal;
                    font-style: normal;
                    src: url('assets/v0.109.0/fonts/boxicons.woff2') format('woff2');
                    ascent-override: 93.75%;
                    descent-override: 6.25%;
                    line-gap-override: 0%;
                }

                .bx {
                    font-family: 'boxicons' !important;
                    line-height: 1;
                }

                .bx.bx-star::before { content: "\u{EB82}"; }


                @font-face {
                    font-family: 'trilium-icon-pack-ph';
                    font-weight: normal;
                    font-style: normal;
                    src: url('api/attachments/download/attPh123') format('woff2');
                    ascent-override: 85%;
                    descent-override: 15%;
                    line-gap-override: 0%;
                }

                .ph {
                    font-family: 'trilium-icon-pack-ph' !important;
                    font-weight: normal;
                    display: inline-block;
                }

                .ph.ph-acorn::before { content: "\u{EA3F}"; }
    .ph.ph-quote::before { content: "\\22 "; }
    .ph.ph-lt::before { content: "\\3c "; }


                @font-face {
                    font-family: 'brand-icons';
                    font-weight: normal;
                    font-style: normal;
                    src: url('assets/v0.109.0/fonts/brand-icons.woff2') format('woff2');
                }

                .tn-brand {
                    font-family: 'brand-icons' !important;
                }

                .tn-brand.tn-brand-openai::before { content: "\u{F101}"; }

    [data-trilium-task-state="done"], .tn-task-checkbox[data-trilium-task-state="done"] {
                --task-state-glyph: "\\eb7b ";
                --task-state-glyph-font-family: "boxicons";
            }
    """

    private static let registry: [[String: Any]] = [
        ["prefix": "bx", "name": "Boxicons", "icon": "bx bx-package", "icons": [["id": "bx bx-star", "terms": ["star"]]]],
        ["prefix": "ph", "name": "Phosphor Icons", "icon": "ph ph-acorn", "icons": [
            ["id": "ph ph-acorn", "terms": ["acorn", "nut"]],
            ["id": "ph ph-quote", "terms": ["quote"]],
            ["id": "ph ph-lt", "terms": []],
            ["id": "ph ph-missing", "terms": ["no rule for this one"]],
        ]],
    ]

    func testBootstrapPacksCarryTheServersRules() throws {
        let packs = IconPackBootstrapParser.packs(registrySources: Self.registry, css: Self.currentCSS)
        XCTAssertEqual(packs.map(\.prefix), ["ph", "tn-brand"], "Boxicons is bundled; the hidden pack follows the offered ones")

        let phosphor = packs[0]
        XCTAssertEqual(phosphor.title, "Phosphor Icons")
        XCTAssertEqual(phosphor.iconClass, "ph ph-acorn")
        XCTAssertFalse(phosphor.isHidden)
        XCTAssertEqual(phosphor.icons.map(\.key), ["ph-acorn", "ph-quote", "ph-lt"], "the registry's order; an icon without a rule is left out")
        XCTAssertEqual(phosphor.icons.map(\.glyph), ["\u{EA3F}", "\"", "<"])
        XCTAssertEqual(phosphor.icons.first?.terms, ["acorn", "nut"])
        XCTAssertEqual(phosphor.metrics, IconPackMetrics(ascent: 0.85, descent: 0.15))
        XCTAssertEqual(phosphor.fontURL, "api/attachments/download/attPh123")
        XCTAssertEqual(phosphor.fontAttachmentId, "attPh123")
        XCTAssertEqual(phosphor.fontMime, "font/woff2")

        let brands = packs[1]
        XCTAssertTrue(brands.isHidden)
        XCTAssertEqual(brands.icons.map(\.key), ["tn-brand-openai"])
        XCTAssertNil(brands.metrics)
        XCTAssertNil(brands.fontAttachmentId)
        XCTAssertEqual(brands.fontURL, "assets/v0.109.0/fonts/brand-icons.woff2")
    }

    func testOlderServersStylesheetWithRawGlyphsAndNoOverrides() {
        // v0.102–0.105: the glyph unescaped, a TrueType font, no metrics.
        let css = """
        @font-face {
            font-family: 'trilium-icon-pack-mdi';
            src: url('api/attachments/download/mdiFont') format('truetype');
        }
        .mdi {
            font-family: 'trilium-icon-pack-mdi' !important;
        }
        .mdi.mdi-home::before { content: "\u{F02DC}"; }
        .mdi.mdi-copied::before { content: "\\f0193"; }
        """
        let packs = IconPackBootstrapParser.packs(
            registrySources: [["prefix": "mdi", "name": "MDI", "icon": "", "icons": [
                ["id": "mdi mdi-home", "terms": ["home"]], ["id": "mdi mdi-copied", "terms": ["copied"]],
            ]]],
            css: css
        )
        XCTAssertEqual(packs.count, 1)
        XCTAssertEqual(packs.first?.icons.map(\.glyph), ["\u{F02DC}", "\u{F0193}"])
        XCTAssertNil(packs.first?.metrics)
        XCTAssertNil(packs.first?.iconClass, "an empty icon is no icon")
        XCTAssertEqual(packs.first?.fontMime, "font/ttf")
    }

    func testBootstrapReplyWithoutIconPacks() {
        XCTAssertNil(IconPackBootstrapParser.packs(fromBootstrapJSON: Data(#"{"csrfToken": "x"}"#.utf8)), "a server before v0.102")
        XCTAssertNil(IconPackBootstrapParser.packs(fromBootstrapJSON: Data(#"{"loggedIn": false, "iconPackCss": ""}"#.utf8)))
        XCTAssertNil(IconPackBootstrapParser.packs(fromBootstrapJSON: Data("<html>".utf8)))
        XCTAssertEqual(IconPackBootstrapParser.packs(fromBootstrapJSON: Data(#"{"iconPackCss": "", "iconRegistry": {"sources": []}}"#.utf8)), [])
    }

    func testBootstrapJSONEndToEnd() throws {
        let json: [String: Any] = ["csrfToken": "t", "iconRegistry": ["sources": Self.registry], "iconPackCss": Self.currentCSS]
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(IconPackBootstrapParser.packs(fromBootstrapJSON: data)?.map(\.prefix), ["ph", "tn-brand"])
    }

    // MARK: Trilium v0.108+: fonts in the reply, glyphs and terms elsewhere

    /// `iconPackCss` as v0.108.1 sends it: fonts and `.prefix` rules only.
    private static let splitFontCSS = """
            @font-face {
                font-family: 'boxicons';
                src: url('assets/v0.108.1/fonts/boxicons.woff2') format('woff2');
                ascent-override: 93.75%;
                descent-override: 6.25%;
                line-gap-override: 0%;
            }

            .bx {
                font-family: 'boxicons' !important;
            }

            @font-face {
                font-family: 'brand-icons';
                src: url('assets/v0.108.1/fonts/brand-icons.woff2') format('woff2');
                ascent-override: 85%;
                descent-override: 15%;
                line-gap-override: 0%;
            }

            .tn-brand {
                font-family: 'brand-icons' !important;
            }

            @font-face {
                font-family: 'trilium-icon-pack-probe';
                src: url('api/attachments/download/Da7uhgofXYCy') format('woff2');
                ascent-override: 85%;
                descent-override: 15%;
                line-gap-override: 0%;
            }

            .probe {
                font-family: 'trilium-icon-pack-probe' !important;
            }

    [data-trilium-task-state="doing"], .tn-task-checkbox[data-trilium-task-state="doing"] {
                --task-state-glyph: "\u{EB82}";
                --task-state-glyph-font-family: "boxicons";
            }
    """

    /// `api/icon-packs.css` as v0.108.1 serves it: one line per glyph, unescaped.
    private static let splitGlyphCSS = """
    .bx.bx-child::before { content: "\u{EA1A}"; }
    .tn-brand.tn-brand-openai::before { content: "\u{F101}"; }
    .probe.tn-brand-anthropic::before { content: "\u{F102}"; }
    .probe.tn-brand-openai::before { content: "\u{F101}"; }
    """

    private static func splitBootstrapData(iconPacks: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "loggedIn": true,
            "csrfToken": "t",
            "iconPacks": iconPacks,
            "iconPackCss": splitFontCSS,
            "iconPackGlyphCssUrl": "api/icon-packs.css?v=79b542923f45c1834adcbf7ba39e668a",
        ] as [String: Any])
    }

    private static let splitPackList: [[String: Any]] = [
        ["prefix": "bx", "name": "Boxicons", "icon": "bx bx-package"],
        ["prefix": "probe", "name": "Probe Brands", "icon": "tn-icon probe tn-brand-openai"],
    ]

    func testSplitBootstrapNeedsTheGlyphStylesheet() throws {
        let config = try XCTUnwrap(IconPackBootstrapParser.iconConfig(fromBootstrapJSON: Self.splitBootstrapData(iconPacks: Self.splitPackList)))
        XCTAssertTrue(config.needsGlyphStylesheet)
        XCTAssertEqual(config.glyphCSSURL, "api/icon-packs.css?v=79b542923f45c1834adcbf7ba39e668a")
        XCTAssertNil(config.registrySources)
        XCTAssertTrue(config.offersPacksOfItsOwn)
        XCTAssertEqual(IconPackBootstrapParser.packs(config: config, glyphCSS: nil, registrySources: nil), [], "no glyphs, no packs")

        let onlyBoxicons = try XCTUnwrap(IconPackBootstrapParser.iconConfig(
            fromBootstrapJSON: Self.splitBootstrapData(iconPacks: [Self.splitPackList[0]])
        ))
        XCTAssertFalse(onlyBoxicons.offersPacksOfItsOwn, "the icon registry isn't worth reading for Boxicons alone")
    }

    func testSplitBootstrapWithTheIconRegistry() throws {
        let config = try XCTUnwrap(IconPackBootstrapParser.iconConfig(fromBootstrapJSON: Self.splitBootstrapData(iconPacks: Self.splitPackList)))
        let registry: [[String: Any]] = [
            ["prefix": "bx", "name": "Boxicons", "icon": "bx bx-package", "icons": [["id": "bx bx-child", "terms": ["child"]]]],
            ["prefix": "probe", "name": "Probe Brands", "icon": "tn-icon probe tn-brand-openai", "icons": [
                ["id": "probe tn-brand-anthropic", "terms": ["anthropic"]],
                ["id": "probe tn-brand-openai", "terms": ["openai", "chatgpt"]],
            ]],
        ]
        let packs = IconPackBootstrapParser.packs(config: config, glyphCSS: Self.splitGlyphCSS, registrySources: registry)
        XCTAssertEqual(packs.map(\.prefix), ["probe", "tn-brand"])

        let probe = packs[0]
        XCTAssertFalse(probe.isHidden)
        XCTAssertEqual(probe.title, "Probe Brands")
        XCTAssertEqual(probe.iconClass, "probe tn-brand-openai", "Trilium's tn-icon class is dropped")
        XCTAssertEqual(probe.icons.map(\.key), ["tn-brand-anthropic", "tn-brand-openai"])
        XCTAssertEqual(probe.icons.map(\.glyph), ["\u{F102}", "\u{F101}"])
        XCTAssertEqual(probe.icons.last?.terms, ["openai", "chatgpt"])
        XCTAssertEqual(probe.metrics, IconPackMetrics(ascent: 0.85, descent: 0.15))
        XCTAssertEqual(probe.fontAttachmentId, "Da7uhgofXYCy")

        let brands = packs[1]
        XCTAssertTrue(brands.isHidden, "not in iconPacks: drawn but not offered")
        XCTAssertEqual(brands.icons.map(\.key), ["tn-brand-openai"])
        XCTAssertEqual(brands.fontURL, "assets/v0.108.1/fonts/brand-icons.woff2")
    }

    func testSplitBootstrapWithoutTheIconRegistry() throws {
        // The registry couldn't be read: the offered packs still come from iconPacks, found by name only.
        let config = try XCTUnwrap(IconPackBootstrapParser.iconConfig(fromBootstrapJSON: Self.splitBootstrapData(iconPacks: Self.splitPackList)))
        let packs = IconPackBootstrapParser.packs(config: config, glyphCSS: Self.splitGlyphCSS, registrySources: nil)
        XCTAssertEqual(packs.map(\.prefix), ["probe", "tn-brand"])
        XCTAssertFalse(packs[0].isHidden)
        XCTAssertEqual(packs[0].icons.map(\.key), ["tn-brand-anthropic", "tn-brand-openai"])
        XCTAssertEqual(packs[0].icons.first?.terms, [])
        XCTAssertTrue(packs[1].isHidden)
    }

    func testAttachmentIdFromFontURL() {
        XCTAssertEqual(IconPackBootstrapParser.attachmentId(fromFontURL: "api/attachments/download/abc123"), "abc123")
        XCTAssertEqual(IconPackBootstrapParser.attachmentId(fromFontURL: "/trilium/api/attachments/download/abc123"), "abc123")
        XCTAssertEqual(IconPackBootstrapParser.attachmentId(fromFontURL: "https://notes.example/api/attachments/download/x9"), "x9")
        XCTAssertNil(IconPackBootstrapParser.attachmentId(fromFontURL: "assets/v0.109.0/fonts/brand-icons.woff2"))
        XCTAssertNil(IconPackBootstrapParser.attachmentId(fromFontURL: "api/attachments/download/"))
    }

    func testUnescapeCSSString() {
        XCTAssertEqual(IconPackBootstrapParser.unescapeCSSString(#"\ea3f"#), "\u{EA3F}")
        XCTAssertEqual(IconPackBootstrapParser.unescapeCSSString(#"\ea3f x"#), "\u{EA3F}x")
        XCTAssertEqual(IconPackBootstrapParser.unescapeCSSString(#"\"\\"#), "\"\\")
        XCTAssertEqual(IconPackBootstrapParser.unescapeCSSString(#"\26 \3c "#), "&<")
    }
}
