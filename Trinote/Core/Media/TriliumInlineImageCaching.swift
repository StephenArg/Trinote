import Foundation

/// Shared Trilium `api/attachments` / `api/images` resolution and `CachedImageData` persistence.
@MainActor
enum TriliumInlineImageCaching {
    struct Reference: Hashable, Sendable {
        let routeType: String
        let entityId: String
    }

    private static let imageURLPattern = try! NSRegularExpression(
        pattern: #"(?i)(src|data-src|data-cke-saved-src)=(["'])([^"']*?)api/(attachments|images)/([a-zA-Z0-9_-]+)/[^"']*\2"#,
        options: []
    )

    /// Link preview pictures (Trilium v0.105+): `data-favicon` / `data-image` on `span.link-mention` and
    /// `section.link-embed` name attachments as `api/attachments/{id}/image/{name}`. Collected for the offline image
    /// cache only; the attributes are never rewritten, because `link-preview.js` maps them when it draws the preview
    /// and Trilium erases an attachment once no attribute names it verbatim.
    private static let linkPreviewImagePattern = try! NSRegularExpression(
        pattern: #"(?i)\bdata-(?:favicon|image)=(["'])api/attachments/([a-zA-Z0-9_-]+)/[^"']*\1"#,
        options: []
    )

    /// Concurrent `getAttachmentContent` / `getNoteContent` fetches while inlining one note.
    private static let maxConcurrentImageFetches = 4

    static func hasResolvableInlineImageURLs(in html: String) -> Bool {
        html.containsASCIICaseInsensitive("api/attachments/")
            || html.containsASCIICaseInsensitive("api/images/")
    }

    /// Unique `(routeType, entityId)` pairs referenced in HTML attributes.
    static func extractImageReferences(from html: String) -> Set<Reference> {
        let htmlNS = html as NSString
        let fullRange = NSRange(location: 0, length: htmlNS.length)
        let matches = imageURLPattern.matches(in: html, options: [], range: fullRange)
        var refs = Set<Reference>()
        refs.reserveCapacity(matches.count)
        for match in matches {
            guard match.numberOfRanges >= 6 else { continue }
            let routeType = htmlNS.substring(with: match.range(at: 4))
            let entityId = htmlNS.substring(with: match.range(at: 5))
            refs.insert(Reference(routeType: routeType, entityId: entityId))
        }
        if html.containsASCII("link-mention") || html.containsASCII("link-embed") {
            for match in linkPreviewImagePattern.matches(in: html, options: [], range: fullRange)
            where match.numberOfRanges >= 3 {
                refs.insert(Reference(routeType: "attachments", entityId: htmlNS.substring(with: match.range(at: 2))))
            }
        }
        return refs
    }

    /// Same-origin images outside Trilium (`ServerFileImageURLs`) referenced by `<img src>` in `html`.
    nonisolated static func extractServerFileReferences(from html: String, serverBase: URL?) -> Set<Reference> {
        Set(ServerFileImageURLs.paths(in: html, serverBase: serverBase).map {
            Reference(routeType: ServerFileImageURLs.route, entityId: $0)
        })
    }

    /// Rewrites Trilium image attributes into URLs the read-only `WKWebView` can actually load.
    ///
    /// Attachments become `trinote-img://` references served by `TriliumImageSchemeHandler`, which needs no
    /// bytes here at all: the body stays the size of its text and the note paints without waiting on a single
    /// download. `api/images/{noteId}` is different — it can point at a mermaid, canvas, or text note whose
    /// content is not image bytes, and the read-only view card-wraps those instead of rendering them, a
    /// decision that can only be made with the bytes in hand. Those are still resolved (once per reference,
    /// a bounded number of fetches in flight) and rewritten to `trinote-img://` off the main actor.
    ///
    /// With `serverFileBase`, same-origin images outside Trilium (`/media/x.png`) become `trinote-img://server/…`
    /// references too, loaded lazily like attachments; `serverFileVersion` is the pull-to-refresh generation.
    /// Without it (local transfer bundles), those `src` values are left as written.
    static func inlineAttachmentImages(
        in html: String,
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String,
        parentNoteIds: [String],
        serverFileBase: URL? = nil,
        serverFileVersion: Int = 0
    ) async -> String {
        let rewritten = await inlineTriliumImages(
            in: html,
            client: client,
            persistence: persistence,
            serverProfileId: serverProfileId,
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds
        )
        guard let serverFileBase, rewritten.containsASCIICaseInsensitive("<img") else { return rewritten }
        return await Task.detached(priority: .userInitiated) {
            ServerFileImageURLs.rewriteImageSources(
                in: rewritten,
                serverBase: serverFileBase,
                version: serverFileVersion,
                keepingOriginal: false
            )
        }.value
    }

    private static func inlineTriliumImages(
        in html: String,
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String,
        parentNoteIds: [String]
    ) async -> String {
        let matches = inlineImageMatches(in: html)
        guard !matches.isEmpty else { return html }

        var seen = Set<Reference>()
        let noteImageReferences = matches.map(\.reference)
            .filter { $0.routeType.lowercased() == "images" }
            .filter { seen.insert($0).inserted }

        var resolvedImages: [Reference: Data] = [:]
        if !noteImageReferences.isEmpty {
            resolvedImages = await imageData(
                for: noteImageReferences,
                client: client,
                persistence: persistence,
                serverProfileId: serverProfileId,
                sourceNoteId: sourceNoteId,
                parentNoteIds: parentNoteIds
            )
        }

        return await Task.detached(priority: .userInitiated) {
            rewritingImageURLs(html: html, matches: matches, imageData: resolvedImages)
        }.value
    }

    /// One matched attribute, resolved to the image it points at.
    private struct InlineImageMatch: Sendable {
        let range: NSRange
        let attribute: String
        let quote: String
        let reference: Reference
    }

    private static func inlineImageMatches(in html: String) -> [InlineImageMatch] {
        let htmlNS = html as NSString
        let fullRange = NSRange(location: 0, length: htmlNS.length)
        return imageURLPattern.matches(in: html, options: [], range: fullRange).compactMap { match in
            guard match.numberOfRanges >= 6 else { return nil }
            return InlineImageMatch(
                range: match.range,
                attribute: htmlNS.substring(with: match.range(at: 1)),
                quote: htmlNS.substring(with: match.range(at: 2)),
                reference: Reference(
                    routeType: htmlNS.substring(with: match.range(at: 4)),
                    entityId: htmlNS.substring(with: match.range(at: 5))
                )
            )
        }
    }

    /// Bytes for every reference that resolves, cache first and then a bounded number of fetches in flight.
    /// References that resolve to nothing are simply absent, leaving their URLs untouched.
    private static func imageData(
        for references: [Reference],
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String,
        parentNoteIds: [String]
    ) async -> [Reference: Data] {
        var resolved: [Reference: Data] = [:]
        var needsFetch: [Reference] = []
        for reference in references {
            if let cached = plausibleCachedImage(
                entityId: reference.entityId,
                entityType: reference.routeType,
                serverProfileId: serverProfileId,
                persistence: persistence
            ) {
                resolved[reference] = cached
            } else {
                needsFetch.append(reference)
            }
        }

        guard let client, !needsFetch.isEmpty else { return resolved }
        guard !shouldSkipImageCaching(
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds,
            serverProfileId: serverProfileId
        ) else {
            return resolved
        }

        let fetch: @Sendable (Reference) async -> (Reference, Data?) = { reference in
            let data = await downloadAndCache(
                routeType: reference.routeType,
                entityId: reference.entityId,
                client: client,
                persistence: persistence,
                serverProfileId: serverProfileId,
                sourceNoteId: sourceNoteId,
                parentNoteIds: parentNoteIds
            )
            return (reference, data)
        }

        await withTaskGroup(of: (Reference, Data?).self) { group in
            var started = 0
            while started < min(maxConcurrentImageFetches, needsFetch.count) {
                let reference = needsFetch[started]
                group.addTask { await fetch(reference) }
                started += 1
            }
            while let (reference, data) = await group.next() {
                if let data { resolved[reference] = data }
                guard started < needsFetch.count else { continue }
                let next = needsFetch[started]
                started += 1
                group.addTask { await fetch(next) }
            }
        }
        return resolved
    }

    /// Replaces from the end of the body so earlier ranges stay valid as lengths change.
    ///
    /// Note-image references with no resolved bytes are left untouched, which is what lets
    /// `annotateImageLinkApiImageTagsMissingNoteId` recognise and card-wrap them afterwards.
    private nonisolated static func rewritingImageURLs(
        html: String,
        matches: [InlineImageMatch],
        imageData: [Reference: Data]
    ) -> String {
        let result = NSMutableString(string: html)
        for match in matches.reversed() {
            let replacement: String
            if match.reference.routeType.lowercased() == "images" {
                // Only rewrite when we already know this note is image bytes. Mermaid/canvas/text
                // targets stay as `api/images/…` so `annotateImageLinkApiImageTagsMissingNoteId`
                // can card-wrap them afterwards.
                guard imageData[match.reference] != nil else { continue }
                let escapedId = match.reference.entityId
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                let url = TriliumImageScheme.url(
                    routeType: match.reference.routeType,
                    entityId: match.reference.entityId
                )
                replacement = "\(match.attribute)=\(match.quote)\(url)\(match.quote)"
                    + " data-trinote-image-note-id=\(match.quote)\(escapedId)\(match.quote)"
            } else {
                let url = TriliumImageScheme.url(
                    routeType: match.reference.routeType,
                    entityId: match.reference.entityId
                )
                replacement = "\(match.attribute)=\(match.quote)\(url)\(match.quote)"
            }
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    /// Loads image bytes from cache or network and persists plausible payloads. Returns nil when unavailable.
    static func loadImageData(
        routeType: String,
        entityId: String,
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String? = nil,
        parentNoteIds: [String] = [],
        refetch: Bool = false
    ) async -> Data? {
        let cached = plausibleCachedImage(
            entityId: entityId,
            entityType: routeType,
            serverProfileId: serverProfileId,
            persistence: persistence
        )
        // `refetch` (pull-to-refresh on server files) downloads first and keeps the cached copy if that fails.
        if let cached, !(refetch && client != nil) {
            Log.api.debug("Image cache hit: \(routeType)/\(entityId)")
            return cached
        }

        guard let client else { return nil }
        if shouldSkipImageCaching(
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds,
            serverProfileId: serverProfileId
        ) {
            return cached
        }

        if let data = await downloadAndCache(
            routeType: routeType,
            entityId: entityId,
            client: client,
            persistence: persistence,
            serverProfileId: serverProfileId,
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds
        ) {
            return data
        }
        return cached
    }

    /// Downloads and caches a single reference when not already cached. Returns true when plausible bytes are stored.
    @discardableResult
    static func fetchAndCache(
        reference: Reference,
        client: any TriliumClientProtocol,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String,
        parentNoteIds: [String],
        maxBytes: Int? = nil
    ) async -> Bool {
        if plausibleCachedImage(
            entityId: reference.entityId,
            entityType: reference.routeType,
            serverProfileId: serverProfileId,
            persistence: persistence
        ) != nil {
            return true
        }
        if shouldSkipImageCaching(
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds,
            serverProfileId: serverProfileId
        ) {
            return false
        }
        return await downloadAndCache(
            routeType: reference.routeType,
            entityId: reference.entityId,
            client: client,
            persistence: persistence,
            serverProfileId: serverProfileId,
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds,
            maxBytes: maxBytes
        ) != nil
    }

    static func canvasExportSVGAttachmentId(noteId: String, client: any TriliumClientProtocol) async -> String? {
        await notePictureAttachmentId(noteId: noteId, title: TriliumNotePicture.canvasTitle, client: client)
    }

    /// The attachment holding the picture Trilium keeps of a note, found by its title (`canvas-export.svg`,
    /// `handwriting-export.svg`: Trilium's `NOTE_TYPE_IMAGE_ATTACHMENTS`).
    static func notePictureAttachmentId(noteId: String, title: String, client: any TriliumClientProtocol) async -> String? {
        do {
            let list = try await client.getNoteAttachments(noteId)
            if let hit = list.first(where: { $0.title == title && $0.mime == "image/svg+xml" }) {
                return hit.attachmentId
            }
            return list.first { $0.title == title }?.attachmentId
        } catch {
            Log.api.debug("\(title) lookup failed for \(noteId): \(error)")
            return nil
        }
    }

    // MARK: - Private

    private static func shouldSkipImageCaching(
        sourceNoteId: String?,
        parentNoteIds: [String],
        serverProfileId: String
    ) -> Bool {
        guard let sourceNoteId, !serverProfileId.isEmpty else { return false }
        return CacheExclusionPolicy().isNoteExcludedFromCache(
            noteId: sourceNoteId,
            parentNoteIds: parentNoteIds,
            serverProfileId: serverProfileId
        )
    }

    private static func plausibleCachedImage(
        entityId: String,
        entityType: String,
        serverProfileId: String,
        persistence: PersistenceManager
    ) -> Data? {
        guard let data = try? persistence.cachedImageData(
            entityId: entityId,
            entityType: entityType,
            serverProfileId: serverProfileId
        ), data.isPlausibleInlineImagePayload else {
            return nil
        }
        return data
    }

    /// Seeds the cache with bytes we just uploaded, so the read-only render that follows a save shows
    /// the image without downloading what we already had in hand.
    static func cacheUploadedImage(
        routeType: String,
        entityId: String,
        data: Data,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String?,
        parentNoteIds: [String]
    ) {
        persistPlausibleImage(
            entityId: entityId,
            entityType: routeType,
            data: data,
            serverProfileId: serverProfileId,
            persistence: persistence,
            sourceNoteId: sourceNoteId,
            parentNoteIds: parentNoteIds
        )
    }

    /// - Parameter maxBytes: Larger images aren't kept (Settings: images over 5 MB left out).
    private static func persistPlausibleImage(
        entityId: String,
        entityType: String,
        data: Data,
        serverProfileId: String,
        persistence: PersistenceManager,
        sourceNoteId: String?,
        parentNoteIds: [String],
        maxBytes: Int? = nil
    ) {
        guard data.isPlausibleInlineImagePayload else { return }
        if let maxBytes, data.count > maxBytes { return }
        let mime = data.detectImageMIME()
        do {
            if let sourceNoteId {
                try persistence.cacheImageIfAllowed(
                    entityId: entityId,
                    entityType: entityType,
                    data: data,
                    mime: mime,
                    sourceNoteId: sourceNoteId,
                    parentNoteIds: parentNoteIds,
                    serverProfileId: serverProfileId,
                    policy: CacheExclusionPolicy()
                )
            } else {
                try persistence.cacheImage(
                    entityId: entityId,
                    entityType: entityType,
                    data: data,
                    mime: mime,
                    serverProfileId: serverProfileId
                )
            }
            Log.api.debug("Cached image: \(entityType)/\(entityId)")
        } catch {
            Log.api.warning("Failed to cache image: \(error)")
        }
    }

    @discardableResult
    private static func downloadAndCache(
        routeType: String,
        entityId: String,
        client: any TriliumClientProtocol,
        persistence: PersistenceManager,
        serverProfileId: String,
        sourceNoteId: String?,
        parentNoteIds: [String],
        maxBytes: Int? = nil
    ) async -> Data? {
        do {
            if routeType.lowercased() == ServerFileImageURLs.route {
                let data = try await client.getServerFile(path: entityId)
                // A login page or error document is not image bytes, so it is neither cached nor shown.
                guard data.isPlausibleInlineImagePayload else { return nil }
                persistPlausibleImage(
                    entityId: entityId,
                    entityType: ServerFileImageURLs.route,
                    data: data,
                    serverProfileId: serverProfileId,
                    persistence: persistence,
                    sourceNoteId: sourceNoteId,
                    parentNoteIds: parentNoteIds,
                    maxBytes: maxBytes
                )
                return data
            }

            if routeType.lowercased() == "attachments" {
                let data = try await client.getAttachmentContent(entityId)
                persistPlausibleImage(
                    entityId: entityId,
                    entityType: routeType,
                    data: data,
                    serverProfileId: serverProfileId,
                    persistence: persistence,
                    sourceNoteId: sourceNoteId,
                    parentNoteIds: parentNoteIds,
                    maxBytes: maxBytes
                )
                return data.isPlausibleInlineImagePayload ? data : nil
            }

            let noteBody = try await client.getNoteContent(entityId)
            if noteBody.isPlausibleInlineImagePayload {
                persistPlausibleImage(
                    entityId: entityId,
                    entityType: routeType,
                    data: noteBody,
                    serverProfileId: serverProfileId,
                    persistence: persistence,
                    sourceNoteId: sourceNoteId,
                    parentNoteIds: parentNoteIds,
                    maxBytes: maxBytes
                )
                return noteBody
            }

            // An image link to a canvas or a handwriting note shows the picture Trilium keeps of it.
            if let pictureTitle = linkedNotePictureTitle(entityId: entityId, serverProfileId: serverProfileId, persistence: persistence),
               let attachmentId = await notePictureAttachmentId(noteId: entityId, title: pictureTitle, client: client) {
                let svgData = try await client.getAttachmentContent(attachmentId)
                persistPlausibleImage(
                    entityId: attachmentId,
                    entityType: "attachments",
                    data: svgData,
                    serverProfileId: serverProfileId,
                    persistence: persistence,
                    sourceNoteId: sourceNoteId,
                    parentNoteIds: parentNoteIds,
                    maxBytes: maxBytes
                )
                return svgData.isPlausibleInlineImagePayload ? svgData : nil
            }

            return nil
        } catch {
            Log.api.error("Failed to download image \(routeType)/\(entityId): \(error)")
            return nil
        }
    }

    /// The title of the picture attachment of a linked canvas or handwriting note, or `nil` for any other note.
    private static func linkedNotePictureTitle(
        entityId: String,
        serverProfileId: String,
        persistence: PersistenceManager
    ) -> String? {
        guard let cached = try? persistence.fetchCachedNote(id: entityId, serverProfileId: serverProfileId) else {
            return nil
        }
        if cached.noteType == NoteType.canvas.rawValue { return TriliumNotePicture.canvasTitle }
        if TriliumHandwriting.isHandwriting(serverType: cached.noteType, mime: cached.mime) {
            return TriliumNotePicture.handwritingTitle
        }
        return nil
    }
}
