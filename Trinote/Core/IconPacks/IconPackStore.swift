import Foundation
import Observation

/// The active server's icon packs (Trilium v0.102+), kept on the device so their icons draw offline too.
///
/// A refresh reads the packs the way Trilium's own web client gets them, from `GET /bootstrap` (the server has already
/// applied its rules there, and its hidden built-in packs are included). Where Trinote must not call `/bootstrap` (an
/// SSO hand-off session), it reads the `#iconPack` notes itself. Fonts are downloaded only when they changed. Refreshes
/// happen after sign-in, on reconnect when the last one is old, when a sync pull touches a pack (`IconPackSyncSignal`),
/// and when the icon picker opens.
@Observable
@MainActor
final class IconPackStore {
    static let shared = IconPackStore()

    /// Bumped whenever the packs change, so icons redraw.
    private(set) var revision = 0
    private(set) var isRefreshing = false

    @ObservationIgnored private(set) var profileId: String?
    @ObservationIgnored private var definitions: [IconPackDefinition] = []
    @ObservationIgnored private let registry: IconPackRegistry
    @ObservationIgnored private let baseDirectory: URL
    @ObservationIgnored private let defaults: UserDefaults
    /// Fonts of pack notes that aren't in use (disabled, protected, or new), fetched for their preview.
    @ObservationIgnored private var previewFonts: [String: IconPackFont] = [:]
    @ObservationIgnored private var refreshAgain = false
    /// Reading the kept packs off the main thread (a big pack's list and font take a moment).
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(
        registry: IconPackRegistry = .shared,
        baseDirectory: URL = IconPackStore.defaultDirectory,
        defaults: UserDefaults = .standard
    ) {
        self.registry = registry
        self.baseDirectory = baseDirectory
        self.defaults = defaults
    }

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("IconPacks", isDirectory: true)
    }

    /// The packs the icon picker offers, in the server's order.
    var pickablePacks: [LoadedIconPack] {
        _ = revision
        return registry.pickablePacks
    }

    // MARK: - Profile

    /// Switches to `profileId`'s packs as last kept on the device. The other server's packs go at once; the kept ones
    /// are read off the main thread, so launch isn't held up (`waitUntilLoaded()`).
    func activate(profileId: String?) {
        guard profileId != self.profileId else { return }
        self.profileId = profileId
        previewFonts = [:]
        definitions = []
        loadTask?.cancel()
        loadTask = nil
        publish([])
        guard let profileId else { return }
        let directory = profileDirectory(profileId)
        loadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { Self.loadSnapshot(in: directory) }.value
            guard let self, !Task.isCancelled, self.profileId == profileId else { return }
            self.definitions = loaded.map(\.definition)
            self.publish(loaded)
        }
    }

    /// Waits for the kept packs to be read after `activate`.
    func waitUntilLoaded() async {
        await loadTask?.value
    }

    // MARK: - Reading the server

    /// Reads the server's packs, unless the last read is younger than `maxAge`. A read already running is followed by
    /// one more, so a change made meanwhile isn't missed. A failed read keeps what is held.
    func refresh(client: any TriliumClientProtocol, profileId: String, maxAge: TimeInterval = 0) async {
        activate(profileId: profileId)
        if maxAge > 0, let last = lastRefreshDate(profileId: profileId), Date().timeIntervalSince(last) < maxAge { return }
        // What is kept decides which fonts need downloading.
        await waitUntilLoaded()
        guard self.profileId == profileId else { return }
        guard !isRefreshing else {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            await performRefresh(client: client, profileId: profileId)
        } while refreshAgain && self.profileId == profileId
    }

    private func performRefresh(client: any TriliumClientProtocol, profileId: String) async {
        let sources: [PackSource]
        do {
            if let packs = try await client.fetchIconPacksFromBootstrap() {
                sources = packs.map(PackSource.init(bootstrap:))
            } else {
                sources = try await Self.readPackNotes(client: client)
            }
        } catch {
            Log.api.warning("Could not read the server's icon packs: \(error.localizedDescription)")
            return
        }
        guard self.profileId == profileId else { return }

        let previous = Dictionary(definitions.map { ($0.prefix, $0) }, uniquingKeysWith: { first, _ in first })
        var loaded: [LoadedIconPack] = []
        for source in sources {
            if let pack = await load(source, previous: previous[source.prefix], client: client, profileId: profileId) {
                loaded.append(pack)
            } else if let old = previous[source.prefix], let pack = Self.loadFromDisk(old, in: profileDirectory(profileId)) {
                // The font couldn't be fetched this time: the one held still draws.
                loaded.append(pack)
            }
        }
        guard self.profileId == profileId else { return }

        let newDefinitions = loaded.map(\.definition)
        if newDefinitions.isEmpty {
            // Nothing is kept on the device for a server without packs.
            try? FileManager.default.removeItem(at: profileDirectory(profileId))
        } else {
            saveSnapshot(newDefinitions, profileId: profileId)
            removeUnusedFonts(keeping: Set(newDefinitions.map(\.fontFileName)), profileId: profileId)
        }
        Self.remember(newDefinitions, profileId: profileId, defaults: defaults)
        defaults.set(
            [Self.readAtField: Date(), Self.readFormatField: Self.readFormat] as [String: Any],
            forKey: Self.refreshedAtKey(profileId: profileId)
        )
        guard newDefinitions != definitions else { return }
        definitions = newDefinitions
        publish(loaded)
    }

    /// Fetches `source`'s font when it changed (or reuses the one on the device) and makes the pack.
    private func load(
        _ source: PackSource,
        previous: IconPackDefinition?,
        client: any TriliumClientProtocol,
        profileId: String
    ) async -> LoadedIconPack? {
        var definition = IconPackDefinition(
            prefix: source.prefix,
            title: source.title,
            iconClass: source.iconClass,
            isHidden: source.isHidden,
            icons: source.icons,
            metrics: source.metrics,
            fontMime: source.fontMime,
            fontFileName: Self.fontFileName(prefix: source.prefix, mime: source.fontMime),
            noteId: source.noteId
        )
        var data: Data?
        switch source.font {
        case let .attachment(attachmentId, knownBlobId):
            var blobId = knownBlobId
            if blobId == nil, let info = try? await client.getAttachment(attachmentId) {
                blobId = info.blobId
                definition.noteId = definition.noteId ?? info.ownerId
            }
            definition.fontAttachmentId = attachmentId
            definition.fontBlobId = blobId
            if let previous, previous.fontAttachmentId == attachmentId, blobId != nil, previous.fontBlobId == blobId,
               previous.fontMime == source.fontMime {
                data = readFont(previous.fontFileName, profileId: profileId)
                definition.noteId = definition.noteId ?? previous.noteId
            }
            if data == nil {
                data = try? await client.getAttachmentContent(attachmentId)
            }
        case let .url(url):
            definition.fontURL = url
            if let previous, previous.fontURL == url, previous.fontMime == source.fontMime {
                data = readFont(previous.fontFileName, profileId: profileId)
            }
            if data == nil {
                data = try? await client.getServerAsset(relativePath: url)
            }
        }
        guard let data, let pack = LoadedIconPack(definition: definition, fontData: data) else {
            if data != nil {
                Log.api.warning("The font of icon pack '\(source.prefix, privacy: .public)' couldn't be read")
            }
            return nil
        }
        writeFont(data, named: definition.fontFileName, profileId: profileId)
        return pack
    }

    /// For servers Trinote can't ask `/bootstrap` (an SSO hand-off session): the `#iconPack` notes, read with
    /// Trilium's own rules (`icon_packs.ts` `getIconPacks`): not protected, a usable prefix that isn't taken, a manifest
    /// with icons, and a font attachment (WOFF2, then WOFF, then TrueType). Hidden built-in packs can't be read this way.
    static func readPackNotes(client: any TriliumClientProtocol) async throws -> [PackSource] {
        let ids = try await client.searchNoteIds(query: "#iconPack", ancestorNoteId: nil)
        guard !ids.isEmpty else { return [] }
        let tree = try await client.batchTreeLoad(noteIds: ids)
        let notes = Dictionary(tree.notes.map { ($0.noteId, $0) }, uniquingKeysWith: { first, _ in first })
        var taken: Set<String> = [IconPackBootstrapParser.bundledPrefix]
        var sources: [PackSource] = []
        for id in ids {
            guard let note = notes[id], note.isDeleted != true, !note.isProtected else { continue }
            let labels = tree.attributes.filter { $0.noteId == id && $0.type == "label" }
            guard let prefix = labels.first(where: { $0.name == "iconPack" })?.value.trimmingCharacters(in: .whitespaces),
                  IconPackManifest.isValidClassName(prefix), !taken.contains(prefix),
                  let content = try? await client.getNoteContent(id),
                  let manifest = IconPackManifest.parse(content), !manifest.icons.isEmpty,
                  let attachments = try? await client.getNoteAttachments(id),
                  let font = bestFontAttachment(attachments)
            else { continue }
            taken.insert(prefix)
            let icon = labels.first(where: { $0.name == "iconClass" })?.value
            sources.append(PackSource(
                prefix: prefix,
                title: note.title,
                iconClass: icon.flatMap { $0.isEmpty ? nil : $0 },
                isHidden: false,
                icons: manifest.icons,
                metrics: manifest.metrics,
                noteId: id,
                fontMime: font.mime,
                font: .attachment(id: font.attachmentId, blobId: font.blobId)
            ))
        }
        return sources
    }

    /// Trilium's choice among a pack note's attachments: role `file`, WOFF2 first, then WOFF, then TrueType.
    static func bestFontAttachment(_ attachments: [AttachmentResponse]) -> AttachmentResponse? {
        let fonts = attachments.filter { $0.role == "file" && $0.utcDateScheduledForErasureSince == nil }
        for mime in ["font/woff2", "font/woff", "font/ttf"] {
            if let match = fonts.last(where: { $0.mime.lowercased() == mime }) { return match }
        }
        return nil
    }

    // MARK: - Preview

    /// The font of a pack note, for its preview: the loaded pack's, or (for a pack not in use) its font attachment,
    /// fetched once while online.
    func previewFont(noteId: String, client: (any TriliumClientProtocol)?) async -> IconPackFont? {
        if let pack = registry.packs.first(where: { $0.definition.noteId == noteId }) { return pack.font }
        if let font = previewFonts[noteId] { return font }
        guard let client,
              let attachments = try? await client.getNoteAttachments(noteId),
              let best = Self.bestFontAttachment(attachments),
              let data = try? await client.getAttachmentContent(best.attachmentId),
              let font = IconPackFont(data: data, mime: best.mime.lowercased())
        else { return nil }
        previewFonts[noteId] = font
        return font
    }

    // MARK: - Publishing

    private func publish(_ packs: [LoadedIconPack]) {
        let wasEmpty = registry.isEmpty
        registry.replace(with: packs)
        guard !(wasEmpty && packs.isEmpty) else { return }
        TaskStateGlyphImage.clearCache()
        revision += 1
        NotificationCenter.default.post(name: .trinoteIconPacksChanged, object: nil)
    }

    // MARK: - On the device

    struct PackSource: Sendable {
        enum Font: Sendable {
            /// A pack note's font attachment; its blob id when already known.
            case attachment(id: String, blobId: String?)
            /// A built-in pack's font, relative to the server's page.
            case url(String)
        }

        var prefix: String
        var title: String
        var iconClass: String?
        var isHidden: Bool
        var icons: [IconPackIcon]
        var metrics: IconPackMetrics?
        var noteId: String?
        var fontMime: String
        var font: Font

        init(prefix: String, title: String, iconClass: String?, isHidden: Bool, icons: [IconPackIcon],
             metrics: IconPackMetrics?, noteId: String?, fontMime: String, font: Font) {
            self.prefix = prefix
            self.title = title
            self.iconClass = iconClass
            self.isHidden = isHidden
            self.icons = icons
            self.metrics = metrics
            self.noteId = noteId
            self.fontMime = fontMime
            self.font = font
        }

        init(bootstrap pack: IconPackBootstrapParser.ParsedPack) {
            self.init(
                prefix: pack.prefix, title: pack.title, iconClass: pack.iconClass, isHidden: pack.isHidden,
                icons: pack.icons, metrics: pack.metrics, noteId: nil, fontMime: pack.fontMime,
                font: pack.fontAttachmentId.map { .attachment(id: $0, blobId: nil) } ?? .url(pack.fontURL)
            )
        }
    }

    private func profileDirectory(_ profileId: String) -> URL {
        baseDirectory.appendingPathComponent(Self.safeFileName(profileId), isDirectory: true)
    }

    private func fontsDirectory(_ profileId: String) -> URL {
        profileDirectory(profileId).appendingPathComponent("fonts", isDirectory: true)
    }

    private nonisolated static func loadSnapshot(in directory: URL) -> [LoadedIconPack] {
        let url = directory.appendingPathComponent("packs.json")
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([IconPackDefinition].self, from: data)
        else { return [] }
        return saved.compactMap { loadFromDisk($0, in: directory) }
    }

    private nonisolated static func loadFromDisk(_ definition: IconPackDefinition, in directory: URL) -> LoadedIconPack? {
        let url = directory.appendingPathComponent("fonts", isDirectory: true).appendingPathComponent(definition.fontFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return LoadedIconPack(definition: definition, fontData: data)
    }

    private func saveSnapshot(_ definitions: [IconPackDefinition], profileId: String) {
        let directory = profileDirectory(profileId)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(definitions)
            try data.write(to: directory.appendingPathComponent("packs.json"), options: .atomic)
        } catch {
            Log.cache.error("Could not keep the icon packs: \(error.localizedDescription)")
        }
    }

    private func readFont(_ name: String, profileId: String) -> Data? {
        try? Data(contentsOf: fontsDirectory(profileId).appendingPathComponent(name))
    }

    private func writeFont(_ data: Data, named name: String, profileId: String) {
        let directory = fontsDirectory(profileId)
        let url = directory.appendingPathComponent(name)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Log.cache.error("Could not keep an icon pack font: \(error.localizedDescription)")
        }
    }

    private func removeUnusedFonts(keeping names: Set<String>, profileId: String) {
        let directory = fontsDirectory(profileId)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for file in files where !names.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    /// `prefix` as a file name: letters, digits, `-` and `_` stay; anything else becomes `%` and its code point.
    nonisolated static func fontFileName(prefix: String, mime: String) -> String {
        let ext: String
        switch mime {
        case "font/woff2": ext = "woff2"
        case "font/woff": ext = "woff"
        case "font/otf": ext = "otf"
        default: ext = "ttf"
        }
        return safeFileName(prefix) + "." + ext
    }

    nonisolated static func safeFileName(_ text: String) -> String {
        text.unicodeScalars.map { scalar -> String in
            let ascii = scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_")
            return ascii ? String(scalar) : "%" + String(scalar.value, radix: 16)
        }.joined()
    }

    // MARK: - Remembered per server

    private nonisolated struct RememberedIds: Codable {
        var noteIds: [String]
        var attachmentIds: [String]
    }

    private nonisolated static func idsKey(profileId: String) -> String { "iconPackIds.\(profileId)" }
    private nonisolated static func refreshedAtKey(profileId: String) -> String { "iconPackRefreshedAt.\(profileId)" }

    /// Raised when Trinote learns to read more of what a server says, so a read made before doesn't count as recent:
    /// 2 reads Trilium v0.108's icon packs, which earlier builds found none of.
    private nonisolated static let readFormat = 2
    private nonisolated static let readAtField = "at"
    private nonisolated static let readFormatField = "format"

    private func lastRefreshDate(profileId: String) -> Date? {
        guard let stamp = defaults.dictionary(forKey: Self.refreshedAtKey(profileId: profileId)),
              stamp[Self.readFormatField] as? Int == Self.readFormat
        else { return nil }
        return stamp[Self.readAtField] as? Date
    }

    private nonisolated static func remember(_ definitions: [IconPackDefinition], profileId: String, defaults: UserDefaults) {
        let ids = RememberedIds(
            noteIds: definitions.compactMap(\.noteId),
            attachmentIds: definitions.compactMap(\.fontAttachmentId)
        )
        if let data = try? JSONEncoder().encode(ids) {
            defaults.set(data, forKey: idsKey(profileId: profileId))
        }
    }

    /// The pack notes and font attachments last read from `profileId`'s server; safe off the main actor (sync reads it).
    nonisolated static func rememberedIds(profileId: String, defaults: UserDefaults = .standard) -> (noteIds: Set<String>, attachmentIds: Set<String>) {
        guard let data = defaults.data(forKey: idsKey(profileId: profileId)),
              let ids = try? JSONDecoder().decode(RememberedIds.self, from: data)
        else { return ([], []) }
        return (Set(ids.noteIds), Set(ids.attachmentIds))
    }

    /// Drops what is kept for a removed server.
    nonisolated static func forget(profileId: String, defaults: UserDefaults = .standard, baseDirectory: URL = IconPackStore.defaultDirectory) {
        defaults.removeObject(forKey: idsKey(profileId: profileId))
        defaults.removeObject(forKey: refreshedAtKey(profileId: profileId))
        try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent(safeFileName(profileId), isDirectory: true))
    }
}

/// Whether a pulled sync change touches an icon pack, so the app reads the packs again.
struct IconPackSyncSignal: Sendable {
    /// The pack notes last read from this server.
    let knownNoteIds: Set<String>
    /// Their font attachments.
    let knownAttachmentIds: Set<String>

    init(knownNoteIds: Set<String>, knownAttachmentIds: Set<String>) {
        self.knownNoteIds = knownNoteIds
        self.knownAttachmentIds = knownAttachmentIds
    }

    init(profileId: String) {
        let ids = IconPackStore.rememberedIds(profileId: profileId)
        self.init(knownNoteIds: ids.noteIds, knownAttachmentIds: ids.attachmentIds)
    }

    private static let packLabels: Set<String> = ["iconPack", "disabled:iconPack"]

    func touches(entityName: String, entityId: String, row: [String: Any]?) -> Bool {
        switch entityName {
        case "notes":
            return knownNoteIds.contains(entityId)
        case "attributes":
            if let noteId = row?["noteId"] as? String, knownNoteIds.contains(noteId) { return true }
            return (row?["name"] as? String).map(Self.packLabels.contains) ?? false
        case "attachments":
            if knownAttachmentIds.contains(entityId) { return true }
            return (row?["ownerId"] as? String).map(knownNoteIds.contains) ?? false
        default:
            return false
        }
    }
}
