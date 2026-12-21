import XCTest
@testable import Trinote

/// Loading, keeping and drawing a server's icon packs. The bundled Boxicons font stands in for a pack's font.
@MainActor
final class IconPackStoreTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    private static let starGlyph = String(Character(Unicode.Scalar(BoxiconsCatalog.codepoints["bx-star"]!)!))
    private static let heartGlyph = String(Character(Unicode.Scalar(BoxiconsCatalog.codepoints["bx-heart"]!)!))

    private static var fontData: Data {
        let url = Bundle.main.url(forResource: "boxicons", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "boxicons", withExtension: "ttf")
        return try! Data(contentsOf: url!)
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("IconPackStoreTests-\(UUID().uuidString)")
        suiteName = "IconPackStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        IconPackRegistry.shared.replace(with: [])
    }

    private func makeStore(registry: IconPackRegistry = IconPackRegistry()) -> IconPackStore {
        IconPackStore(registry: registry, baseDirectory: directory, defaults: defaults)
    }

    /// A pack named like Boxicons 3: its keys are Boxicons names, under its own prefix.
    private static func bootstrapPack(prefix: String = "bx3", fontURL: String = "api/attachments/download/att3",
                                      hidden: Bool = false) -> IconPackBootstrapParser.ParsedPack {
        IconPackBootstrapParser.ParsedPack(
            prefix: prefix, title: "Boxicons 3", iconClass: "\(prefix) bx-star", isHidden: hidden,
            icons: [
                IconPackIcon(key: "bx-star", glyph: starGlyph, terms: ["star", "favourite"]),
                IconPackIcon(key: "bx-heart", glyph: heartGlyph, terms: ["heart"]),
                IconPackIcon(key: "bx-nothing", glyph: "\u{10FFFD}", terms: ["not in the font"]),
            ],
            metrics: IconPackMetrics(ascent: 0.85, descent: 0.15),
            fontURL: fontURL, fontMime: "font/ttf"
        )
    }

    private static func loadedPack(prefix: String = "bx3", hidden: Bool = false) -> LoadedIconPack {
        let pack = bootstrapPack(prefix: prefix, hidden: hidden)
        let definition = IconPackDefinition(
            prefix: pack.prefix, title: pack.title, iconClass: pack.iconClass, isHidden: hidden, icons: pack.icons,
            metrics: pack.metrics, fontMime: "font/ttf", fontFileName: "\(prefix).ttf"
        )
        return LoadedIconPack(definition: definition, fontData: fontData)!
    }

    // MARK: - Fonts and resolving

    func testPackKeepsOnlyIconsItsFontDraws() {
        let pack = Self.loadedPack()
        XCTAssertEqual(pack.icons.map(\.key), ["bx-star", "bx-heart"])
        XCTAssertNil(pack.glyphByKey["bx-nothing"])
        XCTAssertEqual(pack.cssFontFamily, "trilium-icon-pack-bx3")
        XCTAssertNotEqual(pack.verticalOffset(size: 20), 0, "Boxicons' own box isn't the 0.85/0.15 one")
    }

    func testGlyphsAboveUFFFFCountAsDrawn() {
        // CoreText's answer for a character above U+FFFF: the glyph, then 0 for the second UTF-16 unit.
        XCTAssertTrue(IconPackFont.everyCharacterHasAGlyph("\u{F01C9}", glyphs: [2096, 0]), "Material Design Icons")
        XCTAssertFalse(IconPackFont.everyCharacterHasAGlyph("\u{F01C9}", glyphs: [0, 0]))
        XCTAssertTrue(IconPackFont.everyCharacterHasAGlyph("\u{EB9A}", glyphs: [12]))
        XCTAssertFalse(IconPackFont.everyCharacterHasAGlyph("\u{EB9A}", glyphs: [0]))
        XCTAssertTrue(IconPackFont.everyCharacterHasAGlyph("\u{EB9A}\u{F01C9}", glyphs: [12, 30, 0]))
        XCTAssertFalse(IconPackFont.everyCharacterHasAGlyph("\u{F01C9}\u{EB9A}", glyphs: [30, 0, 0]))
        XCTAssertFalse(IconPackFont.everyCharacterHasAGlyph("", glyphs: []))
    }

    func testResolverPrefersThePackNamedInTheClass() throws {
        let registry = IconPackRegistry()
        registry.replace(with: [Self.loadedPack()])

        let fromPack = try XCTUnwrap(IconClassResolver.resolve("bx3 bx-star", registry: registry))
        XCTAssertEqual(fromPack.iconClass, "bx3 bx-star")
        XCTAssertEqual(fromPack.pack?.prefix, "bx3", "never the bundled Boxicons 2 glyph of the same name")

        XCTAssertEqual(IconClassResolver.resolve("tn-icon bx3 bx-heart bx-rotate-90", registry: registry)?.iconClass, "bx3 bx-heart")
        XCTAssertNil(IconClassResolver.resolve("bx3 bx-calendar", registry: registry), "a loaded pack without that key draws nothing")

        let boxicons = try XCTUnwrap(IconClassResolver.resolve("bx bx-star", registry: registry))
        XCTAssertNil(boxicons.pack)
        XCTAssertEqual(boxicons.iconClass, "bx bx-star")

        XCTAssertEqual(IconClassResolver.resolve("ph ph-acorn", registry: registry)?.iconClass, nil, "a pack Trinote lacks")
        XCTAssertEqual(IconClassResolver.resolve("mdi bx-star", registry: registry)?.iconClass, "bx bx-star",
                       "an unknown pack's class is left to Boxicons, as before")
        XCTAssertNil(IconClassResolver.resolve("bx bx-empty", registry: registry))
        XCTAssertNil(IconClassResolver.resolve(nil, registry: registry))
    }

    // MARK: - Reading the server

    func testBootstrapRefreshDownloadsOnlyChangedFonts() async throws {
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success([Self.bootstrapPack()]))
        await mock.setAttachment(TestFixtures.attachmentResponse(attachmentId: "att3", ownerId: "packNote", mime: "font/ttf"))
        await mock.setAttachmentBytes(id: "att3", Self.fontData)

        let registry = IconPackRegistry()
        let store = makeStore(registry: registry)
        await store.refresh(client: mock, profileId: "p1")

        XCTAssertEqual(registry.prefixes, ["bx3"])
        XCTAssertEqual(registry.pack(prefix: "bx3")?.definition.noteId, "packNote", "the font's owner is the pack note")
        XCTAssertEqual(store.pickablePacks.map(\.prefix), ["bx3"])
        XCTAssertEqual(store.revision, 1)
        let firstCalls = await mock.attachmentContentCalls
        XCTAssertEqual(firstCalls, ["att3"])

        await store.refresh(client: mock, profileId: "p1")
        let secondCalls = await mock.attachmentContentCalls
        XCTAssertEqual(secondCalls, ["att3"], "the same blob isn't downloaded again")
        XCTAssertEqual(store.revision, 1, "nothing changed")

        let ids = IconPackStore.rememberedIds(profileId: "p1", defaults: defaults)
        XCTAssertEqual(ids.noteIds, ["packNote"])
        XCTAssertEqual(ids.attachmentIds, ["att3"])
    }

    func testRecentRefreshIsSkippedUnlessAsked() async {
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success([]))
        let store = makeStore()
        await store.refresh(client: mock, profileId: "p1")
        await store.refresh(client: mock, profileId: "p1", maxAge: 3600)
        var calls = await mock.iconPackBootstrapCalls
        XCTAssertEqual(calls, 1)
        await store.refresh(client: mock, profileId: "p1")
        calls = await mock.iconPackBootstrapCalls
        XCTAssertEqual(calls, 2)
    }

    func testAReadByAnEarlierBuildIsNotRecent() async {
        // Builds that couldn't read Trilium v0.108's packs stamped the read with a bare date.
        defaults.set(Date(), forKey: "iconPackRefreshedAt.p1")
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success([]))
        let store = makeStore()
        await store.refresh(client: mock, profileId: "p1", maxAge: 3600)
        let calls = await mock.iconPackBootstrapCalls
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("p1").path),
                       "nothing is kept for a server without packs")
    }

    func testHiddenBuiltInPackFontComesFromTheServersAssets() async {
        let mock = MockTriliumClient()
        let url = "assets/v0.109.0/fonts/brand-icons.ttf"
        await mock.setIconPackBootstrapResult(.success([Self.bootstrapPack(prefix: "tn-brand", fontURL: url, hidden: true)]))
        await mock.setServerAssetResult(path: url, .success(Self.fontData))

        let registry = IconPackRegistry()
        let store = makeStore(registry: registry)
        await store.refresh(client: mock, profileId: "p1")

        XCTAssertEqual(registry.prefixes, ["tn-brand"])
        XCTAssertTrue(store.pickablePacks.isEmpty, "a hidden pack is never offered")
        XCTAssertNotNil(IconClassResolver.resolve("tn-brand bx-heart", registry: registry))

        await store.refresh(client: mock, profileId: "p1")
        let calls = await mock.serverAssetCalls
        XCTAssertEqual(calls, [url], "the same URL (the same server version) isn't fetched again")
    }

    func testFallbackReadsPackNotesWithTriliumsRules() async throws {
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success(nil))
        await mock.setSearchNoteIds(["good", "locked", "dupe", "badPrefix", "noFont"], forQuery: "#iconPack")
        func note(_ id: String, protected: Bool = false) -> TreeLoadNoteRow {
            TreeLoadNoteRow(noteId: id, title: "Pack \(id)", isProtected: protected, type: "file", mime: "application/json", blobId: nil, isDeleted: false)
        }
        func label(_ id: String, _ name: String, _ value: String) -> TreeLoadAttributeRow {
            TreeLoadAttributeRow(attributeId: "\(id)-\(name)", noteId: id, type: "label", name: name, value: value, position: 0, isInheritable: false)
        }
        await mock.setBatchTreeLoadResponse(TreeLoadResponse(
            notes: [note("good"), note("locked", protected: true), note("dupe"), note("badPrefix"), note("noFont")],
            branches: [],
            attributes: [
                label("good", "iconPack", "mine"), label("good", "iconClass", "mine bx-star"),
                label("locked", "iconPack", "locked"),
                label("dupe", "iconPack", "mine"),
                label("badPrefix", "iconPack", "has space"),
                label("noFont", "iconPack", "nofont"),
            ]
        ), for: ["good", "locked", "dupe", "badPrefix", "noFont"])
        let manifest = Data(#"{"icons": {"bx-star": {"glyph": "\#(Self.starGlyph)", "terms": ["star"]}}, "metrics": {"ascent": 0.8, "descent": 0.2}}"#.utf8)
        for id in ["good", "locked", "dupe", "badPrefix", "noFont"] {
            await mock.setNoteContentResult(id, .success(manifest))
        }
        let woff = TestFixtures.attachmentResponse(attachmentId: "goodWoff", ownerId: "good", mime: "font/woff")
        let ttf = TestFixtures.attachmentResponse(attachmentId: "goodTtf", ownerId: "good", mime: "font/ttf")
        await mock.setAttachments(noteId: "good", [ttf, woff])
        await mock.setAttachments(noteId: "dupe", [TestFixtures.attachmentResponse(attachmentId: "dupeTtf", ownerId: "dupe", mime: "font/ttf")])
        await mock.setAttachments(noteId: "noFont", [TestFixtures.attachmentResponse(attachmentId: "png", ownerId: "noFont", mime: "image/png")])
        await mock.setAttachmentBytes(id: "goodWoff", Self.fontData)

        let registry = IconPackRegistry()
        let store = makeStore(registry: registry)
        await store.refresh(client: mock, profileId: "p1")

        XCTAssertEqual(registry.prefixes, ["mine"], "protected, duplicate, badly named and fontless packs are left out")
        let pack = try XCTUnwrap(registry.pack(prefix: "mine"))
        XCTAssertEqual(pack.title, "Pack good")
        XCTAssertEqual(pack.definition.iconClass, "mine bx-star")
        XCTAssertEqual(pack.definition.fontAttachmentId, "goodWoff", "WOFF before TrueType")
        XCTAssertEqual(pack.metrics, IconPackMetrics(ascent: 0.8, descent: 0.2))
        XCTAssertEqual(pack.definition.noteId, "good")
    }

    func testPacksAreKeptOnTheDeviceAndForgotten() async throws {
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success([Self.bootstrapPack()]))
        await mock.setAttachmentBytes(id: "att3", Self.fontData)
        await makeStore().refresh(client: mock, profileId: "p1")

        // A later launch, offline.
        let registry = IconPackRegistry()
        let store = makeStore(registry: registry)
        store.activate(profileId: "p1")
        await store.waitUntilLoaded()
        XCTAssertEqual(registry.prefixes, ["bx3"])
        XCTAssertEqual(registry.pack(prefix: "bx3")?.icons.count, 2)

        // Another server has none.
        store.activate(profileId: "p2")
        XCTAssertTrue(registry.isEmpty, "the other server's packs go at once")
        await store.waitUntilLoaded()
        XCTAssertTrue(registry.isEmpty)

        IconPackStore.forget(profileId: "p1", defaults: defaults, baseDirectory: directory)
        let fresh = IconPackRegistry()
        let freshStore = makeStore(registry: fresh)
        freshStore.activate(profileId: "p1")
        await freshStore.waitUntilLoaded()
        XCTAssertTrue(fresh.isEmpty)
        XCTAssertTrue(IconPackStore.rememberedIds(profileId: "p1", defaults: defaults).attachmentIds.isEmpty)
    }

    func testAFailedReadKeepsWhatIsHeld() async {
        let mock = MockTriliumClient()
        await mock.setIconPackBootstrapResult(.success([Self.bootstrapPack()]))
        await mock.setAttachmentBytes(id: "att3", Self.fontData)
        let registry = IconPackRegistry()
        let store = makeStore(registry: registry)
        await store.refresh(client: mock, profileId: "p1")

        await mock.setIconPackBootstrapResult(.failure(APIError.invalidResponse))
        await store.refresh(client: mock, profileId: "p1")
        XCTAssertEqual(registry.prefixes, ["bx3"])
    }

    func testFontFileNames() {
        XCTAssertEqual(IconPackStore.fontFileName(prefix: "ph-fill", mime: "font/woff2"), "ph-fill.woff2")
        XCTAssertEqual(IconPackStore.fontFileName(prefix: "图", mime: "font/ttf"), "%56fe.ttf")
    }

    // MARK: - Sync

    func testSyncSignal() {
        let signal = IconPackSyncSignal(knownNoteIds: ["pack"], knownAttachmentIds: ["font"])
        XCTAssertTrue(signal.touches(entityName: "notes", entityId: "pack", row: nil), "the manifest changed")
        XCTAssertFalse(signal.touches(entityName: "notes", entityId: "other", row: nil))
        XCTAssertTrue(signal.touches(entityName: "attributes", entityId: "a1", row: ["noteId": "new", "name": "iconPack"]), "a new pack")
        XCTAssertTrue(signal.touches(entityName: "attributes", entityId: "a2", row: ["noteId": "x", "name": "disabled:iconPack"]), "a pack turned off")
        XCTAssertTrue(signal.touches(entityName: "attributes", entityId: "a3", row: ["noteId": "pack", "name": "iconClass"]))
        XCTAssertFalse(signal.touches(entityName: "attributes", entityId: "a4", row: ["noteId": "x", "name": "iconClass"]))
        XCTAssertTrue(signal.touches(entityName: "attachments", entityId: "font", row: nil), "the font was replaced")
        XCTAssertFalse(signal.touches(entityName: "attachments", entityId: "other", row: nil))
        XCTAssertFalse(signal.touches(entityName: "branches", entityId: "pack", row: nil))
    }

    // MARK: - Web views

    func testInlineIconStylesEmbedThePack() {
        IconPackRegistry.shared.replace(with: [Self.loadedPack()])
        let css = TriliumInlineIconStyles.css(forHTML: #"<p><span class="tn-icon bx3 bx-star"></span> and <span class="tn-icon bx bx-home"></span></p>"#)
        XCTAssertTrue(css.contains("@font-face{font-family:'trilium-icon-pack-bx3';src:url('data:font/ttf;base64,"))
        XCTAssertTrue(css.contains("ascent-override:85%;descent-override:15%;line-gap-override:0%"))
        XCTAssertTrue(css.contains(".tn-icon.bx3{font-family:'trilium-icon-pack-bx3'!important}"))
        let escaped = IconPackManifest.cssEscapedContent(Self.starGlyph)
        XCTAssertTrue(css.contains(".tn-icon.bx3.bx-star::before{content:\"\(escaped)\";opacity:1}"))
        XCTAssertFalse(css.contains(".tn-icon.bx-star::before"), "the pack's icon gets no Boxicons rule")
        XCTAssertTrue(css.contains(".tn-icon.bx-home::before"), "Boxicons still draw")
    }

    func testBoxiconsOnlyNotesAreUnchanged() {
        IconPackRegistry.shared.replace(with: [Self.loadedPack()])
        let html = #"<span class="tn-icon bx bx-star"></span>"#
        let css = TriliumInlineIconStyles.css(forHTML: html)
        XCTAssertFalse(css.contains("trilium-icon-pack"))
        XCTAssertEqual(TriliumInlineIconStyles.glyphRules(forHTML: html)?.count, 1)
        XCTAssertEqual(TriliumInlineIconStyles.css(forHTML: "<p>No icons</p>"), "")
    }

    func testPackCSSForMarkers() {
        IconPackRegistry.shared.replace(with: [Self.loadedPack()])
        let css = TriliumInlineIconStyles.packCSS(forIconClasses: ["tn-icon bx3 bx-heart", "tn-icon bx bx-map-pin", "tn-icon bx3 bx-heart"])
        XCTAssertEqual(css.components(separatedBy: "::before").count - 1, 1, "one rule, Boxicons left to the map's own lookup")
        XCTAssertEqual(TriliumInlineIconStyles.packCSS(forIconClasses: ["tn-icon bx bx-map-pin"]), "")
    }
}
