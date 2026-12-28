import Foundation

/// The notes a canvas shows and links to (Trilium v0.109's canvas embeds; older versions draw the link's text).
extension NoteDetailViewModel {
    /// A card doesn't download a body larger than this.
    private static let canvasCardMaxBytes = 2_000_000

    func canvasNoteCards(_ noteIds: [String]) async -> [CanvasNoteCard] {
        var cards: [CanvasNoteCard] = []
        for noteId in noteIds {
            if Task.isCancelled { break }
            cards.append(await canvasNoteCard(noteId))
        }
        return cards
    }

    private func canvasNoteCard(_ noteId: String) async -> CanvasNoteCard {
        let item: NoteItem
        switch await canvasLinkedNote(noteId) {
        case .found(let found): item = found
        case .unknown(let message):
            return CanvasNoteCard(noteId: noteId, title: noteId, iconClass: "bx bx-error-circle", message: message)
        }
        let title = item.title.isEmpty ? noteId : item.title
        let icon = persistence.cachedEffectiveNoteIconClass(noteId: noteId, serverProfileId: serverProfileId ?? "")
            ?? item.resolvedIconClass
            ?? CollectionNoteModels.defaultIconClass(type: item.type, hasChildren: !item.childNoteIds.isEmpty)
        let resolver = IncludeNoteResolver(
            client: client,
            persistence: persistence,
            profileId: serverProfileId ?? "",
            protectedSessionActive: appState.protectedSessionActive,
            isOnline: isOnline,
            inlineAttachmentImages: { [weak self] html in await self?.htmlForReadOnlyDisplay(html) ?? html }
        )
        var options = IncludeNoteResolver.PreviewOptions()
        options.trim = true
        options.maxBytes = Self.canvasCardMaxBytes
        var card = CanvasNoteCard(noteId: noteId, title: title, iconClass: icon)
        switch await resolver.previewBody(for: item, options: options) {
        case .html(let kind, let html):
            card.page = CanvasNoteCard.page(kind: kind, html: html)
        case .protected:
            card.message = String(localized: "Protected — open to view.", comment: "Include note protected locked")
        case .unavailable, .tooLarge:
            card.message = isOnline
                ? String(localized: "Could not load note content.", comment: "Include note empty body")
                : String(localized: "Not available offline.", comment: "Embedded attachment that can't be shown without a connection")
        case .noPreview:
            card.message = item.uiNoteTypeDisplayName
        }
        return card
    }

    private enum CanvasLinkedNote {
        case found(NoteItem)
        case unknown(message: String)
    }

    private func canvasLinkedNote(_ noteId: String) async -> CanvasLinkedNote {
        let profileId = serverProfileId ?? ""
        if let cached = Self.cachedNoteItem(noteId: noteId, serverProfileId: profileId, persistence: persistence) { return .found(cached) }
        guard isOnline, let client else {
            return .unknown(message: String(localized: "Not available offline.", comment: "Embedded attachment that can't be shown without a connection"))
        }
        do {
            let response = try await client.getNote(noteId)
            guard !response.isDeleted else { throw APIError.notFound(noteId) }
            try? persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: CacheExclusionPolicy())
            return .found(NoteItem(from: response))
        } catch {
            if case .notFound = APIError.from(error) {
                return .unknown(message: String(localized: "Note not found.", comment: "Include note missing"))
            }
            return .unknown(message: String(localized: "Could not load note content.", comment: "Include note empty body"))
        }
    }

    /// The picture of an image note, or of a file note that is a picture. Trilium puts it on a canvas as a picture,
    /// which the canvas's own preview shows too; every other note becomes a card.
    func canvasPicture(ofNote noteId: String) async -> CanvasNotePicture? {
        guard case .found(let item) = await canvasLinkedNote(noteId) else { return nil }
        guard !item.isProtected || appState.protectedSessionActive else { return nil }
        let data: Data?
        switch item.type {
        case .image:
            data = await loadImageBytes(routeType: "images", entityId: noteId)
        case .file where item.mime.lowercased().hasPrefix("image/") && isOnline:
            data = try? await client?.getNoteContent(noteId)
        default:
            return nil
        }
        guard let data, data.isPlausibleInlineImagePayload else { return nil }
        return CanvasNotePicture(mime: data.detectImageMIME(), data: data)
    }
}
