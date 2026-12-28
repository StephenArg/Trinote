import Foundation
import Observation
import UIKit

enum AttachmentOCRState: Equatable, Sendable {
    case text(String)
    case empty
    case unsupported
    case failed(String)
}

enum FileNoteOfficePreviewState: Equatable, Sendable {
    case idle
    case loading
    case ready(String)
    /// An Excel workbook read by the server into spreadsheet JSON (Trilium v0.108+), shown as a read-only grid.
    case workbook(String)
    case failed
}


/// One image for the editor to insert. `src` is what the editor displays; `originalSrc` is the
/// server-relative reference stored in the note body, restored by `undecorateLinkedImagesFromEditor`
/// on save. When `originalSrc` is nil the displayed bytes are what gets saved.
struct EditorImageInsert: Sendable {
    let src: String
    let originalSrc: String?
}

@Observable
@MainActor
final class NoteDetailViewModel {
    var note: NoteItem?
    var content: Data?
    var contentString: String?
    /// Bumped when `contentString` was patched by a checkbox / Markdown task-state change only.
    /// The read-only WebView uses this to skip a `loadHTMLString` it doesn't need — JS already
    /// updated the live DOM.
    private(set) var checkboxOnlyContentRevision = 0
    /// When a hold on a to-do checkbox last opened the state menu; the reader's hold-to-edit stands down for it.
    @ObservationIgnored var taskStateMenuShownAt: Date?
    private var rawContentString: String?
    var attachments: [AttachmentItem] = []
    /// Set once `loadAttachments` has finished (or can't run), so an empty `attachments` means there are none.
    private(set) var attachmentsLoaded = false
    /// Server HTML preview for Office / EPUB file notes (`GET /api/notes/:id/office-preview`).
    private(set) var fileNoteOfficePreview: FileNoteOfficePreviewState = .idle
    @ObservationIgnored private var officePreviewCacheKey = ""
    /// Bumped when file-note office preview should be (re)fetched so `FileNoteView` re-runs its task.
    private(set) var officePreviewLoadToken = 0
    @ObservationIgnored private var officePreviewGeneration = 0
    /// Counts the times the handwriting note on screen was asked to open for writing (the floating edit button, a
    /// long press, a menu): its reading view opens the handwriting editor on each.
    private(set) var handwritingEditRequest = 0
    /// An edit request the reading view hasn't answered yet: one made before the note's content was in (a note just
    /// made and opened for writing) is answered once it is.
    @ObservationIgnored private var handwritingEditPending = false

    /// Takes the waiting edit request, if any.
    func takeHandwritingEditRequest() -> Bool {
        defer { handwritingEditPending = false }
        return handwritingEditPending
    }

    /// The table of contents of the Word, OpenDocument or EPUB file note on screen, as the server lists it (Trilium
    /// v0.108+). Empty for other notes, older servers and files without headings.
    private(set) var fileNoteOutline: [FileOutlineEntry] = []
    var breadcrumbs: [BreadcrumbItem] = []
    var isLoading = false
    var isLoadingContent = false
    var error: String?
    /// True once any server call has succeeded for this note.
    /// Only false when the initial load couldn't reach the server
    /// and only cached data is showing. Never reset to false once true.
    var serverVerified = false
    /// The first server check has run: it succeeded, failed, or was skipped (offline, a note not created on the
    /// server yet). Until then an unverified note is only waiting, so the toolbar doesn't show it as offline.
    var serverCheckFinished = false

    // Editing
    var isEditing = false
    var editableContent = ""
    /// Decorated copy of `editableContent` for the rich text editor's WKWebView. Linked-note
    /// `<img src="api/images/{noteId}/...">` / `api/attachments/…` references become `trinote-img://`
    /// URLs (the editor is bundle-loaded and can't resolve relative `api/...` paths). Canvas and mermaid
    /// `~imageLink`s become include-note cards. The original src is preserved on each rewritten `<img>`
    /// via `data-trinote-original-src` so `undecorateLinkedImagesFromEditor` can restore it on save.
    /// `nil` while preparation is in flight; the editor view shows a spinner during that brief window.
    var editorDisplayContent: String?
    @ObservationIgnored private var _pendingEditorHTML: String?
    /// Monotonic counter incremented every time we kick off `prepareEditorDisplayContent`. Late-arriving decorations
    /// (e.g. user toggled editing off and back on) are dropped if their generation no longer matches `_editorPrepGeneration`.
    @ObservationIgnored private var _editorPrepGeneration: Int = 0
    var isSaving = false
    var saveError: String?
    var showSaveError = false
    var hasDraft = false
    /// The waiting draft lacks embedded notes, files or block ids the saved note has. It may have been stored
    /// by an editor that couldn't keep them, so resuming it needs a warning.
    private(set) var draftMayLackEmbeddedContent = false
    /// Short-lived hint after offline save (e.g. queued for upload).
    var transientEditorMessage: String?
    /// The open run sheet's run (the Run button on script notes).
    var scriptRunSession: ScriptRunSession?
    @ObservationIgnored private var transientEditorMessageTask: Task<Void, Never>?
    /// Non-nil while picked photos are uploading as attachments; drives the editor status banner.
    var mediaUploadStatus: String?

    // Autosave (issue #26): saves without leaving the editor. See `startEditSession(fromDraft:)`.
    /// Shown under the title while editing with Autosave on.
    private(set) var autosaveStatus: EditorAutosaveStatus = .idle
    /// True once an autosave wrote the body in this edit session; Cancel then puts the original back.
    @ObservationIgnored private(set) var hasAutosavedThisSession = false
    /// The session began by restoring a draft, so its first autosave writes that draft.
    @ObservationIgnored private(set) var editSessionStartedFromDraft = false
    /// While a resumed draft is open: the body as it opened, and as the editor tidied it. Opening a draft
    /// isn't an edit, so it's only uploaded once it differs from these, or when the user taps Save.
    @ObservationIgnored private var resumedDraftBodies: Set<String> = []
    /// Stored body when editing began; what Cancel restores after an autosave.
    @ObservationIgnored private var editSessionOriginalBody: String?
    /// The server the edit began on. Nothing is autosaved after a switch, and drafts stay with that server.
    @ObservationIgnored private var editSessionProfileId: String?
    /// The body known to be saved: the last autosave, or for text the editor's own first serialization of the
    /// note. `nil` when the session started from a draft. Autosave skips a body equal to it.
    @ObservationIgnored private var autosaveBaseline: String?
    /// The rich text editor's latest serialization (undecorated). Unlike `_pendingEditorHTML`, the draft loop
    /// doesn't consume it.
    @ObservationIgnored private var latestEditorBody: String?
    /// The stored body the open editor began from, or last saved: what `EditOrigin` compares the device's copy with.
    @ObservationIgnored private var editSessionSavedBody: Data?
    /// The date that body had on this device.
    @ObservationIgnored private var editSessionBodyDate: String?
    /// The open editor shows the note (for text, its page has it in; the others draw it from the start).
    private(set) var isEditorContentUp = false
    /// What an editor's view belongs to. SwiftUI must not carry an editor over to another note (switching open tabs
    /// goes from one note's editor straight to another's): its page would keep the first note's text and save it into
    /// the second.
    struct EditorIdentity: Hashable {
        /// This opening of the note.
        let opening = UUID()
        /// Bumped when the open editor starts again from another version of the note (`takeOutsideChangeIntoEditor`).
        fileprivate(set) var revision = 0
    }

    private(set) var editorIdentity = EditorIdentity()
    /// `load()` was asked to begin with the cached note by `showCachedNote()`, which has shown it.
    @ObservationIgnored private var cachedNoteShown = false

    // Title edit
    var editingTitle = false
    var editedTitle = ""

    // Create child
    var showCreateChild = false
    var newNoteTitle = ""
    /// What the New Note sheet makes: a type, or a collection in one of its views.
    var newNoteKind: NewNoteKind = .text

    // Delete
    var showDeleteConfirm = false
    /// Set when refresh discovers the note was deleted on the server; the view should dismiss.
    private(set) var shouldDismissAfterServerDeletion = false

    // Details panel
    var showDetails = false

    // Draft discard
    var showDiscardDraft = false

    // Protected notes
    var needsProtectedSession = false
    var protectedUnlockError: String?
    var isUnlockingProtected = false

    // Child notes
    /// Bumped whenever the sub-notes reload, so a collection view drawing them loads again (pull-to-refresh, sync, a
    /// created or moved child).
    private(set) var childrenRevision = 0
    var childNotes: [ChildNoteSummary] = [] {
        didSet { childrenRevision &+= 1 }
    }
    var isLoadingChildren = false
    /// Other notes last edited on this journal day (`#dateNote`). Empty when this is not a day note.
    var notesEditedOnDay: [NoteIdTitle] = []
    /// Bumped when `childNotes` reloads so SwiftUI re-evaluates geo-map routing (uses cached child attributes).
    private(set) var geoMapDetectionTick = 0
    /// The notes under this geo map that its last load read (see `GeoMapSubtree`), so a pin kept in a folder under
    /// the map can be deleted from the map like one directly under it.
    @ObservationIgnored private(set) var geoMapSubtreeNoteIds: Set<String> = []

    /// Mutable so the view model can survive an offline → server id swap
    /// (`.trinoteOfflineNoteIdReplaced`) without being torn down and rebuilt.
    /// See `migrateAfterOfflineIdReplacement(to:)`.
    private(set) var noteId: String
    let appState: AppState
    /// From the tree when opening a note whose children are in memory but not (yet) in SwiftData — critical offline.
    @ObservationIgnored private let seedChildSummaries: [ChildNoteSummary]?
    let persistence = PersistenceManager.shared
    let cacheExclusion = CacheExclusionPolicy()
    private var draftAutoSaveTask: Task<Void, Never>?
    private var serverContentHash: Int?
    /// The server's utcDateModified for the current note, set during metadata fetch.
    private var serverUtcDateModified: String?
    /// Shared, memoized task for the background metadata refresh so `load()` and `loadContent()`
    /// coordinate on a single `getNote` and both see a populated `serverUtcDateModified`.
    @ObservationIgnored private var metadataRefreshTask: Task<Void, Never>?
    /// Counts the server answers this screen took as the newest after its own writes (a label, the title, the
    /// type). A read that began before one of them is older than what's shown and is dropped, so a children refetch
    /// or a refresh under way during a view switch can't put the old `#viewType` back.
    @ObservationIgnored private(set) var noteMetadataGeneration = 0
    /// `board.json` as last loaded, for choices made later on the same board (the card template).
    @ObservationIgnored private var lastKanbanConfig: KanbanBoardModels.BoardConfig?
    /// Blob id from the latest `getNote` response (used to skip redundant `getNoteContent` for empty notes).
    private var serverBlobId: String?
    /// Settings appearance (light/dark) so include-card mermaid SVGs can be re-baked without restarting.
    @ObservationIgnored nonisolated(unsafe) private var appearanceModeObserver: NSObjectProtocol?
    /// A Shortcut added to this note on the server (`.trinoteNoteContentChangedOutside`).
    @ObservationIgnored nonisolated(unsafe) private var outsideChangeObserver: NSObjectProtocol?
    /// The body upload queue changed (`.trinotePendingBodyUploadsChanged`): re-reads `uploadRefusal`.
    @ObservationIgnored nonisolated(unsafe) private var pendingUploadsObserver: NSObjectProtocol?
    /// Why the server refused this note's queued body at the last try; nil when nothing was refused. The note keeps
    /// the edit and shows this, and the upload is tried again at every sync (issue #48).
    var uploadRefusal: String?

    init(noteId: String, appState: AppState, seedChildSummaries: [ChildNoteSummary]? = nil) {
        self.noteId = noteId
        self.appState = appState
        self.seedChildSummaries = seedChildSummaries
        appearanceModeObserver = NotificationCenter.default.addObserver(
            forName: .trinoteAppearanceModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.rerenderMermaidPreviewsForAppearanceChange()
            }
        }
        outsideChangeObserver = NotificationCenter.default.addObserver(
            forName: .trinoteNoteContentChangedOutside,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let changedNoteId = notification.userInfo?["noteId"] as? String else { return }
            Task { @MainActor in
                // While editing, the editor's own save meets the server's change through the usual conflict check.
                guard let self, self.noteId == changedNoteId, !self.isEditing else { return }
                await self.refresh(force: true)
            }
        }
        pendingUploadsObserver = NotificationCenter.default.addObserver(
            forName: .trinotePendingBodyUploadsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshUploadRefusal() }
        }
    }

    deinit {
        if let appearanceModeObserver {
            NotificationCenter.default.removeObserver(appearanceModeObserver)
        }
        if let outsideChangeObserver {
            NotificationCenter.default.removeObserver(outsideChangeObserver)
        }
        if let pendingUploadsObserver {
            NotificationCenter.default.removeObserver(pendingUploadsObserver)
        }
    }

    /// Called when `.trinoteOfflineNoteIdReplaced` swaps an offline `ol_*` id for a server id while this
    /// note is currently being viewed/edited. Updates the in-memory id and re-pulls the cached note from
    /// persistence (which has already been renamed by `applyOfflineNoteCreationServerResult`, including
    /// its draft, tabs, favorite and recents entry). Avoids destroying and rebuilding the view model, which
    /// otherwise causes a visible read-mode flash and aborts any in-progress edit setup.
    func migrateAfterOfflineIdReplacement(to newId: String) {
        guard newId != noteId else { return }
        noteId = newId
        loadFromCache()
        loadContentFromCache()
        refreshUploadRefusal()
        // Receiving this notification proves the server accepted the create
        // (see `AppState.flushPendingNoteCreationsIfPossible`), so flip the
        // toolbar's `icloud.slash` indicator off in real time instead of
        // waiting for the next user-initiated refresh.
        serverVerified = true
    }

    var client: (any TriliumClientProtocol)? { appState.client }
    var serverProfileId: String? { appState.activeProfile?.id }
    var isOnline: Bool { appState.isOnline }
    var serverBaseURL: URL? { (appState.client as? TriliumClient)?.baseURL }
    /// The server's External URL whichever address is in use (issue #6): what server-hosted image references and
    /// public share links are resolved against, the same as the cache does (`PersistenceManager`).
    var externalServerBaseURL: URL? { (appState.client as? TriliumClient)?.externalBaseURL }

    /// Pull-to-refresh count for images on the server's own domain outside Trilium (`ServerFileImageURLs`). Goes
    /// into their `trinote-img://server` URLs so the web view asks for them again after a pull.
    @ObservationIgnored private var serverImageGeneration = 0
    /// Server images downloaded again since the last pull; later loads come from the cache.
    @ObservationIgnored private var refetchedServerImagePaths: Set<String> = []

    /// Whether `html` has images the read-only view must rewrite: Trilium's own, or same-origin server files.
    private func bodyNeedsImageRewrite(_ html: String) -> Bool {
        TriliumInlineImageCaching.hasResolvableInlineImageURLs(in: html)
            || ServerFileImageURLs.containsCandidates(in: html, serverBase: externalServerBaseURL)
    }

    /// The note's pull-to-refresh gesture: like `refresh(force: true)`, and its server-hosted images (which change
    /// without Trilium knowing) are downloaded again. Other refreshes keep serving those from the cache.
    func refreshFromPull() async {
        serverImageGeneration += 1
        refetchedServerImagePaths = []
        await refresh(force: true)
    }

    private func parentNoteIdsForCache(noteId: String, response: NoteResponse? = nil) -> [String] {
        if let response { return response.parentNoteIds }
        if note?.noteId == noteId { return note?.parentNoteIds ?? [] }
        guard let profileId = serverProfileId else { return [] }
        return (try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId))?.parentNoteIds ?? []
    }

    func persistNoteResponse(_ response: NoteResponse, profileId: String) {
        try? persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: cacheExclusion)
        for attr in response.attributes {
            try? persistence.cacheAttributeBatchIfAllowed(
                from: attr,
                parentNoteIds: response.parentNoteIds,
                serverProfileId: profileId,
                policy: cacheExclusion
            )
        }
    }

    func cacheNoteContentIfAllowed(
        _ noteId: String,
        content: Data,
        profileId: String,
        utcDateModified: String? = nil,
        response: NoteResponse? = nil
    ) {
        try? persistence.cacheNoteContentIfAllowed(
            noteId,
            content: content,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId, response: response),
            serverProfileId: profileId,
            utcDateModified: utcDateModified,
            policy: cacheExclusion
        )
    }

    /// Refetches this note, ancestors, and direct children so titles match the current protected session (decrypted vs encrypted).
    func resyncNoteTitlesWithProtectedSession() async {
        guard let client, let profileId = serverProfileId else { return }

        // One `tree/load` gives the note's whole ancestry: follow first parents up to root for the breadcrumb.
        let noteId = self.noteId
        var chain: [String] = [noteId]
        do {
            let tree = try await client.batchTreeLoad(noteIds: [noteId])
            var visited: Set<String> = [noteId]
            var current = noteId
            while let parent = tree.branches
                .filter({ $0.noteId == current && $0.isDeleted != true })
                .min(by: { $0.branchId < $1.branchId })?.parentNoteId,
                parent != "root", parent != "none", visited.insert(parent).inserted {
                chain.append(parent)
                current = parent
            }
        } catch {
            Log.api.warning("Protected title resync: tree/load failed for \(noteId): \(error)")
        }
        let childIds = (self.note?.childNoteIds ?? []).filter { !chain.contains($0) }

        // Their titles (decrypted now) in batches, instead of one `getNote` per ancestor and per child.
        for response in await fetchNotesBatched(chain + childIds, client: client) {
            persistNoteResponse(response, profileId: profileId)
            if response.noteId == noteId {
                self.note = NoteItem(from: response)
                self.serverUtcDateModified = response.utcDateModified
                await updateSharedPublicState(client: client, fromResponse: response)
            }
        }
        try? persistence.commitBatch()

        if let n = self.note {
            try? persistence.recordRecentNote(
                noteId: n.noteId, title: n.title,
                noteType: n.type.rawValue, serverProfileId: profileId
            )
        }

        rebuildBreadcrumbsFromCache()
        await loadChildNotes()
    }

    /// Notes by id through batched `tree/load` (plus their dates), 100 per request, instead of one `getNote` each.
    /// Chunks that fail are logged and skipped.
    /// A text note's body as stored: from the server when online, otherwise from the cache.
    func storedHTML(ofNote targetId: String) async -> String? {
        if isOnline, let client, let data = try? await client.getNoteContent(targetId) {
            return String(data: data, encoding: .utf8)
        }
        guard let profileId = serverProfileId,
              let data = (try? persistence.fetchCachedNotes(ids: [targetId], serverProfileId: profileId))?[targetId]?.readableContent else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What Link to Block and Note Excerpt show for another note.
    struct LinkTargetListing {
        var targets: [NoteLinkTarget] = []
        /// A text note's stored HTML, which its blocks were read from (`ensureBlockId` writes into it).
        var storedHTML: String?
        /// The blob the server listed the targets from, sent back when one of them is given a reference.
        var blobId: String?
        /// Why there's nothing to pick, when it isn't simply that the note has no headings or paragraphs.
        var emptyMessage: String?
    }

    /// The places inside the note `targetId` that a link can point at, by what kind of note it is: a text note's
    /// headings, paragraphs and anchors; a Markdown note's headings and anchors, which the server lists (Trilium
    /// v0.108+); a PDF's outline and pages. An excerpt embeds blocks of a text note only.
    func linkTargets(ofNote targetId: String, forExcerpt: Bool) async -> LinkTargetListing {
        var type = ""
        var mime = ""
        if let profileId = serverProfileId, let cached = try? persistence.fetchCachedNote(id: targetId, serverProfileId: profileId) {
            (type, mime) = (cached.noteType, cached.mime)
        } else if isOnline, let client, let fetched = try? await client.getNote(targetId) {
            (type, mime) = (fetched.type, fetched.mime)
        }

        if !forExcerpt {
            if type == NoteType.file.rawValue {
                return OfficeMimeTypes.hasDocumentOutline(mime)
                    ? await documentLinkTargets(ofNote: targetId)
                    : await pdfLinkTargets(ofNote: targetId, mime: mime)
            }
            if type == NoteType.code.rawValue, CodeNoteLanguage.isMarkdownMime(mime) {
                return await markdownLinkTargets(ofNote: targetId)
            }
        }
        if TriliumHandwriting.isHandwriting(serverType: type, mime: mime) {
            return LinkTargetListing()
        }
        let html = await storedHTML(ofNote: targetId) ?? ""
        return LinkTargetListing(
            targets: NoteLinkTargets.text(
                blocks: NoteBlockOutline.blocks(in: html),
                anchors: forExcerpt ? [] : NoteAnchorOutline.names(in: html)
            ),
            storedHTML: html
        )
    }

    private func markdownLinkTargets(ofNote targetId: String) async -> LinkTargetListing {
        guard TriliumServerCompatibility.supportsReferenceTargets(appState.serverAppInfo) else {
            return LinkTargetListing(emptyMessage: String(
                localized: "Linking to a heading of a Markdown note needs Trilium v0.108 or newer on the server.",
                comment: "Link to Block: a Markdown note on an older server"
            ))
        }
        guard isOnline, let client else {
            return LinkTargetListing(emptyMessage: String(
                localized: "Connect to the server to link to a heading of a Markdown note.",
                comment: "Link to Block: a Markdown note while offline"
            ))
        }
        do {
            let response = try await client.getNoteReferences(targetId)
            let targets = NoteLinkTargets.listed(response)
            return LinkTargetListing(
                targets: targets,
                blobId: response.blobId,
                emptyMessage: targets.isEmpty
                    ? String(localized: "This Markdown note has no headings to link to.", comment: "Link to Block: nothing to choose")
                    : nil
            )
        } catch {
            Log.api.error("Couldn't list link targets of \(targetId): \(error)")
            return LinkTargetListing(emptyMessage: String(
                localized: "The note's headings couldn't be loaded. Check your connection and try again.",
                comment: "Link to Block: listing a Markdown note's headings failed"
            ))
        }
    }

    /// The headings and bookmarks of a Word, OpenDocument or EPUB file note, which the server lists from the table of
    /// contents it keeps (Trilium v0.108+). That is built first, since the list is read from it and never builds it.
    private func documentLinkTargets(ofNote targetId: String) async -> LinkTargetListing {
        guard TriliumServerCompatibility.supportsFileOutlines(appState.serverAppInfo) else {
            return LinkTargetListing(emptyMessage: String(
                localized: "Linking to a heading of a document needs Trilium v0.108 or newer on the server.",
                comment: "Link to Block: a Word or EPUB file on an older server"
            ))
        }
        guard isOnline, let client else {
            return LinkTargetListing(emptyMessage: String(
                localized: "Connect to the server to link to a heading of a document.",
                comment: "Link to Block: a Word or EPUB file while offline"
            ))
        }
        do {
            if try await client.getNoteToc(targetId).needsBuilding {
                _ = try await client.buildNoteToc(targetId)
            }
            let response = try await client.getNoteReferences(targetId)
            let targets = NoteLinkTargets.listed(response)
            return LinkTargetListing(
                targets: targets,
                blobId: response.blobId,
                emptyMessage: targets.isEmpty
                    ? String(localized: "This document has no headings to link to.", comment: "Link to Block: nothing to choose")
                    : nil
            )
        } catch {
            Log.api.error("Couldn't list link targets of \(targetId): \(error)")
            return LinkTargetListing(emptyMessage: String(
                localized: "The note's headings couldn't be loaded. Check your connection and try again.",
                comment: "Link to Block: listing a Markdown note's headings failed"
            ))
        }
    }

    private func pdfLinkTargets(ofNote targetId: String, mime: String) async -> LinkTargetListing {
        var data: Data?
        if isOnline, let client {
            data = try? await client.getNoteContent(targetId)
        }
        if data == nil, let profileId = serverProfileId {
            data = (try? persistence.fetchCachedNotes(ids: [targetId], serverProfileId: profileId))?[targetId]?.readableContent
        }
        guard let document = FileNoteView.inlinePDFDocument(mime: mime, data: data) else {
            return LinkTargetListing(emptyMessage: String(
                localized: "Only PDF files have pages to link to, and this file couldn't be read as one.",
                comment: "Link to Block: a file note that isn't a readable PDF"
            ))
        }
        return LinkTargetListing(targets: NoteLinkTargets.pdf(document))
    }

    /// Has the server give a listed target (a Markdown note's heading) a reference, and returns its link parameters.
    /// The server writes the id into the note itself; it refuses when the note changed since it was listed.
    func createLinkReference(inNote targetId: String, kind: String, title: String, index: Int, blobId: String?) async -> [String: String]? {
        guard isOnline, let client else { return nil }
        do {
            let params = try await client.createNoteReference(noteId: targetId, kind: kind, title: title, index: index, blobId: blobId)
            return params.isEmpty ? nil : params
        } catch {
            Log.api.error("Couldn't make a link target in \(targetId): \(error)")
            return nil
        }
    }

    /// The id of a block in another note, giving it one if it has none, as Trilium does when a reference is copied.
    /// Only the attribute is added to that note's body, and only if the body is still what the outline was read from.
    func ensureBlockId(_ block: NoteBlock, inNote targetId: String, storedHTML html: String) async -> String? {
        if let id = block.blockId { return id }
        guard isOnline, let client, let offset = block.tagOffset else { return nil }
        let id = NoteBlockOutline.newBlockId()
        guard let updated = NoteBlockOutline.html(html, assigning: id, atTagOffset: offset),
              let latest = try? await client.getNoteContent(targetId),
              String(data: latest, encoding: .utf8) == html else { return nil }
        let body = Data(updated.utf8)
        do {
            try await client.updateNoteContent(targetId, content: body, contentType: "text/html")
        } catch {
            Log.api.error("Couldn't give a block an id: \(error)")
            return nil
        }
        if let profileId = serverProfileId {
            try? persistence.cacheNoteContentIfAllowed(
                targetId, content: body, parentNoteIds: parentNoteIdsForCache(noteId: targetId),
                serverProfileId: profileId, policy: cacheExclusion
            )
            try? persistence.commitBatch()
        }
        return id
    }

    /// What a saved search note found on its last run.
    struct SavedSearchResults: Equatable, Sendable {
        var noteIds: [String]
        var highlightTerms: [String]
        var error: String?

        init(noteIds: [String], highlightTerms: [String], error: String?) {
            self.noteIds = noteIds
            self.highlightTerms = highlightTerms
            self.error = error
        }

        init(_ response: SavedSearchResponse) {
            let message = response.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.init(
                noteIds: response.searchResultNoteIds,
                highlightTerms: response.highlightedTokens ?? [],
                error: message.isEmpty ? nil : message
            )
        }
    }

    /// Runs this saved search note on the server.
    func runSavedSearch() async throws -> SavedSearchResults {
        guard let client else { throw APIError.noToken }
        return SavedSearchResults(try await client.runSavedSearch(noteId: noteId))
    }

    /// The notes for some search results, in the server's order. A note that can't be loaded is left out.
    func savedSearchNotes(ids: [String]) async -> [NoteItem] {
        guard let client else { return [] }
        let byId = Dictionary(
            await fetchNotesBatched(ids, client: client).map { ($0.noteId, NoteItem(from: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        return ids.compactMap { byId[$0] }
    }

    func fetchNotesBatched(_ noteIds: [String], client: any TriliumClientProtocol) async -> [NoteResponse] {
        var responses: [NoteResponse] = []
        for chunk in noteIds.chunked(into: Self.noteBatchSize) {
            do {
                responses += try await client.fullSyncFetchTreeBatch(noteIds: chunk).map(\.note)
            } catch {
                if case .cancelled = APIError.from(error) { break }
                Log.api.warning("Batched note load failed for \(chunk.count) notes: \(error)")
            }
        }
        return responses
    }

    static let noteBatchSize = 100

    /// Display title for another note (include-note chip); uses current note, children, SwiftData cache, then `getNote`.
    func resolveDisplayTitle(forReferencedNoteId refId: String) async -> String {
        let sessionActive = appState.protectedSessionActive
        if refId == noteId, let n = note {
            let t = NoteItem.maskedStoredTitle(n.title, isProtected: n.isProtected, protectedSessionActive: sessionActive)
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? refId : trimmed
        }
        if let child = childNotes.first(where: { $0.noteId == refId }) {
            let t = NoteItem.maskedStoredTitle(child.title, isProtected: child.isProtected, protectedSessionActive: sessionActive)
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? refId : trimmed
        }
        guard let profileId = serverProfileId else { return refId }
        if let cached = try? persistence.fetchCachedNote(id: refId, serverProfileId: profileId) {
            if !sessionActive, cached.isProtected {
                return NoteItem.protectedTitlePlaceholder
            }
            let raw = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? refId : raw
        }
        guard let client else { return refId }
        do {
            let r = try await client.getNote(refId)
            persistNoteResponse(r, profileId: profileId)
            try? persistence.commitBatch()
            let t = NoteItem.maskedStoredTitle(r.title, isProtected: r.isProtected, protectedSessionActive: sessionActive)
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? refId : trimmed
        } catch {
            return refId
        }
    }

    private func rebuildBreadcrumbsFromCache() {
        guard let profileId = serverProfileId else {
            breadcrumbs = []
            return
        }
        var crumbs: [BreadcrumbItem] = []
        var currentId = noteId
        var visited = Set<String>()
        while currentId != "root", !visited.contains(currentId) {
            visited.insert(currentId)
            guard let cached = try? persistence.fetchCachedNote(id: currentId, serverProfileId: profileId) else { break }
            let displayTitle: String
            if !appState.protectedSessionActive, cached.isProtected {
                displayTitle = NoteItem.protectedTitlePlaceholder
            } else {
                displayTitle = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? currentId : cached.readableTitle
            }
            guard let parentNoteId = cached.parentNoteIds.first, !parentNoteId.isEmpty else { break }
            let branchId = cached.parentBranchIds.first
            crumbs.insert(BreadcrumbItem(noteId: currentId, title: displayTitle, branchId: branchId), at: 0)
            currentId = parentNoteId
        }
        if currentId == "root" {
            crumbs.insert(BreadcrumbItem(noteId: "root", title: String(localized: "Root", comment: "The top note of the notes tree"), branchId: nil), at: 0)
        }
        breadcrumbs = crumbs
    }

    // MARK: - Loading

    /// The note as this device has it, body included. `load()` begins with it; a note that opens in the editor asks
    /// for it first, so the editor is there on the first frame.
    func showCachedNote() {
        loadFromCache()
        // Hydrate body from SwiftData before any network await. Otherwise `load()` can sit on
        // getNote + share-state checks while the UI already has a title but `contentString`
        // stays nil until `loadContent()` runs (after this method returns).
        loadContentFromCache()
        cachedNoteShown = true
    }

    /// `showCachedNote()` with the note's waiting draft, for a note that opens in the editor: an editor opened without
    /// knowing of the draft would drop it.
    func showCachedNoteForEditor() {
        showCachedNote()
        if note != nil { checkForDraft() }
    }

    /// Loads note from cache instantly, then refreshes from server in the background.
    func load() async {
        let nid = self.noteId

        // Show cached data immediately
        if !cachedNoteShown { showCachedNote() }
        cachedNoteShown = false

        if let note, let profileId = self.serverProfileId {
            try? self.persistence.recordRecentNote(
                noteId: nid, title: note.title,
                noteType: note.type.rawValue, serverProfileId: profileId
            )
        }

        rebuildBreadcrumbsFromCache()

        // Pending local creates are not on the server yet — same stall as offline when interface is “up”.
        // Do not await getNote while offline — same long URLSession stall as bootstrap “Connecting…”.
        guard !nid.isOfflineLocalNoteId, appState.isOnline, client != nil else {
            fillInheritedAttributesFromCache()
            serverCheckFinished = true
            await loadNotesEditedOnDay()
            return
        }

        // Background server refresh. A journal day's edited notes load once, after it, when the note's labels and
        // the server's answer are both current.
        await startOrGetMetadataRefresh().value
        serverCheckFinished = true
        await loadNotesEditedOnDay()
    }

    /// Returns the in-flight metadata-refresh task, starting one if none is running. Both `load()`
    /// and `loadContent()` await the same task so only one `getNote` runs and the body-skip decision
    /// in `loadContent()` always sees a populated `serverUtcDateModified` (fixes a slow-connection
    /// race that caused a redundant `getNoteContent` and loader on unchanged notes). The reference
    /// clears when the refresh finishes so later `load()` calls (e.g. after a move, or Retry) still
    /// re-fetch instead of reusing a stale completed task.
    private func startOrGetMetadataRefresh() -> Task<Void, Never> {
        if let existing = metadataRefreshTask { return existing }
        let task = Task { [weak self] in
            await self?.refreshMetadataFromServer()
            self?.metadataRefreshTask = nil
        }
        metadataRefreshTask = task
        return task
    }

    /// Fetches note metadata from the server and updates published state, cache, and breadcrumbs.
    private func refreshMetadataFromServer() async {
        let nid = self.noteId
        guard let client else { return }
        let hadCachedNote = self.note != nil
        if !hadCachedNote { isLoading = true; error = nil }
        defer { if !hadCachedNote { isLoading = false } }

        do {
            let generation = noteMetadataGeneration
            let response = try await client.getNote(nid)
            if response.isDeleted {
                handleServerDeletedNote(noteId: nid)
                return
            }
            // A write on this screen took a newer answer meanwhile.
            guard generation == noteMetadataGeneration else { return }
            let fresh = NoteItem(from: response)
            self.note = fresh
            self.serverUtcDateModified = response.utcDateModified
            self.serverBlobId = response.blobId
            self.serverVerified = true
            await updateSharedPublicState(client: client, fromResponse: response)

            if let profileId = self.serverProfileId {
                persistNoteResponse(response, profileId: profileId)
                try? self.persistence.commitBatch()
                try? self.persistence.recordRecentNote(
                    noteId: nid, title: response.title,
                    noteType: response.type, serverProfileId: profileId
                )
            }
            rebuildBreadcrumbsFromCache()
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError {
                return
            }
            if case .notFound = apiError {
                handleServerDeletedNote(noteId: nid)
                return
            }
            Log.api.error("Failed to load note: \(error)")
            // A connection failure here may be the server going out of reach; a check settles it for every screen.
            appState.serverRequestFailed(error)
            if !hadCachedNote {
                self.error = apiError.localizedDescription
            }
            fillInheritedAttributesFromCache()
        }
    }

    /// Loads content from cache instantly, then checks the server timestamp.
    /// Only downloads content if the server's `utcDateModified` is newer than
    /// the cached version. Images are inlined from the local cache.
    /// Set while a note reloads after the server's protected session was opened again, so it isn't retried twice.
    @ObservationIgnored private var reloadingAfterServerSessionReopened = false

    func loadContent() async {
        let nid = self.noteId
        refreshUploadRefusal()
        fileNoteOfficePreview = .idle
        fileNoteOutline = []
        officePreviewCacheKey = ""
        officePreviewLoadToken += 1
        officePreviewGeneration += 1

        loadContentFromCache()

        // Cached HTML still points at `api/images` / `api/attachments`; rewrite those to `trinote-img://`
        // before publishing so the read-only WebView never paints a broken `api/…` URL.
        if let raw = self.rawContentString,
           bodyNeedsImageRewrite(raw),
           self.note?.type == .text || self.contentString == nil {
            let hideBodyUntilInlined = self.contentString == nil
            if hideBodyUntilInlined {
                self.isLoadingContent = true
            }
            let inlined = await self.inlineAttachmentImages(in: raw)
            self.contentString = inlined
            if hideBodyUntilInlined {
                self.isLoadingContent = false
            }
        }
        await applyIncludeNoteResolutionIfNeeded()

        await ensureNoteMetadataIfNeeded()

        guard let note = self.note else {
            return
        }

        if !note.isProtected {
            self.needsProtectedSession = false
        } else if !appState.protectedSessionActive, contentString == nil, content == nil {
            // `loadContentFromCache` skips protected bodies until unlock — keep overlay visible offline too.
            self.needsProtectedSession = true
        }

        self.checkForDraft()

        if nid.isOfflineLocalNoteId {
            showEmptyBodyOfNewNoteIfNeeded(note, loadedNoteId: nid)
            await applyIncludeNoteResolutionIfNeeded()
            return
        }

        // When offline, rely on SwiftData only; avoid getNoteContent timeouts and a stuck loading state.
        if !appState.isOnline {
            await applyIncludeNoteResolutionIfNeeded()
            return
        }

        guard let client else {
            return
        }

        // Wait for the shared metadata refresh so `serverUtcDateModified` is populated before the
        // skip-policy check below. Otherwise, on slow connections `getNote` may still be in flight,
        // `serverUtcDateModified` is nil, and the policy forces a redundant `getNoteContent` (with a
        // loader + re-render) on notes that have not actually changed.
        await startOrGetMetadataRefresh().value

        let profileId = self.serverProfileId ?? ""
        let cachedNote = try? self.persistence.fetchCachedNote(id: nid, serverProfileId: profileId)
        let cachedDate = cachedNote?.utcDateModified
        let childIdsForBlobPolicy = resolvedChildNoteIdsForDetail()
        let hasUsableBody = hasUsableDisplayedBodyContent()
        let shouldFetchBlobDespiteFreshMeta = TriliumNoteBodyPolicy.shouldFetchBodyDespiteFreshMeta(
            note: note,
            hasUsableBody: hasUsableBody,
            childNoteIds: childIdsForBlobPolicy
        )
        let forceFetchProtected = note.isProtected && !appState.protectedSessionActive

        if TriliumNoteBodyPolicy.shouldSkipGetNoteContentWhenMetaIsFresh(
            serverUtc: self.serverUtcDateModified,
            cachedUtc: cachedDate,
            serverBlobId: self.serverBlobId,
            cachedContent: cachedNote?.readableContent,
            contentFetchedAt: cachedNote?.contentFetchedAt,
            hasUsableBody: hasUsableBody,
            shouldFetchDespiteFreshMeta: shouldFetchBlobDespiteFreshMeta,
            forceFetchProtected: forceFetchProtected
        ) {
            self.serverVerified = true
            if note.isProtected {
                self.needsProtectedSession = false
                if appState.protectedSessionActive {
                    appState.recordProtectedNoteActivity()
                    await resyncNoteTitlesWithProtectedSession()
                }
            }
            await applyIncludeNoteResolutionIfNeeded()
            return
        }

        if let queued = queuedLocalBody() {
            await showQueuedLocalBody(queued)
            await applyIncludeNoteResolutionIfNeeded()
            return
        }

        let needsContentSpinner = self.contentString == nil
        if needsContentSpinner { isLoadingContent = true }
        defer { if needsContentSpinner { isLoadingContent = false } }

        do {
            let data = try await client.getNoteContent(nid)
            let htmlString = String(data: data, encoding: .utf8)

            self.content = data
            self.serverContentHash = htmlString?.hashValue
            self.rawContentString = htmlString

            var displayHTML = htmlString
            if let html = displayHTML, bodyNeedsImageRewrite(html) {
                displayHTML = await self.inlineAttachmentImages(in: html)
            }

            self.contentString = displayHTML
            await applyIncludeNoteResolutionIfNeeded()
            self.serverVerified = true

            if note.isProtected {
                // The server's session is open (opened here earlier, or from another device: Trilium has one per
                // server). Without the password the phone has no key, so protected notes are read, not stored.
                self.appState.serverProtectedSessionOpen = true
                if !self.appState.protectedSessionActive, let profileId = self.serverProfileId {
                    ProtectedNotesKey.shared.markUnlockedThroughServer(profileId: profileId)
                }
                self.appState.protectedSessionActive = true
                self.appState.recordProtectedNoteActivity()
                self.needsProtectedSession = false
                self.protectedUnlockError = nil
            }

            if let profileId = self.serverProfileId {
                cacheNoteContentIfAllowed(
                    nid, content: data, profileId: profileId,
                    utcDateModified: self.serverUtcDateModified
                )
            }

            self.checkForDraft()

            if note.isProtected {
                await resyncNoteTitlesWithProtectedSession()
            }

        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError {
                return
            }
            Log.api.error("Failed to load note content")

            if note.isProtected {
                if Self.protectedSessionLikelyEnded(error) {
                    // Unlocked with the password here: the server's session opens again and the note reloads once.
                    if !reloadingAfterServerSessionReopened, await appState.reopenServerProtectedSessionAfterItEnded() {
                        reloadingAfterServerSessionReopened = true
                        defer { reloadingAfterServerSessionReopened = false }
                        await loadContent()
                        return
                    }
                    self.appState.protectedSessionActive = false
                    self.needsProtectedSession = true
                    await resyncNoteTitlesWithProtectedSession()
                } else if !self.appState.protectedSessionActive {
                    // No server-side session yet — show unlock (wrong password will be handled after unlock attempt).
                    self.needsProtectedSession = true
                }
            }

            // "Cannot find content for noteId" means the blob was erased —
            // the note is effectively deleted on the server.
            if case .serverError(let code, let msg) = apiError, code == 500,
               let msg, msg.contains("Cannot find content") {
                self.error = String(localized: "This note was deleted on the server.", comment: "Opening a note that is gone")
                if let profileId = self.serverProfileId {
                    GhostNoteTracker.shared.add(nid, serverProfileId: profileId)
                    try? self.persistence.deleteCachedNotes(noteIds: [nid], serverProfileId: profileId)
                }
                NotificationCenter.default.post(name: .ghostNoteDetected, object: nil, userInfo: ["noteId": nid])
            }
        }
    }

    /// Rewrites Trilium image URLs into `trinote-img://` references the read-only WebView can load.
    /// Matches `api/images|attachments` with any prefix (relative, `/api/…`, or `https://host/…/api/…`).
    private func inlineAttachmentImages(in html: String) async -> String {
        let profileId = self.serverProfileId ?? ""
        let inlined = await TriliumInlineImageCaching.inlineAttachmentImages(
            in: html,
            client: client,
            persistence: persistence,
            serverProfileId: profileId,
            sourceNoteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId),
            serverFileBase: externalServerBaseURL,
            serverFileVersion: serverImageGeneration
        )
        return Self.dedupeTrinoteImageNoteIdAttributesInHTML(inlined)
    }

    /// Rewrites Trilium image URLs for a body that is not this note's `contentString` (slides, includes).
    func htmlForReadOnlyDisplay(_ html: String) async -> String {
        await inlineAttachmentImages(in: html)
    }

    /// Bytes for one `trinote-img://` request (read-only view, editor, and the full-screen viewer).
    func loadImageBytes(routeType: String, entityId: String) async -> Data? {
        let profileId = serverProfileId ?? ""
        let clientForLoad: (any TriliumClientProtocol)? = isOnline ? client : nil
        // After a pull-to-refresh, each server-hosted image is downloaded once more (keeping the cached copy if
        // that fails); everything else, and those images afterwards, is cache first.
        var refetch = false
        if routeType == ServerFileImageURLs.route, serverImageGeneration > 0, clientForLoad != nil {
            refetch = refetchedServerImagePaths.insert(entityId).inserted
        }
        return await TriliumInlineImageCaching.loadImageData(
            routeType: routeType,
            entityId: entityId,
            client: clientForLoad,
            persistence: persistence,
            serverProfileId: profileId,
            sourceNoteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId),
            refetch: refetch
        )
    }

    /// The canvas pictures `fileIds` that this note keeps as attachments, from the cache or the server.
    func loadCanvasPictures(_ fileIds: [String]) async -> [CanvasSceneFiles.Picture] {
        if !attachmentsLoaded { await loadAttachments() }
        return await CanvasSceneFiles.load(fileIds, from: attachments) { item in
            await self.loadImageBytes(routeType: "attachments", entityId: item.attachmentId)
        }
    }

    /// `~imageLink` to mermaid/canvas notes still uses `api/images/{noteId}/…`, but `getNoteContent` returns diagram
    /// source/JSON — not inlinable image bytes — so `inlineAttachmentImages` skips those matches. This pass adds
    /// `data-trinote-image-note-id` so card wrap + tap-to-open can work while the `<img>` keeps loading from the server URL.
    private static func annotateImageLinkApiImageTagsMissingNoteId(in html: String) -> String {
        guard html.containsASCIICaseInsensitive("api/images") else { return html }
        let tagPattern = try! NSRegularExpression(pattern: #"(?i)(<img\b)([^>]+)(>)"#, options: [])
        let idInUrl = try! NSRegularExpression(pattern: #"(?i)api/images/([a-zA-Z0-9_-]+)/"#, options: [])
        let htmlNS = html as NSString
        let full = NSRange(location: 0, length: htmlNS.length)
        let matches = tagPattern.matches(in: html, options: [], range: full)
        guard !matches.isEmpty else { return html }

        var replacements: [(range: NSRange, tag: String)] = []
        replacements.reserveCapacity(matches.count)
        for m in matches {
            guard m.numberOfRanges >= 4 else { continue }
            let inner = htmlNS.substring(with: m.range(at: 2))
            if inner.localizedCaseInsensitiveContains("data-trinote-image-note-id") { continue }
            let innerNS = inner as NSString
            guard let idMatch = idInUrl.firstMatch(in: inner, range: NSRange(location: 0, length: innerNS.length)),
                  idMatch.numberOfRanges >= 2 else { continue }
            let noteId = innerNS.substring(with: idMatch.range(at: 1))
            guard !noteId.isEmpty else { continue }
            let esc = noteId.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            let newTag = "\(htmlNS.substring(with: m.range(at: 1)))\(inner) data-trinote-image-note-id=\"\(esc)\"\(htmlNS.substring(with: m.range(at: 3)))"
            replacements.append((m.range, newTag))
        }
        guard !replacements.isEmpty else { return html }

        let ms = NSMutableString(string: html)
        for item in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            ms.replaceCharacters(in: item.range, with: item.tag)
        }
        return Self.dedupeTrinoteImageNoteIdAttributesInHTML(ms as String)
    }

    /// If both `src` and `data-src` pointed at `api/images/…`, inlining can add duplicate `data-trinote-image-note-id`; keep one.
    private static func dedupeTrinoteImageNoteIdAttributesInHTML(_ html: String) -> String {
        // Runs after every inline pass, and the regex below rebuilds the whole body — megabytes once image
        // data URIs are in it. Only `api/images` targets can produce the duplicate at all.
        guard html.containsASCII("data-trinote-image-note-id") else { return html }
        let p = try! NSRegularExpression(
            pattern: #"(?i)(\sdata-trinote-image-note-id\s*=\s*["'][^"']*["'])(\s+data-trinote-image-note-id\s*=\s*["'][^"']*["'])+"#, options: []
        )
        var s = html
        var safety = 0
        let maxDedupeIterations = 8
        while safety < maxDedupeIterations {
            safety += 1
            let r = NSRange(location: 0, length: (s as NSString).length)
            let next = p.stringByReplacingMatches(in: s, options: [], range: r, withTemplate: "$1")
            if next == s { break }
            s = next
        }
        return s
    }

    // MARK: - Include note (Trilium `<section class="include-note">`)

    /// Re-bake read-only mermaid include/image-link SVGs after Settings appearance changes.
    /// Must restart from `rawContentString`: resolved HTML has already replaced include placeholders
    /// with themed SVG, so running `applyIncludeNoteResolutionIfNeeded` on `contentString` is a no-op.
    private func rerenderMermaidPreviewsForAppearanceChange() async {
        guard !isEditing else { return }
        guard note?.type == .text else { return }
        guard let display = contentString, Self.displayHTMLContainsMermaidPreview(display) else { return }
        guard let raw = rawContentString else { return }

        if bodyNeedsImageRewrite(raw) {
            let inlined = await inlineAttachmentImages(in: raw)
            guard !isEditing else { return }
            contentString = inlined
        } else {
            contentString = raw
        }
        guard !isEditing else { return }
        await applyIncludeNoteResolutionIfNeeded()
    }

    private static func displayHTMLContainsMermaidPreview(_ html: String) -> Bool {
        html.containsASCIICaseInsensitive("mermaid")
    }

    private func applyIncludeNoteResolutionIfNeeded() async {
        guard let note, note.type == .text else { return }
        guard let profileId = serverProfileId, !profileId.isEmpty else { return }
        guard var html = contentString else { return }

        if html.containsASCII("include-note") {
            let resolved = await resolveIncludeNotesInHTML(html, rootNoteId: noteId)
            if resolved != html {
                contentString = resolved
                html = resolved
            }
        }
        // Include resolution can embed nested HTML with new api/images URLs — inline again.
        guard var after = contentString else { return }
        if after.containsASCII("api/images") || after.containsASCII("api/attachments")
            || ServerFileImageURLs.containsCandidates(in: after, serverBase: externalServerBaseURL) {
            let inlined = await inlineAttachmentImages(in: after)
            if inlined != after {
                contentString = inlined
                after = inlined
            }
        }
        let annotated = Self.annotateImageLinkApiImageTagsMissingNoteId(in: after)
        if annotated != after {
            contentString = annotated
            after = annotated
        }
        // Wrap `~imageLink` targets that are canvas/mermaid notes (same card chrome as include-note).
        if after.containsASCII("data-trinote-image-note-id") {
            let wrapped = await wrapImageLinkCanvasMermaidCards(in: after)
            if wrapped != after {
                contentString = wrapped
            }
        }
    }

    /// When `~imageLink` points at a canvas or mermaid note, wrap the figure (or bare `<img>`) in the same
    /// `.trinote-include` card used for include-note previews. Skips images nested inside an already-resolved include card.
    private func wrapImageLinkCanvasMermaidCards(in html: String) async -> String {
        let pattern = try! NSRegularExpression(
            pattern: #"<img\b[^>]*\bdata-trinote-image-note-id\s*=\s*["']([^"']+)["'][^>]*/?>"#,
            options: [.caseInsensitive]
        )
        let htmlNS = html as NSString
        let full = NSRange(location: 0, length: htmlNS.length)
        let matches = pattern.matches(in: html, options: [], range: full)
        guard !matches.isEmpty else { return html }

        let ms = NSMutableString(string: html)
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            guard match.numberOfRanges >= 2 else { continue }
            let imgRange = match.range(at: 0)
            let idRange = match.range(at: 1)
            guard idRange.location != NSNotFound else { continue }
            let noteId = htmlNS.substring(with: idRange).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !noteId.isEmpty else { continue }

            if Self.isImageLinkInsideOpenTrinoteInclude(html: html, imgUTF16Location: imgRange.location) {
                continue
            }

            guard let meta = await resolvedNoteTypeAndTitleForImageLinkWrap(noteId: noteId) else {
                continue
            }
            guard meta.type == .canvas || meta.type == .mermaid else {
                continue
            }

            let replaceRange = Self.expandImageLinkFigureNSRange(html: htmlNS, imgRange: imgRange)
            let imgTag = htmlNS.substring(with: imgRange)
            let cleaned = Self.stripTrinoteImageNoteIdAttribute(from: imgTag)

            let bodyHTML: String
            if meta.type == .mermaid {
                let source = await Self.loadRawMermaidSourceForImageLinkWrap(
                    noteId: noteId,
                    client: client,
                    persistence: persistence,
                    profileId: serverProfileId,
                    isOnline: isOnline
                )
                if let source, let svg = await MermaidRenderer.shared.render(source: source) {
                    bodyHTML = "<div class=\"trinote-include__inner trinote-include__inner--mermaid\">\(svg)</div>"
                } else {
                    bodyHTML = "<div class=\"trinote-include__inner trinote-include__inner--image\">\(cleaned)</div>"
                }
            } else if meta.type == .canvas {
                // `api/images/{noteId}` does not reliably return image bytes for canvas notes (Trilium often
                // serves the Excalidraw JSON), which renders as a broken image in the reader. Mirror the
                // include-canvas path and inline `canvas-export.svg` directly as a data URI. Falls back to
                // the original `<img>` (kept inside an `__inner--image` wrapper) when offline / no attachment.
                if let svg = await canvasExportSVGForEditor(noteId: noteId) {
                    let dataURI = Self.svgDataURI(svg)
                    let escSrc = dataURI
                        .replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "\"", with: "&quot;")
                    let imgTag = IncludeNoteResolver.imageTag(src: escSrc, data: Data(svg.utf8))
                    bodyHTML = "<div class=\"trinote-include__inner trinote-include__inner--image\">\(imgTag)</div>"
                } else {
                    bodyHTML = "<div class=\"trinote-include__inner trinote-include__inner--image\">\(cleaned)</div>"
                }
            } else {
                // Unreachable after `guard meta.type == .canvas || meta.type == .mermaid` — satisfies exhaustive `let bodyHTML`.
                bodyHTML = "<div class=\"trinote-include__inner trinote-include__inner--image\">\(cleaned)</div>"
            }

            let card = IncludeNoteResolver.wrapCard(
                noteId: noteId,
                boxSize: "medium",
                noteType: meta.type.rawValue,
                title: meta.title,
                bodyHTML: bodyHTML
            )
            ms.replaceCharacters(in: replaceRange, with: card)
        }
        return ms as String
    }

    /// Loads the raw mermaid source (UTF-8 string) for `noteId` from SwiftData cache, falling back to
    /// `getNoteContent` when online. Mirrors `IncludeNoteResolver.loadRawBodyString` but is reachable
    /// from `wrapImageLinkCanvasMermaidCards`. Static so it can be called without capturing `self`.
    private static func loadRawMermaidSourceForImageLinkWrap(
        noteId: String,
        client: (any TriliumClientProtocol)?,
        persistence: PersistenceManager,
        profileId: String?,
        isOnline: Bool
    ) async -> String? {
        guard let profileId, !profileId.isEmpty else {
            return nil
        }
        if let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId),
           let data = cached.readableContent, !data.isEmpty,
           let str = String(data: data, encoding: .utf8) {
            return IncludeNoteResolver.normalizedMermaidSource(str)
        }
        guard isOnline, let client else {
            return nil
        }
        do {
            let data = try await client.getNoteContent(noteId)
            let parentNoteIds = (try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId))?.parentNoteIds ?? []
            let policy = CacheExclusionPolicy(persistence: persistence)
            try? persistence.cacheNoteContentIfAllowed(
                noteId,
                content: data,
                parentNoteIds: parentNoteIds,
                serverProfileId: profileId,
                utcDateModified: nil,
                policy: policy
            )
            if let str = String(data: data, encoding: .utf8) {
                return IncludeNoteResolver.normalizedMermaidSource(str)
            }
            return nil
        } catch {
            return nil
        }
    }

    private func resolvedNoteTypeAndTitleForImageLinkWrap(noteId: String) async -> (type: NoteType, title: String)? {
        guard let profileId = serverProfileId, !profileId.isEmpty else { return nil }
        if let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId) {
            let type = NoteType(serverType: cached.noteType)
            let trimmed = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? noteId : trimmed
            return (type, title)
        }
        guard isOnline, let client else { return nil }
        do {
            let response = try await client.getNote(noteId)
            persistNoteResponse(response, profileId: profileId)
            try? persistence.commitBatch()
            let item = NoteItem(from: response)
            let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? noteId : trimmed
            return (item.type, title)
        } catch {
            return nil
        }
    }

    private static func stripTrinoteImageNoteIdAttribute(from imgTag: String) -> String {
        let p = try! NSRegularExpression(
            pattern: #"\sdata-trinote-image-note-id\s*=\s*["'][^"']*["']"#,
            options: [.caseInsensitive]
        )
        let ns = imgTag as NSString
        return p.stringByReplacingMatches(in: imgTag, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// True when the UTF-16 `imgUTF16Location` in `html` lies inside an unclosed `<section class="trinote-include" …>`.
    private static func isImageLinkInsideOpenTrinoteInclude(html: String, imgUTF16Location: Int) -> Bool {
        let htmlNS = html as NSString
        guard imgUTF16Location > 0, imgUTF16Location <= htmlNS.length else { return false }
        let prefix = htmlNS.substring(with: NSRange(location: 0, length: imgUTF16Location))
        let prefixNS = prefix as NSString
        let openPattern = try! NSRegularExpression(pattern: #"(?i)<section\b[^>]*>"#, options: [])
        let cardPattern = try! NSRegularExpression(
            pattern: #"(?i)\bclass=["'][^"']*\btrinote-include\b[^"']*["']"#,
            options: []
        )
        let closePattern = try! NSRegularExpression(pattern: #"(?i)</section>"#, options: [])
        var depth = 0
        var pos = 0
        let len = prefixNS.length
        while pos < len {
            let rest = NSRange(location: pos, length: len - pos)
            let o = openPattern.firstMatch(in: prefix, options: [], range: rest)
            let c = closePattern.firstMatch(in: prefix, options: [], range: rest)
            let oLoc = o?.range.location ?? Int.max
            let cLoc = c?.range.location ?? Int.max
            if oLoc == Int.max && cLoc == Int.max { break }
            if cLoc < oLoc {
                guard let cMatch = c else { break }
                depth = max(0, depth - 1)
                pos = NSMaxRange(cMatch.range)
            } else {
                guard let oMatch = o else { break }
                // Inside a card every section counts, or a tab or link preview in it would seem to close the card.
                let tag = prefixNS.substring(with: oMatch.range)
                if depth > 0 || cardPattern.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) != nil {
                    depth += 1
                }
                pos = NSMaxRange(oMatch.range)
            }
        }
        return depth > 0
    }

    /// If the `<img>` sits in `<figure class="…image…">`, return the full figure range; otherwise the `img` range.
    private static func expandImageLinkFigureNSRange(html: NSString, imgRange: NSRange) -> NSRange {
        guard NSMaxRange(imgRange) <= html.length else { return imgRange }
        guard imgRange.location > 0 else { return imgRange }
        let before = html.substring(with: NSRange(location: 0, length: imgRange.location))
        let beforeNS = before as NSString
        var lastFig = NSNotFound
        var search = NSRange(location: 0, length: beforeNS.length)
        while true {
            let found = beforeNS.range(of: "<figure", options: [.caseInsensitive], range: search)
            if found.location == NSNotFound { break }
            lastFig = found.location
            let next = found.location + 1
            if next >= beforeNS.length { break }
            search = NSRange(location: next, length: beforeNS.length - next)
        }
        if lastFig == NSNotFound { return imgRange }

        let openScanEnd = min(lastFig + 500, html.length)
        let tagClose = html.range(of: ">", options: [], range: NSRange(location: lastFig, length: openScanEnd - lastFig))
        if tagClose.location == NSNotFound { return imgRange }
        let openTag = html.substring(with: NSRange(location: lastFig, length: tagClose.location - lastFig + 1))
        let openLower = openTag.lowercased()
        guard openLower.contains("class="), openLower.contains("image") else { return imgRange }

        // Require immediate enclosure: the first `</figure>` after this `<figure…>` must come *after*
        // the `<img>`; otherwise an unwrapped `<img>` between two figures would pair with the wrong
        // opener and swallow unrelated HTML.
        let afterOpenTag = tagClose.location + 1
        guard afterOpenTag <= html.length else { return imgRange }
        let firstClose = html.range(
            of: "</figure>",
            options: [.caseInsensitive],
            range: NSRange(location: afterOpenTag, length: html.length - afterOpenTag)
        )
        if firstClose.location == NSNotFound { return imgRange }
        if firstClose.location < imgRange.location { return imgRange }
        return NSRange(location: lastFig, length: NSMaxRange(firstClose) - lastFig)
    }

    // MARK: - Editor display decoration (linked canvas/mermaid/imageLink → scheme URLs)

    /// Replaces every `<img src="…api/(images|attachments)/{id}/…">` with a `trinote-img://` URL so the
    /// rich text editor's bundle-loaded `WKWebView` (which has no access to the Trilium server's relative
    /// paths) can render the picture. Canvas and mermaid `~imageLink`s become include-note cards instead.
    ///
    /// The original `src` is preserved in `data-trinote-original-src` (round-tripped through TipTap by way of the
    /// `originalSrc` attribute added in `editor.html`), so `undecorateLinkedImagesFromEditor` can restore the
    /// canonical Trilium HTML before saving or storing drafts.
    private func decorateLinkedImagesForEditor(in html: String) async -> String {
        let decorated = await decorateTriliumImagesForEditor(in: html)
        // Same-origin images outside Trilium (`/media/x.png`) would resolve against the editor's bundle page; they
        // load through the scheme handler instead, and keep their written `src` in `data-trinote-original-src`.
        return ServerFileImageURLs.rewriteImageSources(
            in: decorated,
            serverBase: externalServerBaseURL,
            version: serverImageGeneration,
            keepingOriginal: true
        )
    }

    private func decorateTriliumImagesForEditor(in html: String) async -> String {
        guard html.containsASCIICaseInsensitive("api/images")
                || html.containsASCIICaseInsensitive("api/attachments") else { return html }

        // `(?i)` would put NSRegularExpression into a slow path on long strings; we use `.caseInsensitive` instead.
        let pattern = try! NSRegularExpression(
            pattern: #"<img\b([^>]*?)\bsrc\s*=\s*(["'])([^"']*?api/(attachments|images)/([a-zA-Z0-9_-]+)/[^"']*)\2([^>]*?)>"#,
            options: [.caseInsensitive]
        )
        let htmlNS = html as NSString
        let full = NSRange(location: 0, length: htmlNS.length)
        let matches = pattern.matches(in: html, options: [], range: full)
        guard !matches.isEmpty else { return html }

        let ms = NSMutableString(string: html)
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            guard match.numberOfRanges >= 7 else { continue }
            let preAttrs = htmlNS.substring(with: match.range(at: 1))
            let quote = htmlNS.substring(with: match.range(at: 2))
            let originalSrc = htmlNS.substring(with: match.range(at: 3))
            let routeType = htmlNS.substring(with: match.range(at: 4)).lowercased()
            let entityId = htmlNS.substring(with: match.range(at: 5))
            let postAttrs = htmlNS.substring(with: match.range(at: 6))

            // Skip if this <img> already carries `data-trinote-original-src` — likely a re-decoration pass
            // (e.g. the user just toggled edit mode without fully exiting and the editor still holds decorated HTML).
            if preAttrs.localizedCaseInsensitiveContains("data-trinote-original-src")
                || postAttrs.localizedCaseInsensitiveContains("data-trinote-original-src") {
                continue
            }

            // Canvas/mermaid `~imageLink` references render as broken images in the editor (they are not real
            // image bytes), so we swap the whole `<figure>…<img>…</figure>` block for a `<section class="include-note">`.
            // The TipTap `IncludeNote` extension preserves `data-trinote-imagelink-original-src`, and
            // `undecorateLinkedImagesFromEditor` flips the section back into the canonical figure-wrapped imageLink HTML
            // tag on save so we never poison Trilium's `~imageLink` schema with an `~includeNote` reference.
            if routeType == "images",
               let meta = await resolvedNoteTypeAndTitleForImageLinkWrap(noteId: entityId),
               meta.type == .canvas || meta.type == .mermaid {
                let escId = entityId
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                let escSrc = originalSrc
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                let replaceRange = Self.expandImageLinkFigureNSRange(html: htmlNS, imgRange: match.range)
                // The figure itself travels with the swap, so saving brings back its width, caption and block id.
                let originalHTML = htmlNS.substring(with: replaceRange).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                let section = "<section class=\"include-note\" data-note-id=\"\(escId)\" data-box-size=\"medium\" data-trinote-imagelink-original-src=\"\(escSrc)\" data-trinote-imagelink-original-html=\"\(originalHTML)\"></section>"
                ms.replaceCharacters(in: replaceRange, with: section)
                continue
            }

            let displaySrc = TriliumImageScheme.url(routeType: routeType, entityId: entityId)
            let escOrig = originalSrc
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            let newTag = "<img\(preAttrs) src=\(quote)\(displaySrc)\(quote) data-trinote-original-src=\"\(escOrig)\"\(postAttrs)>"
            ms.replaceCharacters(in: match.range, with: newTag)
        }
        return ms as String
    }

    /// Resolves the appropriate inlined `data:` URI for a single decorated `<img>`. Canvas → `canvas-export.svg`
    /// attachment, mermaid → freshly rendered SVG via `MermaidRenderer`, everything else → the same byte-fetch
    /// path as `inlineAttachmentImages` (image cache → server). Returns `nil` if no usable bytes are available.
    private func editorInlinedDataURI(routeType: String, entityId: String) async -> String? {
        if routeType == "images" {
            if let meta = await resolvedNoteTypeAndTitleForImageLinkWrap(noteId: entityId) {
                switch meta.type {
                case .mermaid:
                    let source = await Self.loadRawMermaidSourceForImageLinkWrap(
                        noteId: entityId,
                        client: client,
                        persistence: persistence,
                        profileId: serverProfileId,
                        isOnline: isOnline
                    )
                    guard let source, !source.isEmpty else { return nil }
                    guard let svg = await MermaidRenderer.shared.render(source: source) else { return nil }
                    return Self.svgDataURI(svg)
                case .canvas:
                    guard let svg = await canvasExportSVGForEditor(noteId: entityId) else { return nil }
                    return Self.svgDataURI(svg)
                default:
                    break
                }
            }
            // Fall through to the byte-fetch path for image-typed notes (and unknown/text targets that
            // happen to have inlinable content — same heuristic as `inlineAttachmentImages`).
            return await fetchInlinableDataURI(routeType: "images", entityId: entityId)
        } else {
            return await fetchInlinableDataURI(routeType: "attachments", entityId: entityId)
        }
    }

    /// Mirrors the byte-fetch + plausibility check from `inlineAttachmentImages`, but returns the data URI as a
    /// string instead of mutating an HTML buffer. Caches successful downloads in the same image cache, so a
    /// subsequent read-only render hits the cache.
    private func fetchInlinableDataURI(routeType: String, entityId: String) async -> String? {
        let profileId = self.serverProfileId ?? ""
        let clientForLoad: (any TriliumClientProtocol)? = isOnline ? client : nil
        guard let data = await TriliumInlineImageCaching.loadImageData(
            routeType: routeType,
            entityId: entityId,
            client: clientForLoad,
            persistence: persistence,
            serverProfileId: profileId,
            sourceNoteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId)
        ), data.isPlausibleInlineImagePayload else {
            return nil
        }
        let mime = data.detectImageMIME()
        // The editor only needs display pixels; `data-trinote-original-src` carries the real reference
        // through to the save, so a preview here costs nothing and keeps the editor's HTML small.
        if let preview = await EditorImagePreview.downscaledJPEG(from: data, mime: mime) {
            return "data:image/jpeg;base64,\(preview.base64EncodedString())"
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    /// Loads the canvas-export.svg for `noteId`, mirroring `IncludeNoteResolver.canvasExportSVGPreviewTag` but
    /// returning the raw SVG bytes (as a UTF-8 string) so we can build a `data:image/svg+xml;…` URI.
    private func canvasExportSVGForEditor(noteId: String) async -> String? {
        guard let profileId = serverProfileId, !profileId.isEmpty else { return nil }
        let clientForLoad: (any TriliumClientProtocol)? = isOnline ? client : nil
        guard let attachmentId = await canvasExportSVGAttachmentIdForEditor(noteId: noteId) else { return nil }
        guard let data = await TriliumInlineImageCaching.loadImageData(
            routeType: "attachments",
            entityId: attachmentId,
            client: clientForLoad,
            persistence: persistence,
            serverProfileId: profileId,
            sourceNoteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId)
        ), !data.isEmpty else {
            return nil
        }
        return String(data: SVGDarkMode.adaptedForWebKit(data), encoding: .utf8)
    }

    private func canvasExportSVGAttachmentIdForEditor(noteId: String) async -> String? {
        guard isOnline, let client else { return nil }
        return await TriliumInlineImageCaching.canvasExportSVGAttachmentId(noteId: noteId, client: client)
    }

    private static func svgDataURI(_ svg: String) -> String {
        let b64 = Data(svg.utf8).base64EncodedString()
        return "data:image/svg+xml;base64,\(b64)"
    }

    /// Replaces every `<section class="include-note" data-trinote-imagelink-original-src="…">…</section>` (the
    /// Trinote-only display swap for canvas/mermaid `~imageLink` references — see `decorateLinkedImagesForEditor`)
    /// with the canonical `<figure class="image"><img src="…"></figure>` so the saved HTML keeps the imageLink
    /// schema. Real `~includeNote` sections (which never have the marker attribute) are left untouched.
    private static func unwrapImageLinkIncludeSections(in html: String) -> String {
        // Ordering of attributes inside the `<section …>` opening tag is not stable (TipTap may rewrite them), so
        // we capture everything before/after `data-trinote-imagelink-original-src` and verify the `class` attribute
        // mentions `include-note` after extraction. `[\s\S]*?` lets us cross newlines for the body without enabling
        // global multiline mode.
        let pattern = try! NSRegularExpression(
            pattern: #"<section\b([^>]*?)\bdata-trinote-imagelink-original-src\s*=\s*(["'])([^"']*)\2([^>]*)>([\s\S]*?)</section>"#,
            options: [.caseInsensitive]
        )
        let htmlNS = html as NSString
        let full = NSRange(location: 0, length: htmlNS.length)
        let matches = pattern.matches(in: html, options: [], range: full)
        guard !matches.isEmpty else { return html }

        let ms = NSMutableString(string: html)
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            guard match.numberOfRanges >= 5 else { continue }
            let pre = htmlNS.substring(with: match.range(at: 1))
            let post = htmlNS.substring(with: match.range(at: 4))
            let combined = pre + " " + post
            // Real include-note sections without the marker should never reach this regex (the marker is required
            // by the pattern), but double-check the class so a stray attribute on some other section doesn't get
            // rewritten as an `<img>`.
            let lower = combined.lowercased()
            guard lower.contains("class=") && lower.contains("include-note") else { continue }
            if let original = imageLinkOriginalFigure(inAttributes: combined) {
                ms.replaceCharacters(in: match.range, with: original)
                continue
            }
            let storedSrc = htmlNS.substring(with: match.range(at: 3))
            let originalSrc = storedSrc
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
            let escSrc = originalSrc
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            let img = "<figure class=\"image\"><img src=\"\(escSrc)\"></figure>"
            ms.replaceCharacters(in: match.range, with: img)
        }
        return ms as String
    }

    /// The `<figure>` a canvas or Mermaid `~imageLink` swap replaced, from the section's attributes.
    private static func imageLinkOriginalFigure(inAttributes attributes: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: #"data-trinote-imagelink-original-html\s*=\s*"([^"]*)""#, options: [.caseInsensitive])
        let ns = attributes as NSString
        guard let match = pattern.firstMatch(in: attributes, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let original = ns.substring(with: match.range(at: 1)).removingPercentEncoding
        return original?.isEmpty == false ? original : nil
    }

    /// Reverses `decorateLinkedImagesForEditor`: for every `<img>` carrying `data-trinote-original-src`, restore
    /// the original server-relative URL onto `src` (and `data-cke-saved-src` if Trilium had been writing both),
    /// then strip `data-trinote-original-src`. Also unwraps any `<section class="include-note">` that carries
    /// `data-trinote-imagelink-original-src` — those are Trinote-only display swaps for canvas/mermaid `~imageLink`
    /// references and must round-trip back to Trilium's figure-wrapped imageLink HTML so we never silently rewrite the
    /// canonical Trilium HTML into an `~includeNote` reference. Pure string surgery — safe to call from any actor.
    static func undecorateLinkedImagesFromEditor(in html: String) -> String {
        let needsImgUndecorate = html.containsASCIICaseInsensitive("data-trinote-original-src")
        let needsSectionUndecorate = html.containsASCIICaseInsensitive("data-trinote-imagelink-original-src")
        guard needsImgUndecorate || needsSectionUndecorate else { return html }
        var working = html
        if needsSectionUndecorate {
            working = unwrapImageLinkIncludeSections(in: working)
            if !working.containsASCIICaseInsensitive("data-trinote-original-src") {
                return working
            }
        }
        let tagPattern = try! NSRegularExpression(pattern: #"<img\b([^>]*)>"#, options: [.caseInsensitive])
        let htmlNS = working as NSString
        let full = NSRange(location: 0, length: htmlNS.length)
        let matches = tagPattern.matches(in: working, options: [], range: full)
        guard !matches.isEmpty else { return working }

        let origSrcPattern = try! NSRegularExpression(
            pattern: #"\sdata-trinote-original-src\s*=\s*(["'])([^"']*)\1"#,
            options: [.caseInsensitive]
        )
        let stripPattern = try! NSRegularExpression(
            pattern: #"\sdata-trinote-original-src\s*=\s*(["'])[^"']*\1"#,
            options: [.caseInsensitive]
        )
        let srcReplacePattern = try! NSRegularExpression(
            pattern: #"(\s)src(\s*=\s*)(["'])[^"']*\3"#,
            options: [.caseInsensitive]
        )
        let ckeSavedSrcPattern = try! NSRegularExpression(
            pattern: #"(\s)data-cke-saved-src(\s*=\s*)(["'])[^"']*\3"#,
            options: [.caseInsensitive]
        )

        let ms = NSMutableString(string: working)
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            let inner = htmlNS.substring(with: match.range(at: 1))
            let innerNS = inner as NSString
            let innerFull = NSRange(location: 0, length: innerNS.length)
            guard let origMatch = origSrcPattern.firstMatch(in: inner, options: [], range: innerFull),
                  origMatch.numberOfRanges >= 3 else { continue }
            let storedOrig = innerNS.substring(with: origMatch.range(at: 2))
            let originalSrc = storedOrig
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
            // `escapedTemplate(for:)` keeps `$`/`\` in the URL from being interpreted as backreferences.
            let templateOrig = NSRegularExpression.escapedTemplate(for: originalSrc)

            var newInner = srcReplacePattern.stringByReplacingMatches(
                in: inner, options: [], range: innerFull,
                withTemplate: "$1src$2$3\(templateOrig)$3"
            )
            // CKEditor's older saved HTML used both `src` and `data-cke-saved-src`. Keep them aligned.
            let afterSrcNS = newInner as NSString
            let afterSrcRange = NSRange(location: 0, length: afterSrcNS.length)
            if ckeSavedSrcPattern.firstMatch(in: newInner, options: [], range: afterSrcRange) != nil {
                newInner = ckeSavedSrcPattern.stringByReplacingMatches(
                    in: newInner, options: [], range: afterSrcRange,
                    withTemplate: "$1data-cke-saved-src$2$3\(templateOrig)$3"
                )
            }
            let strippedNS = newInner as NSString
            let strippedRange = NSRange(location: 0, length: strippedNS.length)
            newInner = stripPattern.stringByReplacingMatches(
                in: newInner, options: [], range: strippedRange, withTemplate: ""
            )

            ms.replaceCharacters(in: match.range, with: "<img\(newInner)>")
        }
        return ms as String
    }

    /// Re-expand includes for read-only display after saving canonical editor HTML (`raw` + `contentString` already match saved body).
    private func refreshResolvedTextNoteDisplayAfterSave() async {
        guard note?.type == .text else { return }
        guard var s = contentString, !s.isEmpty else { return }
        if s.containsASCII("api/images") || s.containsASCII("api/attachments")
            || ServerFileImageURLs.containsCandidates(in: s, serverBase: externalServerBaseURL) {
            let inlined = await inlineAttachmentImages(in: s)
            if inlined != s {
                contentString = inlined
                s = inlined
            }
        }
        await applyIncludeNoteResolutionIfNeeded()
    }

    /// What the rich text editor may do with link previews in this note: turn a link into one from its menu when the
    /// server understands them (Trilium v0.104+), and turn pasted or typed URLs into one by itself when Trilium's
    /// auto link previews option is on too and the note is on the server (whose attachments hold the pictures).
    var linkPreviewSupport: LinkPreviewSupport {
        let available = TriliumServerCompatibility.supportsLinkPreviewCreation(appState.serverAppInfo)
        return LinkPreviewSupport(
            available: available,
            auto: available && appState.serverAutoLinkPreviewsEnabled && !noteId.isOfflineLocalNoteId
        )
    }

    /// The details of `url` for a link preview in this note (`POST /api/link-embed/metadata`), with the reason when
    /// there are none. `explicit` is a conversion the user picked from a link's menu, which Trilium's auto link
    /// previews option doesn't govern.
    func linkPreviewAnswer(url: String, explicit: Bool) async -> LinkPreviewAnswer {
        let support = linkPreviewSupport
        let problem: LinkPreviewProblem?
        if !support.available {
            problem = .serverTooOld
        } else if !explicit && !appState.serverAutoLinkPreviewsEnabled {
            problem = .autoPreviewsOff
        } else if noteId.isOfflineLocalNoteId {
            problem = .noteNotOnServer
        } else if !isOnline || client == nil {
            problem = .offline
        } else {
            problem = nil
        }
        if let problem {
            Log.api.info("Link preview (\(explicit ? "asked for" : "automatic")) not requested: \(String(describing: problem))")
            return LinkPreviewAnswer(metadata: nil, problem: problem)
        }
        guard let client else { return LinkPreviewAnswer(metadata: nil, problem: .offline) }
        do {
            let metadata = try await client.fetchLinkPreviewMetadata(url: url, noteId: noteId)
            if metadata.unresolved == true {
                // A server that can't reach the page (no way out to the internet, or turned away by the site): the
                // phone often can.
                if let read = await linkPreviewReadOnDevice(url: url, client: client) {
                    Log.api.info("Link preview: the server could not read the page, so it was read on this device")
                    return LinkPreviewAnswer(metadata: read, problem: nil)
                }
                Log.api.info("Link preview: neither the server nor this device could read the page")
                return LinkPreviewAnswer(metadata: metadata, problem: .pageUnreadable)
            }
            return LinkPreviewAnswer(metadata: metadata, problem: nil)
        } catch {
            Log.api.warning("Link preview metadata request failed: \(error)")
            if let read = await linkPreviewReadOnDevice(url: url, client: client) {
                return LinkPreviewAnswer(metadata: read, problem: nil)
            }
            return LinkPreviewAnswer(metadata: nil, problem: .requestFailed(error.localizedDescription))
        }
    }

    /// Reads link preview pages on the phone when the server can't (`LinkPreviewOnDevice`); tests swap it.
    var linkPreviewPageReader: any LinkPreviewPageReading = LinkPreviewPageReader.shared

    private func linkPreviewReadOnDevice(url: String, client: any TriliumClientProtocol) async -> LinkPreviewMetadata? {
        let usesAttachments = appState.serverAppInfo.map {
            TriliumServerCompatibility.isAppVersion($0.appVersion, atLeast: "0.105.0")
        } ?? true
        return await LinkPreviewOnDevice.metadata(
            for: url,
            reader: linkPreviewPageReader,
            client: client,
            noteId: noteId,
            usesAttachments: usesAttachments
        )
    }

    /// HTML for one `<section class="include-note">` placeholder (used by the rich-text editor NodeView preview).
    /// - Parameter rawEmbed: The stored embed itself, percent-encoded by the editor, for one that says more than a
    ///   note and a size: a v0.107 figure with a caption or an excerpt, or an embedded attachment.
    func resolvedIncludePreviewHTML(noteId: String, boxSize: String, rawEmbed: String? = nil) async -> String {
        if let fragment = rawEmbed?.removingPercentEncoding, !fragment.isEmpty {
            return await resolveIncludeNotesInHTML(fragment, rootNoteId: self.noteId)
        }
        let includedId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !includedId.isEmpty else { return "" }
        let box = Self.normalizedIncludeBoxSize(boxSize)
        let esc = includedId.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let fragment = "<section class=\"include-note\" data-note-id=\"\(esc)\" data-box-size=\"\(box)\"></section>"
        return await resolveIncludeNotesInHTML(fragment, rootNoteId: self.noteId)
    }

    private static func normalizedIncludeBoxSize(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch s {
        case "small", "medium", "full": return s
        default: return "medium"
        }
    }

    private func resolveIncludeNotesInHTML(_ html: String, rootNoteId: String) async -> String {
        let profileId = serverProfileId ?? ""
        let resolver = IncludeNoteResolver(
            client: client,
            persistence: persistence,
            profileId: profileId,
            protectedSessionActive: appState.protectedSessionActive,
            isOnline: appState.isOnline,
            inlineAttachmentImages: { [weak self] h in
                guard let self else { return h }
                return await self.inlineAttachmentImages(in: h)
            }
        )
        return await resolver.resolve(html: html, seenNoteIds: [rootNoteId], nestingLevel: 0, maxNesting: 3)
    }

    /// Pull-to-refresh: fetches metadata + content into local vars first,
    /// then applies everything to @Observable state in one batch. This
    /// prevents mid-flight SwiftUI re-evaluation from cancelling the
    /// URLSession content request.
    ///
    /// - Parameter force: When `true` (the default for the `.refreshable` gesture), always
    ///   re-fetches `getNoteContent` and re-publishes `contentString` even if the server's
    ///   `utcDateModified` matches the SwiftData cache. This is what the user expects from a
    ///   pull-to-refresh gesture, and avoids a stale-view bug where SyncManager had already
    ///   written the latest body to SwiftData (so the timestamps match) while the live
    ///   `contentString` still held the previous revision.
    func refresh(force: Bool = false) async {
        guard let client else { return }
        let nid = self.noteId
        let profileId = self.serverProfileId ?? ""
        let generation = noteMetadataGeneration

        // 1) Fetch metadata into local vars (no @Observable writes yet)
        var metaResponse: NoteResponse?
        var serverDate: String?
        do {
            let response = try await client.getNote(nid)
            if response.isDeleted {
                handleServerDeletedNote(noteId: nid)
                return
            }
            metaResponse = response
            serverDate = response.utcDateModified
            serverBlobId = response.blobId
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError {
                return
            }
            if case .notFound = apiError {
                handleServerDeletedNote(noteId: nid)
                return
            }
            Log.api.error("Note detail refresh: getNote failed — leaving UI unchanged")
        }

        // 2) Compare timestamps
        let cachedNote = try? self.persistence.fetchCachedNote(id: nid, serverProfileId: profileId)
        let cachedDate = cachedNote?.utcDateModified
        let serverIsNewer = serverDate != nil && (cachedDate == nil || serverDate! > cachedDate!)

        loadContentFromCache()
        let hasUsableBody = hasUsableDisplayedBodyContent()
        let bodyConfirmedEmpty = TriliumNoteBodyPolicy.isBodyConfirmedEmpty(
            serverBlobId: metaResponse?.blobId ?? serverBlobId,
            cachedContent: cachedNote?.readableContent,
            contentFetchedAt: cachedNote?.contentFetchedAt
        )

        if !force, !serverIsNewer, hasUsableBody || bodyConfirmedEmpty {
            if let response = metaResponse, generation == noteMetadataGeneration {
                self.note = NoteItem(from: response)
                self.serverUtcDateModified = serverDate
                self.serverVerified = true
                await updateSharedPublicState(client: client)
            }
            // SyncManager may have written the latest body to SwiftData while this view was
            // open. Re-publish from cache so the WKWebView picks it up — without this, the
            // user has to back out and re-enter the note to see the new content (`load()`
            // does the same `loadContentFromCache()` call on entry).
            if let raw = self.rawContentString, bodyNeedsImageRewrite(raw) {
                self.contentString = await self.inlineAttachmentImages(in: raw)
            }
            await applyIncludeNoteResolutionIfNeeded()
            await loadChildNotes()
            await loadNotesEditedOnDay()
            return
        }

        // 3) Fetch content into local vars (still no @Observable writes)
        var fetchedData: Data?
        var fetchedHTML: String?
        var skipApplyingStaleMetaNote = false
        // An edit saved here and still waiting to upload stays on screen; the server's body comes after it lands.
        let queued = queuedLocalBody()
        if queued == nil {
            do {
                let data = try await client.getNoteContent(nid)
                fetchedData = data
                fetchedHTML = String(data: data, encoding: .utf8)
            } catch {
                let apiError = APIError.from(error)
                if case .cancelled = apiError {
                    return
                }
                Log.api.error("Note detail refresh: getNoteContent failed — will apply meta only; content may stay stale or empty")
                if let meta = metaResponse, meta.isProtected, Self.protectedSessionLikelyEnded(error),
                   await !appState.reopenServerProtectedSessionAfterItEnded() {
                    self.appState.protectedSessionActive = false
                    self.needsProtectedSession = true
                    skipApplyingStaleMetaNote = true
                    await resyncNoteTitlesWithProtectedSession()
                }
            }
        }

        // 4) All network done — apply everything to @Observable state
        if let response = metaResponse {
            if !skipApplyingStaleMetaNote, generation == noteMetadataGeneration {
                self.note = NoteItem(from: response)
                self.serverUtcDateModified = serverDate
                self.serverVerified = true
                if let pid = self.serverProfileId {
                    persistNoteResponse(response, profileId: pid)
                    try? persistence.commitBatch()
                }
                await updateSharedPublicState(client: client)
            } else {
                self.serverUtcDateModified = serverDate
                self.serverVerified = true
            }
        }

        guard let data = fetchedData else {
            if let queued {
                await showQueuedLocalBody(queued)
                await applyIncludeNoteResolutionIfNeeded()
            }
            await loadChildNotes()
            await loadNotesEditedOnDay()
            return
        }
        self.content = data
        self.serverContentHash = fetchedHTML?.hashValue
        self.rawContentString = fetchedHTML

        var displayHTML = fetchedHTML
        if let html = displayHTML, bodyNeedsImageRewrite(html) {
            displayHTML = await self.inlineAttachmentImages(in: html)
        }
        self.contentString = displayHTML
        await applyIncludeNoteResolutionIfNeeded()

        if let pid = self.serverProfileId {
            cacheNoteContentIfAllowed(
                nid, content: data, profileId: pid,
                utcDateModified: serverDate
            )
        }
        self.checkForDraft()

        await loadChildNotes()
        await loadNotesEditedOnDay()
    }

    func loadAttachments() async {
        let nid = self.noteId
        guard let client else {
            attachmentsLoaded = true
            return
        }
        do {
            let responses = try await client.getNoteAttachments(nid)
            self.attachments = responses.map(AttachmentItem.init)
        } catch {
            let apiError = APIError.from(error)
            if case .cancelled = apiError { return }
            Log.api.error("Failed to load attachments")
        }
        attachmentsLoaded = true
    }

    func loadBreadcrumbs(treeVM: TreeViewModel?) async {
        let nid = self.noteId
        if let treeVM {
            self.breadcrumbs = await treeVM.breadcrumbs(for: nid)
        }
    }

    // MARK: - To-do Task States

    /// Sets the to-do item whose checkbox is the `index`-th on the read-only page (included-note cards not counted)
    /// to `stateName`, as Trilium stores it, and queues the body for upload. The page already shows the change.
    func setTaskState(index: Int, stateName: String) {
        guard let raw = rawContentString ?? contentString else { return }
        let definition = appState.taskStates.definition(named: stateName)
        let isCompleted = stateName == TaskStateCatalog.doneName || definition?.isCompleted == true
        let title = definition?.displayTitle
        guard let newRaw = TodoTaskStateHTML.settingState(
            stateName, isCompleted: isCompleted, title: title, checkboxIndex: index, in: raw
        ) else { return }
        rawContentString = newRaw
        serverContentHash = newRaw.hashValue

        if let display = contentString,
           let newDisplay = TodoTaskStateHTML.settingState(
               stateName, isCompleted: isCompleted, title: title, checkboxIndex: index, in: display
           ) {
            // Bump before assigning so the web view keeps its live page instead of reloading.
            checkboxOnlyContentRevision += 1
            contentString = newDisplay
        }
        saveNoteBodyChange(newRaw)
    }

    // MARK: - Note excerpts edited in place

    /// The last excerpt save asked for. Each waits for the one before, because it names the range that one leaves.
    private var lastExcerptSave: Task<Bool, Never>?
    private var excerptsChangedThisSession = false

    /// What an embed shows, ready for the editor: an excerpt's blocks, or a whole included note when `block` is empty.
    /// `nil` when it can't be edited here.
    func excerptContentForEditor(noteId excerptNoteId: String, block: String) async -> String? {
        guard isOnline, excerptNoteId != noteId, let client else { return nil }
        let html: String?
        if block.isEmpty {
            html = (try? await client.getNoteContent(excerptNoteId)).flatMap { String(data: $0, encoding: .utf8) }
        } else {
            html = try? await client.getNoteBlocks(noteId: excerptNoteId, block: block)
        }
        guard let html else { return nil }
        return await decorateLinkedImagesForEditor(in: html)
    }

    /// An included note's type, for its ⋮ menu: from the device's copy, else the server.
    func includedNoteType(_ includedNoteId: String) async -> String? {
        if let profileId = serverProfileId, let cached = try? persistence.fetchCachedNote(id: includedNoteId, serverProfileId: profileId) {
            return cached.noteType
        }
        guard isOnline, let client else { return nil }
        return try? await client.getNote(includedNoteId).type
    }

    /// Writes an excerpt's blocks back to the note they belong to. `block` is the range as the server knows it,
    /// `newBlock` the one it leaves.
    func saveExcerpt(noteId excerptNoteId: String, block: String, newBlock: String, html: String) async -> Bool {
        excerptsChangedThisSession = true
        let previous = lastExcerptSave
        let save = Task { @MainActor in
            _ = await previous?.value
            return await writeExcerpt(noteId: excerptNoteId, block: block, newBlock: newBlock, html: html)
        }
        lastExcerptSave = save
        return await save.value
    }

    private func writeExcerpt(noteId excerptNoteId: String, block: String, newBlock: String, html: String) async -> Bool {
        guard let client else { return false }
        do {
            let content = Self.undecorateLinkedImagesFromEditor(in: html)
            if block.isEmpty {
                // A whole included note.
                try await client.updateNoteContent(excerptNoteId, content: Data(content.utf8), contentType: "text/html")
            } else {
                try await client.updateNoteBlocks(noteId: excerptNoteId, block: block, content: content)
            }
            if let profileId = serverProfileId, let body = try? await client.getNoteContent(excerptNoteId) {
                cacheNoteContentIfAllowed(excerptNoteId, content: body, profileId: profileId)
                try? persistence.commitBatch()
            }
            if newBlock != block { moveExcerptReference(of: excerptNoteId, from: block, to: newBlock) }
            return true
        } catch {
            Log.api.error("Couldn't save an excerpt: \(error)")
            saveError = block.isEmpty
                ? String(localized: "The included note couldn’t be saved. Check your connection and try again.", comment: "Editing an included note in place: the save failed")
                : String(localized: "The excerpt couldn’t be saved. Check your connection and try again.", comment: "Editing a note excerpt in place: the save failed")
            showSaveError = true
            return false
        }
    }

    /// The blocks have already changed in their own note and no Cancel undoes that, so this note's copies follow now
    /// instead of waiting for it to be saved: the stored body, and what Cancel and autosave compare with.
    private func moveExcerptReference(of excerptNoteId: String, from block: String, to newBlock: String) {
        func moved(_ html: String) -> String {
            ContentEmbedEdit.movingExcerpts(of: excerptNoteId, from: block, to: newBlock, in: html)
        }
        editSessionOriginalBody = editSessionOriginalBody.map(moved)
        autosaveBaseline = autosaveBaseline.map(moved)
        resumedDraftBodies = Set(resumedDraftBodies.map(moved))
        let stored = richTextEditorSeedHTML
        let updated = moved(stored)
        guard updated != stored, let note, saveNoteBodyChange(updated, mime: Self.editorBodyMime(for: note)) else { return }
        rawContentString = updated
        serverContentHash = updated.hashValue
    }

    /// Reading view holds this note with its excerpts already drawn, so after an excerpt changed it's drawn again,
    /// even when the note around it wasn't saved.
    private func redrawExcerptsAfterEditing() {
        guard excerptsChangedThisSession else { return }
        excerptsChangedThisSession = false
        let lastSave = lastExcerptSave
        Task { [weak self] in
            _ = await lastSave?.value
            guard let self, !self.isEditing, let stored = self.rawContentString else { return }
            self.contentString = stored
            await self.refreshResolvedTextNoteDisplayAfterSave()
        }
    }

    func reportExcerptCannotBeEdited() {
        showTransientEditorMessage(String(localized: "This excerpt can’t be edited here. Check your connection, or edit it in its own note.", comment: "Turning on Editable for a note excerpt failed"))
    }

    // MARK: - Markdown Task States

    /// Sets the `index`-th Markdown to-do item to `stateName` by writing its symbol (`[ ]`, `[x]`, `[/]` …) into the
    /// source. A state without a Markdown symbol can't be stored in Markdown, so it's ignored.
    func setMarkdownTaskState(index: Int, stateName: String) {
        guard let raw = contentString else { return }
        let symbol: String
        switch stateName {
        case TaskStateCatalog.noneName: symbol = " "
        case TaskStateCatalog.doneName: symbol = "x"
        default:
            guard let defined = appState.taskStates.definition(named: stateName)?.markdownSymbol, !defined.isEmpty else { return }
            symbol = defined
        }
        guard let newRaw = MarkdownToNoteHTML.settingTaskState(
            in: raw, at: index, symbol: symbol, states: appState.taskStates.states
        ) else { return }
        // Bump before assigning content so the WebView can skip reload in the same update cycle.
        self.checkboxOnlyContentRevision += 1
        self.contentString = newRaw
        self.rawContentString = newRaw
        self.serverContentHash = newRaw.hashValue
        saveNoteBodyChange(newRaw)
    }

    // MARK: - List Item Reorder

    /// Moves a list item (`ul`/`ol`/`todo-list`) among its siblings without entering the editor.
    /// `beforeIndex` is the document-wide interactive list-item index to insert before, or `nil` to append.
    func reorderListItem(fromIndex: Int, beforeIndex: Int?) {
        guard let raw = rawContentString ?? contentString else { return }
        guard let newRaw = HTMLTodoListReorder.movingListItem(
            in: raw,
            fromIndex: fromIndex,
            beforeIndex: beforeIndex
        ) else { return }

        self.rawContentString = newRaw
        self.serverContentHash = newRaw.hashValue

        if let display = contentString,
           let newDisplay = HTMLTodoListReorder.movingListItem(
               in: display,
               fromIndex: fromIndex,
               beforeIndex: beforeIndex
           ) {
            self.contentString = newDisplay
        }

        saveNoteBodyChange(newRaw)
    }

    /// Moves a collapsible `<details>` block among its parent’s sibling lines without entering the editor.
    /// `beforeChildIndex` is the index among those siblings to insert before, or `nil` to append.
    func reorderCollapsible(fromIndex: Int, beforeChildIndex: Int?) {
        guard let raw = rawContentString ?? contentString else { return }
        guard let newRaw = HTMLCollapsibleReorder.movingDetails(
            in: raw,
            fromIndex: fromIndex,
            beforeChildIndex: beforeChildIndex
        ) else { return }

        self.rawContentString = newRaw
        self.serverContentHash = newRaw.hashValue

        if let display = contentString,
           let newDisplay = HTMLCollapsibleReorder.movingDetails(
               in: display,
               fromIndex: fromIndex,
               beforeChildIndex: beforeChildIndex
           ) {
            self.contentString = newDisplay
        }

        saveNoteBodyChange(newRaw)
    }

    /// Persists expand/collapse of the `index`-th interactive `<details>` via the HTML `open` attribute.
    func setCollapsibleOpen(index: Int, open: Bool) {
        guard let raw = rawContentString ?? contentString else { return }
        guard let newRaw = HTMLCollapsibleReorder.settingOpen(in: raw, index: index, open: open) else { return }

        self.rawContentString = newRaw
        self.serverContentHash = newRaw.hashValue
        self.checkboxOnlyContentRevision += 1

        if let display = contentString,
           let newDisplay = HTMLCollapsibleReorder.settingOpen(in: display, index: index, open: open) {
            self.contentString = newDisplay
        } else if contentString != nil {
            self.contentString = newRaw
        }

        saveNoteBodyChange(newRaw)
    }

    /// Backward-compatible name for todo-only call sites.
    func reorderCheckbox(fromIndex: Int, beforeIndex: Int?) {
        reorderListItem(fromIndex: fromIndex, beforeIndex: beforeIndex)
    }

    /// - Parameter explicitMime: Overrides the note's MIME (the editors' saves fall back to JSON for canvas and spreadsheet).
    /// - Returns: Whether the body was written locally and queued for upload.
    @discardableResult
    private func saveNoteBodyChange(_ html: String, mime explicitMime: String? = nil) -> Bool {
        let data = Data(html.utf8)
        let mime = explicitMime ?? note?.mime ?? "text/html"
        guard let profileId = serverProfileId else { return false }

        var saved = false
        do {
            try storeEditedBody(data, mime: mime, profileId: profileId)
            self.content = data
            saved = true
            if note?.isProtected == true {
                appState.recordProtectedNoteActivity()
            }
        } catch {
            Log.api.error("Failed to save note body change locally: \(error)")
        }
        appState.backgroundSyncPendingChanges()
        return saved
    }

    // MARK: - Drafts

    private func checkForDraft() {
        // While editing, the editor holds the latest text; an older draft mustn't replace it (a load can
        // finish mid-edit, e.g. when a note made offline gets its server id after an autosave's sync).
        guard !isEditing else { return }
        guard let profileId = self.serverProfileId else { return }
        let nid = self.noteId
        let canonicalForDraft = self.rawContentString ?? self.contentString
        // A protected note's draft is encrypted and opens only while protected notes are unlocked.
        if let draft = try? self.persistence.loadDraft(noteId: nid, serverProfileId: profileId),
           let draftText = draft.readableContent {
            if draftText != canonicalForDraft {
                self.hasDraft = true
                self.editableContent = draftText
                self.draftMayLackEmbeddedContent = self.note?.type == .text
                    && Self.draftLacksEmbeddedContent(draft: draftText, saved: canonicalForDraft ?? "")
            } else {
                try? self.persistence.deleteDraft(noteId: nid, serverProfileId: profileId)
                self.hasDraft = false
            }
        }
    }

    func restoreDraft() {
        // A handwriting note keeps no drafts of its own; one left over would open its JSON as code.
        guard note?.isHandwriting != true else { return }
        isEditing = true
        startEditSession(fromDraft: true)
        startDraftAutoSave()
        editorDisplayContent = nil
        Task { [weak self] in
            await self?.prepareEditorDisplayContent()
        }
    }

    func discardDraft() {
        guard let profileId = self.serverProfileId else { return }
        try? self.persistence.deleteDraft(noteId: self.noteId, serverProfileId: profileId)
        self.hasDraft = false
        self.editableContent = self.richTextEditorSeedHTML
    }

    /// The jump a link left for this note, once.
    func consumePendingNoteJump() -> NoteJumpTarget? {
        guard let pending = appState.pendingNoteJump, pending.noteId == noteId, pending.target.attachmentId == nil else { return nil }
        appState.pendingNoteJump = nil
        return pending.target
    }

    /// The attachment a link asked to show over this note, once.
    func consumePendingAttachmentLink() -> String? {
        guard let pending = appState.pendingNoteJump, pending.noteId == noteId, let attachmentId = pending.target.attachmentId else { return nil }
        appState.pendingNoteJump = nil
        return attachmentId
    }

    /// Called from the rich text editor's JS bridge on every debounced keystroke.
    /// Updates a non-observable backing store to avoid SwiftUI re-evaluation.
    /// The editor emits decorated HTML (data URIs + `data-trinote-original-src` markers); we store the
    /// **undecorated** form so drafts and saves always reflect the canonical Trilium HTML.
    /// - Returns: Whether the body now differs from what was last saved (autosave should run).
    @discardableResult
    func receiveEditorUpdate(_ html: String) -> Bool {
        if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        let undecorated = Self.undecorateLinkedImagesFromEditor(in: html)
        if undecorated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        _pendingEditorHTML = undecorated
        latestEditorBody = undecorated
        if isEditing, !isEditorContentUp { isEditorContentUp = true }
        return noteEditedBody(undecorated)
    }

    /// Flushes any pending editor HTML into the observable `editableContent`.
    private func flushPendingEditorContent() {
        if let pending = _pendingEditorHTML {
            editableContent = pending
            _pendingEditorHTML = nil
        }
    }

    func startEditing() {
        // The server refuses changes to a note it keeps read-only; every way into the editor ends here.
        guard note?.isContentWritable != false else { return }
        // A type Trinote doesn't know (Trilium's `plugin`) is never opened in an editor: saving would replace it.
        guard note?.type != .unsupported else { return }
        // A handwriting note is written on in its own editor, which its reading view opens; its JSON is never code to
        // edit. The same buttons and gestures reach it as every other note's editor.
        if note?.isHandwriting == true {
            takeBodyChangedSinceShown()
            handwritingEditPending = true
            handwritingEditRequest += 1
            return
        }
        if hasDraft && draftMayLackEmbeddedContent {
            showDiscardDraft = true
            return
        }
        _pendingEditorHTML = nil
        if !hasDraft {
            takeBodyChangedSinceShown()
            editableContent = richTextEditorSeedHTML
            if let empty = emptyBodyForUnreadableContent(editableContent) {
                editableContent = empty
            }
        }
        startEditSession(fromDraft: hasDraft)
        // Reset the decorated copy so the editor view falls back to its loading state until
        // `prepareEditorDisplayContent` finishes. Without this, switching between notes could
        // briefly show another note's decorated HTML.
        editorDisplayContent = nil
        isEditing = true
        startDraftAutoSave()
        Task { [weak self] in
            await self?.prepareEditorDisplayContent()
        }
    }

    /// Decorates `editableContent` (canvas/mermaid/attachment imageLinks → inlined data URIs) and publishes the
    /// result to `editorDisplayContent` so the rich text editor can render it. Fetches happen via async helpers
    /// (Trilium API + MermaidRenderer); a generation token guards against late completions.
    func prepareEditorDisplayContent() async {
        _editorPrepGeneration &+= 1
        let generation = _editorPrepGeneration
        let source = editableContent
        let decorated = await decorateLinkedImagesForEditor(in: source)
        guard isEditing, generation == _editorPrepGeneration else { return }
        editorDisplayContent = decorated
    }

    /// A canvas, mind map or spreadsheet can hold content its editor can't open: none yet, or another type's
    /// after a type change. Editing then starts from an empty one. An untouched save is still skipped, so the old
    /// content is only replaced once something is drawn or typed (the type change warned about that).
    func emptyBodyForUnreadableContent(_ body: String) -> String? {
        switch note?.type {
        case .canvas:
            return NoteEditorSaving.isUsableCanvasJSON(body) ? nil : NoteType.emptyCanvasNoteJSON
        case .mindMap:
            return NoteEditorSaving.isUsableMindMapJSON(body) ? nil : NoteType.emptyMindMapJSON
        case .spreadsheet:
            // The spreadsheet editor opens any JSON object (a workbook, enveloped or not); only other text fails.
            let isObject = body.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } is [String: Any]
            return isObject ? nil : NoteType.emptySpreadsheetJSON
        default:
            return nil
        }
    }

    /// Canonical stored HTML for TipTap (placeholders), not the read-only `.trinote-include` expansion.
    private var richTextEditorSeedHTML: String {
        if let raw = rawContentString {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return raw }
        }
        return contentString ?? ""
    }

    /// Explicitly leaves the editor *without* keeping any draft of in-progress edits.
    /// Distinct from navigating back, which preserves drafts via `saveDraftLocally()`.
    /// Any in-memory edits are dropped, the on-disk draft (if any) is deleted, and the
    /// note's canonical HTML is restored as the editable content.
    func cancelEditing() {
        draftAutoSaveTask?.cancel()
        _pendingEditorHTML = nil
        if let profileId = self.serverProfileId {
            try? self.persistence.deleteDraft(noteId: self.noteId, serverProfileId: profileId)
        }
        restoreBodyFromBeforeEditingIfAutosaved()
        hasDraft = false
        editableContent = richTextEditorSeedHTML
        isEditing = false
        editorDisplayContent = nil
        _editorPrepGeneration &+= 1
        endEditSession()
    }

    /// Back without saving: the editor closes and the note shows as last saved. Whatever was typed stays as a
    /// draft, which the note's banner offers back.
    func closeEditorKeepingDraft(freshHTML: String? = nil) {
        guard isEditing else { return }
        if let freshHTML { receiveEditorUpdate(freshHTML) }
        draftAutoSaveTask?.cancel()
        saveDraftLocally()
        isEditing = false
        hasDraft = false
        editableContent = richTextEditorSeedHTML
        editorDisplayContent = nil
        _editorPrepGeneration &+= 1
        endEditSession()
        checkForDraft()
    }

    /// Cancel would put back the note from before editing because an autosave already saved part of the
    /// edit; the view asks first.
    var cancelEditingNeedsConfirmation: Bool {
        isEditing && hasAutosavedThisSession && editSessionOriginalBody != autosaveBaseline
    }

    /// Cancel after an autosave: saves the body the note had when editing began, queued like any edit.
    private func restoreBodyFromBeforeEditingIfAutosaved() {
        guard hasAutosavedThisSession,
              let original = editSessionOriginalBody, original != autosaveBaseline,
              let note, let profileId = serverProfileId, profileId == editSessionProfileId
        else { return }
        guard saveNoteBodyChange(original, mime: Self.editorBodyMime(for: note)) else { return }
        rawContentString = original
        // Autosave leaves `contentString` alone, but a cache reload during the edit (an offline note getting
        // its server id) may have replaced it.
        contentString = original
        serverContentHash = original.hashValue
        if note.type == .text {
            Task { [weak self] in
                await self?.refreshResolvedTextNoteDisplayAfterSave()
            }
        }
        Log.api.info("Restored note body from before editing: \(self.noteId)")
    }

    private func startDraftAutoSave() {
        draftAutoSaveTask?.cancel()
        draftAutoSaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(milliseconds: 5000)
                // Ends with the view model instead of ticking on forever.
                guard !Task.isCancelled, let self else { return }
                self.saveDraftLocally()
            }
        }
    }

    private func saveDraftLocally() {
        flushPendingEditorContent()
        // A server switch mid-edit mustn't file the draft under the new server.
        guard let profileId = editSessionProfileId ?? self.serverProfileId else { return }
        // Nothing has been typed: this is only the editor's copy of the saved note, and a draft of it would be
        // offered back later and could upload whatever the editor couldn't keep.
        if isEditing, !editSessionStartedFromDraft, bodyMatchesSavedNote(self.editableContent) || isUntouchedDrawing {
            try? self.persistence.deleteDraft(noteId: self.noteId, serverProfileId: profileId)
            return
        }
        try? self.persistence.saveDraft(noteId: self.noteId, content: self.editableContent, serverProfileId: profileId)
    }

    /// Whether `body` is the note as last saved: the editor's copy of it, or the stored body before any autosave.
    private func bodyMatchesSavedNote(_ body: String) -> Bool {
        body == autosaveBaseline || (!hasAutosavedThisSession && body == editSessionOriginalBody)
    }

    /// An open canvas, mind map or spreadsheet nobody has changed. `editableContent` can still differ from the note: an
    /// empty one opens as an empty drawing (`emptyBodyForUnreadableContent`).
    private var isUntouchedDrawing: Bool {
        isDrawingEditor && autosaveStatus == .idle
    }

    /// The note's editor holds a drawing or sheet in its own web view and writes it as JSON in its own way, so what it
    /// gives back differs from the stored body even when nothing was changed.
    var isDrawingEditor: Bool {
        switch note?.type {
        case .canvas?, .mindMap?, .spreadsheet?: true
        default: false
        }
    }

    /// Note, attachment and block ids in a text note's HTML: what an editor that drops unknown blocks would lose.
    nonisolated static func embeddedContentIDs(in html: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: #"data-(?:note-id|attachment-id|trilium-block-id)="([^"]+)""#)
        let range = NSRange(html.startIndex..., in: html)
        return Set(pattern.matches(in: html, range: range).compactMap { match in
            Range(match.range(at: 1), in: html).map { String(html[$0]) }
        })
    }

    nonisolated static func draftLacksEmbeddedContent(draft: String, saved: String) -> Bool {
        !embeddedContentIDs(in: saved).isSubset(of: embeddedContentIDs(in: draft))
    }

    /// Saves in-progress edits when leaving the screen or backgrounding the app.
    func persistEditingDraftIfNeeded() {
        guard isEditing else { return }
        saveDraftLocally()
    }

    // MARK: - Autosave

    /// Starts autosave's bookkeeping when editing begins.
    private func startEditSession(fromDraft: Bool) {
        let original = richTextEditorSeedHTML
        editSessionOriginalBody = original
        editSessionProfileId = serverProfileId
        editSessionStartedFromDraft = fromDraft
        autosaveBaseline = fromDraft ? nil : original
        resumedDraftBodies = fromDraft ? [editableContent] : []
        latestEditorBody = nil
        editSessionSavedBody = rawContentString.map { Data($0.utf8) } ?? content ?? Data(original.utf8)
        editSessionBodyDate = serverProfileId.flatMap {
            try? persistence.fetchCachedNote(id: noteId, serverProfileId: $0)
        }?.utcDateModified
        isEditorContentUp = note?.type != .text
        hasAutosavedThisSession = false
        autosaveStatus = fromDraft ? .edited : .idle
    }

    private func endEditSession() {
        redrawExcerptsAfterEditing()
        editSessionOriginalBody = nil
        editSessionProfileId = nil
        editSessionStartedFromDraft = false
        resumedDraftBodies = []
        autosaveBaseline = nil
        latestEditorBody = nil
        editSessionSavedBody = nil
        editSessionBodyDate = nil
        isEditorContentUp = false
        hasAutosavedThisSession = false
        autosaveStatus = .idle
    }

    /// The rich text editor's first serialization of the note. TipTap tidies the stored HTML, and some
    /// updates it makes by itself (include titles) fire change events without changing the body, so edits
    /// are compared with this rather than the stored HTML; otherwise an untouched note would be re-saved.
    func setAutosaveBaselineFromEditor(_ html: String) {
        guard isEditing else { return }
        isEditorContentUp = true
        guard !hasAutosavedThisSession else { return }
        let undecorated = Self.undecorateLinkedImagesFromEditor(in: html)
        guard !undecorated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if editSessionStartedFromDraft {
            resumedDraftBodies.insert(undecorated)
            return
        }
        autosaveBaseline = undecorated
        // A change event before this was compared with the stored HTML, which the editor tidies.
        if latestEditorBody == undecorated { markEditsSaved() }
    }

    /// Marks the session edited when `body` differs from what was last saved.
    /// - Returns: Whether it differs (autosave should run).
    @discardableResult
    func noteEditedBody(_ body: String) -> Bool {
        guard isEditing, body != autosaveBaseline else { return false }
        if autosaveStatus != .edited { autosaveStatus = .edited }
        return true
    }

    /// For the canvas, mind map and spreadsheet editors, which only say that something changed.
    func noteEditorChanged() {
        guard isEditing, autosaveStatus != .edited else { return }
        autosaveStatus = .edited
    }

    /// The body matches what's saved again (an edit undone, or a change event that changed nothing), so
    /// there's nothing left to save.
    private func markEditsSaved() {
        guard autosaveStatus == .edited else { return }
        autosaveStatus = hasAutosavedThisSession ? .saved : .idle
    }

    /// Saves the open editor's body the way Save does (device cache plus the upload queue) but keeps the
    /// editor open. Leaves `contentString`, `editorDisplayContent` and `isEditing` alone so neither the editor
    /// nor the hidden read-only view reloads; read mode picks the body up when the session ends.
    /// - Parameter userRequested: The user tapped Save, so a resumed draft goes up even if it's unchanged.
    /// - Returns: Whether anything was written. Nothing is while photos are still uploading, after a server
    ///   switch, when the body matches what was last saved, or for a resumed draft nobody has changed.
    @discardableResult
    func autosaveEditedBody(_ body: String, userRequested: Bool = false) -> Bool {
        guard isEditing, let note, mediaUploadStatus == nil,
              let profileId = serverProfileId, profileId == editSessionProfileId
        else { return false }
        guard body != autosaveBaseline else {
            markEditsSaved()
            return false
        }
        if !userRequested, resumedDraftBodies.contains(body) { return false }
        guard saveNoteBodyChange(body, mime: Self.editorBodyMime(for: note)) else { return false }
        rawContentString = body
        serverContentHash = body.hashValue
        editableContent = body
        if _pendingEditorHTML == body { _pendingEditorHTML = nil }
        autosaveBaseline = body
        resumedDraftBodies = []
        hasAutosavedThisSession = true
        try? persistence.deleteDraft(noteId: noteId, serverProfileId: profileId)
        hasDraft = false
        autosaveStatus = .saved
        Log.api.info("Autosaved note body (queued for sync): \(self.noteId)")
        return true
    }

    /// Whether the open session is a resumed draft no one has changed yet, so leaving needn't send it (Save
    /// still does) and it stays a draft. Canvas, mind map and spreadsheet bodies live in their web views.
    var resumedDraftIsUnchanged: Bool {
        guard isEditing, editSessionStartedFromDraft, !hasAutosavedThisSession else { return false }
        switch note?.type {
        case .text?, .code?, .markdown?, .mermaid?:
            return resumedDraftBodies.contains(latestEditorBody ?? editableContent)
        default:
            return false
        }
    }

    /// Autosave with HTML just read from the rich text editor (`nil` when that failed).
    @discardableResult
    func autosaveRichText(freshHTML html: String?, userRequested: Bool = false) -> Bool {
        if let html {
            let undecorated = Self.undecorateLinkedImagesFromEditor(in: html)
            if !undecorated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Reading the editor sent any pending `contentChanged` first, so this is the newest body.
                _pendingEditorHTML = undecorated
                latestEditorBody = undecorated
            }
        }
        guard let body = latestEditorBody ?? (editSessionStartedFromDraft ? editableContent : nil) else { return false }
        return autosaveEditedBody(body, userRequested: userRequested)
    }

    @discardableResult
    func autosaveCanvas(json: String) -> Bool {
        guard NoteEditorSaving.isUsableCanvasJSON(json) else { return false }
        return autosaveEditedBody(json)
    }

    @discardableResult
    func autosaveMindMap(json: String) -> Bool {
        guard NoteEditorSaving.isUsableMindMapJSON(json) else { return false }
        return autosaveEditedBody(json)
    }

    @discardableResult
    func autosaveSpreadsheet(json: String) -> Bool {
        guard NoteEditorSaving.isUsableSpreadsheetJSON(json) else { return false }
        let body = SpreadsheetWorkbookImageURLs.undecorateFromEditor(json.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty else { return false }
        return autosaveEditedBody(body)
    }

    /// Synchronous autosave from what the view model already holds, for when the editor may be going away.
    /// Text uses the editor's last `contentChanged`; code, Markdown and Mermaid edit `editableContent`
    /// directly. Canvas, mind map and spreadsheet content lives only in their web views.
    /// - Parameter userRequested: As for `autosaveEditedBody`.
    func autosaveLatestKnownContent(userRequested: Bool = false) {
        guard isEditing, let note else { return }
        switch note.type {
        case .text:
            if let body = latestEditorBody ?? (editSessionStartedFromDraft ? editableContent : nil) {
                autosaveEditedBody(body, userRequested: userRequested)
            }
        case .code, .markdown, .mermaid:
            autosaveEditedBody(editableContent, userRequested: userRequested)
        default:
            break
        }
    }

    /// Whether `body` is what's already saved (unchanged since editing began or since the last autosave), so a
    /// closing Save, or Back with Back Button Saves, needn't queue it again.
    private func isAlreadySaved(_ body: String) -> Bool {
        body == autosaveBaseline
    }

    /// The MIME the editors' saves store a body with.
    private static func editorBodyMime(for note: NoteItem) -> String {
        switch note.type {
        case .canvas, .spreadsheet:
            return note.mime.isEmpty ? "application/json" : note.mime
        default:
            return note.mime
        }
    }

    // MARK: - What an edit began from

    /// Keeps an edited body on the device and queues it for upload, with the version of the note it was written on. When
    /// the server has another version by the time it goes up, the upload makes a copy instead of replacing that one.
    /// - Parameter writtenOn: The stored body the edit began from; the open edit session knows its own.
    private func storeEditedBody(
        _ data: Data,
        mime: String,
        profileId: String,
        attachments: [NoteDataAttachmentRow] = [],
        writtenOn: Data? = nil
    ) throws {
        let origin = editOrigin(writtenOn: isEditing ? editSessionSavedBody : writtenOn, profileId: profileId)
        cacheNoteContentIfAllowed(noteId, content: data, profileId: profileId, utcDateModified: origin.date)
        try persistence.upsertPendingNoteBodyUpload(
            noteId: noteId,
            body: data,
            mime: mime,
            serverProfileId: profileId,
            baseUtcDateModified: origin.date,
            baseBlobId: origin.blobId,
            attachments: attachments
        )
        if isEditing { editSessionSavedBody = data }
    }

    /// The version an edit was written on: its blob, so a rename meanwhile isn't taken for a conflict; and its date, only
    /// when the device's copy is another version by now (a sync stored what another device saved while the editor was
    /// open). The queue goes by the date of the device's copy otherwise, and the upload would replace that version
    /// without a word.
    private func editOrigin(writtenOn mine: Data?, profileId: String) -> (date: String?, blobId: String?) {
        // An edit still waiting to upload keeps the origin it was queued with.
        guard !persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId),
              let cached = deviceCopy(profileId: profileId), let body = cached.readableContent
        else { return (nil, nil) }
        if let mine, mine != body, !isEditing || cached.utcDateModified != editSessionBodyDate,
           !TriliumBodyTidying.isTidied(body, of: mine) {
            let date = isEditing ? editSessionBodyDate : nil
            return (date ?? Self.unknownVersionDate, cached.isProtected ? nil : TriliumBlobId.of(mine))
        }
        return (nil, cached.isProtected ? nil : TriliumBlobId.of(body))
    }

    /// Stands for a version whose date isn't known: older than any the server gives, so the upload looks closer.
    private static let unknownVersionDate = "1970-01-01 00:00:00.000Z"

    /// The note as this device keeps it; nil when it isn't kept here.
    private func deviceCopy(profileId: String) -> CachedNote? {
        guard !cacheExclusion.isNoteExcludedFromCache(
            noteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId),
            serverProfileId: profileId
        ) else { return nil }
        return try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId)
    }

    /// The note's body on this device when it isn't `known`: a sync stored another device's version, or a widget or
    /// Shortcut changed the note here.
    private func deviceBody(otherThan known: Data, profileId: String) -> Data? {
        guard let cached = deviceCopy(profileId: profileId), !cached.isProtected || appState.protectedSessionActive,
              // An edit still waiting to upload is what the note says here, whatever the cache holds meanwhile.
              let body = persistence.readablePendingNoteBody(noteId: noteId, serverProfileId: profileId)
                  ?? cached.readableContent,
              body != known
        else { return nil }
        return body
    }

    /// The note may have changed on this device since the reading view drew it; an edit begins from what it says now.
    private func takeBodyChangedSinceShown() {
        guard let shown = rawContentString, let profileId = serverProfileId,
              let body = deviceBody(otherThan: Data(shown.utf8), profileId: profileId),
              let text = String(data: body, encoding: .utf8)
        else { return }
        showBody(text, data: body)
    }

    private func showBody(_ text: String, data: Data) {
        content = data
        rawContentString = text
        contentString = text
        serverContentHash = text.hashValue
        guard note?.type == .text else { return }
        Task { [weak self] in
            await self?.refreshResolvedTextNoteDisplayAfterSave()
        }
    }

    private func bodyChangedOutsideEditor() -> Data? {
        guard isEditing, let mine = editSessionSavedBody,
              let profileId = serverProfileId, profileId == editSessionProfileId else { return nil }
        return deviceBody(otherThan: mine, profileId: profileId)
    }

    /// Nothing typed here would be lost by showing another version.
    private var editorHoldsNothingUnsaved: Bool {
        isEditing && !isSaving && mediaUploadStatus == nil && autosaveStatus != .edited
            && (!editSessionStartedFromDraft || hasAutosavedThisSession)
    }

    /// The device has another version of the note than the open editor, which holds nothing unsaved: the editor can
    /// start again from it (`takeOutsideChangeIntoEditor`).
    var hasOutsideChangeForEditor: Bool {
        editorHoldsNothingUnsaved && bodyChangedOutsideEditor() != nil
    }

    /// Starts the open editor again from the version of the note this device has by now. Does nothing once something is
    /// typed: that edit is saved against the version it began from, and the server's stays (see `editOrigin`).
    func takeOutsideChangeIntoEditor() async {
        guard hasOutsideChangeForEditor, let changed = bodyChangedOutsideEditor(),
              let text = String(data: changed, encoding: .utf8) else { return }
        let body = emptyBodyForUnreadableContent(text) ?? text
        let display = note?.type == .text ? await decorateLinkedImagesForEditor(in: body) : nil
        guard editorHoldsNothingUnsaved, bodyChangedOutsideEditor() == changed else { return }
        showBody(text, data: changed)
        editableContent = body
        _pendingEditorHTML = nil
        // Drops a preparation of the version before, if one is still under way.
        _editorPrepGeneration &+= 1
        let contentWasUp = isEditorContentUp
        startEditSession(fromDraft: false)
        isEditorContentUp = contentWasUp
        editorDisplayContent = display
        editorIdentity.revision &+= 1
        Log.api.info("The open editor took over a newer version of the note: \(self.noteId)")
    }

    /// The note's body is at hand, or known to be empty, so an editor opened now begins from the real one. A note
    /// whose body couldn't be loaded must not open as an empty one: saving it would replace the note.
    var isBodyKnown: Bool {
        if rawContentString != nil || contentString != nil { return true }
        guard let note, !note.isProtected else { return false }
        if noteId.isOfflineLocalNoteId { return true }
        guard let profileId = serverProfileId,
              let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId) else { return false }
        return TriliumNoteBodyPolicy.isBodyConfirmedEmpty(
            serverBlobId: serverBlobId ?? cached.blobId,
            cachedContent: cached.readableContent,
            contentFetchedAt: cached.contentFetchedAt
        )
    }

    /// The note's body is one its editor opens, or empty. Another type's content after a type change isn't: the reading
    /// view says so first, as editing starts a new drawing.
    var isBodyForEditor: Bool {
        let body = rawContentString ?? contentString ?? ""
        return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || emptyBodyForUnreadableContent(body) == nil
    }

    /// The waiting draft was written on the version of the note this device has: not older than its body, and nothing
    /// embedded is missing from it. Only such a draft is taken up again without asking.
    var draftFollowsSavedNote: Bool {
        guard hasDraft, !draftMayLackEmbeddedContent, let profileId = serverProfileId,
              let draft = try? persistence.loadDraft(noteId: noteId, serverProfileId: profileId) else { return false }
        let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId)
        return cached?.contentFetchedAt.map { draft.savedAt >= $0 } ?? true
    }

    // MARK: - Saving

    private func showTransientEditorMessage(_ message: String) {
        transientEditorMessage = message
        transientEditorMessageTask?.cancel()
        transientEditorMessageTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            transientEditorMessage = nil
        }
    }

    /// Persists edited HTML locally and queues a background upload to the server.
    /// This is the primary save path for both online and offline scenarios (optimistic save).
    private func saveNoteBodyLocally(note: NoteItem) {
        let nid = noteId
        let data = Data(editableContent.utf8)
        guard let profileId = serverProfileId else { return }
        isSaving = true
        saveError = nil
        showSaveError = false
        defer { isSaving = false }
        do {
            let alreadySaved = isAlreadySaved(editableContent)
            if !alreadySaved {
                try storeEditedBody(data, mime: note.mime, profileId: profileId)
            }
            // An untouched save keeps the stored body: the editor's copy is only its own tidied version.
            // After an autosave the body is the edited one, which read mode still has to pick up.
            if !alreadySaved || hasAutosavedThisSession {
                content = data
                contentString = editableContent
                rawContentString = editableContent
                serverContentHash = editableContent.hashValue
            }
            try? persistence.deleteDraft(noteId: nid, serverProfileId: profileId)
            isEditing = false
            hasDraft = false
            draftAutoSaveTask?.cancel()
            endEditSession()
            if note.type == .text {
                Task { [weak self] in
                    await self?.refreshResolvedTextNoteDisplayAfterSave()
                }
            }
            Log.api.info("Saved note body locally (queued for sync): \(nid)")
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            saveDraftLocally()
        }
    }

    /// The canvas as last saved here, for reading view (see `SavedCanvasPreview`).
    private(set) var savedCanvasPreview: SavedCanvasPreview?

    /// Saves canvas content (Excalidraw JSON body + SVG preview attachment).
    func saveCanvasContent(json: String, svg: String) {
        guard let note else {
            saveError = String(localized: "Could not load this note.", comment: "Save without cached note")
            showSaveError = true
            return
        }
        // The bridge answers `{}` before the canvas has loaded; saving it would erase the drawing.
        guard NoteEditorSaving.isUsableCanvasJSON(json) else { return }
        let nid = noteId
        let data = Data(json.utf8)
        guard let profileId = serverProfileId else { return }
        isSaving = true
        saveError = nil
        showSaveError = false

        do {
            if !isAlreadySaved(json) {
                try storeEditedBody(data, mime: note.mime.isEmpty ? "application/json" : note.mime, profileId: profileId)
            }
            content = data
            contentString = json
            rawContentString = json
            serverContentHash = json.hashValue
            savedCanvasPreview = SavedCanvasPreview(
                json: json,
                svg: svg.isEmpty ? nil : Data(svg.utf8),
                generation: (savedCanvasPreview?.generation ?? 0) + 1
            )
            try? persistence.deleteDraft(noteId: nid, serverProfileId: profileId)
            isEditing = false
            hasDraft = false
            draftAutoSaveTask?.cancel()
            endEditSession()
            Log.api.info("Saved canvas body locally (queued for sync): \(nid)")
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            isSaving = false
            return
        }

        isSaving = false
        appState.backgroundSyncPendingChanges()

        // Upload SVG attachment in the background (best-effort, non-blocking)
        if !svg.isEmpty {
            Task { [weak self] in
                await self?.uploadCanvasSVGAttachment(svg: svg)
            }
        }
    }

    /// Saves a handwriting note after writing on it: the JSON and the picture Trilium keeps of the note (which other
    /// notes and Trilium's own lists show), queued together like every other note body, so they upload now or once
    /// the server answers, in one save as Trilium's own editor sends them. A picture sent on its own could reach the
    /// server while the body still waited, which left Trilium a picture of strokes on a blank note (issue #48).
    func saveHandwritingContent(json: String, thumbnailSVG: String) {
        guard let note, note.isHandwriting, let profileId = serverProfileId else { return }
        let nid = noteId
        let data = Data(json.utf8)
        do {
            try storeEditedBody(
                data, mime: note.mime, profileId: profileId,
                attachments: thumbnailSVG.isEmpty ? [] : [.handwritingPicture(svg: thumbnailSVG)],
                writtenOn: rawContentString.map { Data($0.utf8) }
            )
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            return
        }
        content = data
        contentString = json
        rawContentString = json
        serverContentHash = json.hashValue
        Log.api.info("Saved handwriting body locally (queued for sync): \(nid)")
        appState.backgroundSyncPendingChanges()
    }

    /// Saves spreadsheet content (Univer Sheets workbook JSON, wrapped in Trilium's
    /// `{ version, workbook }` envelope by the JS bridge). No sidecar attachment — Trilium
    /// renders the preview from the JSON itself.
    func saveSpreadsheetContent(json: String) {
        guard let note else {
            saveError = String(localized: "Could not load this note.", comment: "Save without cached note")
            showSaveError = true
            return
        }
        let trimmed = SpreadsheetWorkbookImageURLs.undecorateFromEditor(
            json.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !trimmed.isEmpty, NoteEditorSaving.isUsableSpreadsheetJSON(json) else {
            // Bridge returned nothing — likely Univer hadn't booted. Don't blow away the cached note.
            saveError = String(localized: "Spreadsheet editor wasn't ready. Try again.", comment: "Spreadsheet save with empty payload")
            showSaveError = true
            return
        }
        let nid = noteId
        let data = Data(trimmed.utf8)
        guard let profileId = serverProfileId else { return }
        isSaving = true
        saveError = nil
        showSaveError = false

        do {
            if !isAlreadySaved(trimmed) {
                try storeEditedBody(data, mime: note.mime.isEmpty ? "application/json" : note.mime, profileId: profileId)
            }
            content = data
            contentString = trimmed
            rawContentString = trimmed
            serverContentHash = trimmed.hashValue
            try? persistence.deleteDraft(noteId: nid, serverProfileId: profileId)
            isEditing = false
            hasDraft = false
            draftAutoSaveTask?.cancel()
            endEditSession()
            Log.api.info("Saved spreadsheet body locally (queued for sync): \(nid)")
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            isSaving = false
            return
        }

        isSaving = false
        appState.backgroundSyncPendingChanges()
    }

    // MARK: - Spreadsheet export

    enum SpreadsheetExportError: LocalizedError {
        case changesNotUploaded

        var errorDescription: String? {
            String(
                localized: "Your latest changes haven't reached the server yet, so the export would miss them. Try again once they've synced.",
                comment: "Export while a save is still queued"
            )
        }
    }

    /// "Export to Excel (.xlsx)" (Trilium 0.106+). The server renders the note's stored workbook, so a save still
    /// queued on the phone goes up first, as Trilium's web app saves before it exports. Returns the file, named after
    /// the note, in a temporary folder for the share sheet.
    func exportSpreadsheetToXlsx() async throws -> URL {
        guard let client, isOnline else { throw APIError.networkUnavailable }
        guard let profileId = serverProfileId else { throw APIError.noToken }
        if noteId.isOfflineLocalNoteId || persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
            await appState.flushPendingLocalChangesIfPossible()
        }
        let serverNoteId = appState.serverNoteId(for: noteId)
        if serverNoteId.isOfflineLocalNoteId
            || persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId)
            || persistence.hasPendingNoteBodyUpload(noteId: serverNoteId, serverProfileId: profileId) {
            throw SpreadsheetExportError.changesNotUploaded
        }
        let data = try await client.exportSpreadsheetXlsx(noteId: serverNoteId)
        return try Self.writeXlsxExport(data, title: note?.title ?? "")
    }

    /// The note's title as a file name: no path or reserved characters, no leading dot, and not too long.
    nonisolated static func xlsxExportFileName(forTitle title: String) -> String {
        ExportFolder.fileName(
            forTitle: title,
            fileExtension: "xlsx",
            untitled: String(localized: "Spreadsheet", comment: "File name of an exported spreadsheet without a title")
        )
    }

    private static func writeXlsxExport(_ data: Data, title: String) throws -> URL {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent("SpreadsheetExports", isDirectory: true)
        // The previous export's share sheet is done with its file.
        try? fileManager.removeItem(at: folder)
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(xlsxExportFileName(forTitle: title))
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Uploads or updates the `canvas-export.svg` attachment for the current canvas note.
    private func uploadCanvasSVGAttachment(svg: String) async {
        await uploadNotePictureSVG(svg, title: TriliumNotePicture.canvasTitle)
    }

    /// Uploads or replaces the SVG picture Trilium keeps of the note under `title` (`canvas-export.svg`; a handwriting
    /// note's picture goes up with its body instead).
    private func uploadNotePictureSVG(_ svg: String, title: String) async {
        guard let client else { return }
        let nid = noteId
        let svgData = Data(svg.utf8)

        let existingAttachment = attachments.first { $0.title == title && $0.mime == "image/svg+xml" }

        do {
            if let existing = existingAttachment {
                try await client.uploadAttachmentContent(existing.attachmentId, data: svgData, contentType: "image/svg+xml")
            } else {
                // The server stores `content` as sent, so the SVG goes as text (not base64).
                let request = CreateAttachmentRequest(
                    ownerId: nid,
                    role: "image",
                    mime: "image/svg+xml",
                    title: title,
                    content: String(decoding: svgData, as: UTF8.self),
                    position: 0
                )
                _ = try await client.createAttachment(request)
            }
            await loadAttachments()
            Log.api.info("\(title) uploaded for note: \(nid)")
        } catch {
            Log.api.error("Failed to upload \(title): \(error)")
        }
    }

    /// Unlocks protected notes with the document password: through the server when it answers, and on the phone (so
    /// the protected notes stored here open offline too).
    func unlockProtectedNote(documentPassword: String) async {
        guard let note, note.isProtected else { return }
        isUnlockingProtected = true
        protectedUnlockError = nil
        defer { isUnlockingProtected = false }
        do {
            try await appState.unlockProtectedNotes(password: documentPassword)
            needsProtectedSession = false
            await loadContent()
            if let client, isOnline, let profileId = serverProfileId {
                await appState.syncManager.prefetchProtectedNoteBodies(client: client, profileId: profileId)
            }
        } catch let failure as AppState.ProtectedUnlockFailure {
            protectedUnlockError = failure.errorDescription
        } catch {
            protectedUnlockError = APIError.from(error).localizedDescription
        }
    }

    /// - Parameter freshHTML: When provided (e.g. from a JS `getContent()` call), this value
    ///   is used directly instead of the debounce-cached `_pendingEditorHTML`. This ensures
    ///   non-ProseMirror state like table captions is always included in the save.
    func saveContent(freshHTML: String? = nil) {
        // Saving now would store the body without the photos still being uploaded, leaving their
        // attachments orphaned. The status banner is already explaining the wait.
        if mediaUploadStatus != nil { return }
        if let html = freshHTML {
            let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                let pendingOK = !(_pendingEditorHTML ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let seedOK = !editableContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if pendingOK, let p = _pendingEditorHTML {
                    editableContent = p
                } else if seedOK {
                    // Keep canonical `editableContent` — JS returned empty but we never got a debounced update.
                } else {
                    editableContent = Self.undecorateLinkedImagesFromEditor(in: html)
                }
                _pendingEditorHTML = nil
            } else {
                // `freshHTML` comes straight from the editor and may still carry decoration markers
                // (data URIs + `data-trinote-original-src`). Undecorate before storing/saving so the
                // canonical Trilium HTML — with its server-relative `api/images/...` references — is preserved.
                editableContent = Self.undecorateLinkedImagesFromEditor(in: html)
                _pendingEditorHTML = nil
            }
        } else {
            flushPendingEditorContent()
        }
        guard let note else {
            self.saveError = String(localized: "Could not load this note.", comment: "Save without cached note")
            self.showSaveError = true
            self.saveDraftLocally()
            return
        }

        saveNoteBodyLocally(note: note)
        appState.backgroundSyncPendingChanges()
        // Editing has ended; clear any decorated copy so re-entering edit mode rebuilds it from
        // the just-saved canonical content.
        editorDisplayContent = nil
        _editorPrepGeneration &+= 1
    }

    func renameNote() async {
        let nid = self.noteId
        let trimmed = self.editedTitle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        self.isSaving = true
        defer { self.isSaving = false }

        if let client, isOnline {
            do {
                let updated = try await client.updateNote(nid, request: UpdateNoteRequest(title: trimmed, type: nil, mime: nil))
                self.note = NoteItem(from: updated)
                noteMetadataGeneration &+= 1
                self.editingTitle = false
                if updated.isProtected {
                    appState.recordProtectedNoteActivity()
                }
                if let profileId = serverProfileId {
                    persistNoteResponse(updated, profileId: profileId)
                    try? persistence.commitBatch()
                }
                NotificationCenter.default.post(
                    name: .trinoteTreeShouldRefresh,
                    object: nil,
                    userInfo: ["noteId": nid]
                )
                return
            } catch {
                self.saveError = APIError.from(error).localizedDescription
                self.showSaveError = true
                return
            }
        }

        guard let profileId = serverProfileId else { return }
        if let cached = try? persistence.fetchCachedNote(id: nid, serverProfileId: profileId) {
            cached.setReadableTitle(trimmed)
            try? persistence.commitBatch()
        }
        if var n = self.note {
            n.title = trimmed
            self.note = n
        }
        self.editingTitle = false
        try? persistence.upsertPendingNotePatch(noteId: nid, title: trimmed, serverProfileId: profileId)
        appState.backgroundSyncPendingChanges()
        NotificationCenter.default.post(
            name: .trinoteTreeShouldRefresh,
            object: nil,
            userInfo: ["noteId": nid]
        )
    }

    /// Own, template, or inherited `#iconClass` for display.
    func effectiveIconClass(for note: NoteItem) -> String? {
        if let resolved = NoteIconClassResolver.effectiveIconClass(
            noteId: note.noteId,
            ownIconClass: note.iconClass,
            templateRelationValue: note.templateRelationValue,
            parentNoteProvider: { [self] parentId in
                guard let profileId = serverProfileId else { return nil }
                return persistence.parentNoteContextForIconWalk(noteId: parentId, serverProfileId: profileId)
            },
            templateIconClassProvider: { [self] target in
                guard let profileId = serverProfileId else {
                    return TriliumBuiltinTemplateIcons.iconClass(for: target)
                }
                return persistence.cachedTemplateIconClass(templateTarget: target, serverProfileId: profileId)
            }
        ) {
            return resolved
        }
        guard let profileId = serverProfileId else { return note.resolvedIconClass }
        return persistence.cachedEffectiveNoteIconClass(noteId: note.noteId, serverProfileId: profileId)
            ?? note.resolvedIconClass
    }

    /// Sets or clears the Trilium `#color` label on this note.
    @discardableResult
    func setNoteColor(_ colorLabel: String?) async -> Bool {
        let nid = noteId
        guard let current = note else { return false }

        let normalized = TriliumNoteColorMapper.canonicalColorLabel(from: colorLabel)

        isSaving = true
        defer { isSaving = false }

        if let client, isOnline {
            do {
                if let existing = current.attributes.first(where: {
                    $0.type == .label && $0.name.caseInsensitiveCompare("color") == .orderedSame
                }) {
                    try await client.deleteAttribute(noteId: nid, attributeId: existing.attributeId)
                }
                if let normalized {
                    try await client.createAttribute(CreateAttributeRequest(
                        noteId: nid,
                        type: "label",
                        name: "color",
                        value: normalized,
                        isInheritable: nil,
                        position: nil
                    ))
                }
                let updated = try await client.getNote(nid)
                self.note = NoteItem(from: updated)
                noteMetadataGeneration &+= 1
                if let profileId = serverProfileId {
                    persistNoteResponse(updated, profileId: profileId)
                    try? persistence.commitBatch()
                }
                NotificationCenter.default.post(
                    name: .trinoteTreeShouldRefresh,
                    object: nil,
                    userInfo: ["noteId": nid]
                )
                return true
            } catch {
                saveError = APIError.from(error).localizedDescription
                showSaveError = true
                return false
            }
        }

        guard let profileId = serverProfileId else { return false }
        do {
            try persistence.setCachedColorLabel(normalized, noteId: nid, serverProfileId: profileId)
            self.note = current.replacingColorLabel(normalized)
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": nid]
            )
            return true
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            return false
        }
    }

    /// Sets or clears the Trilium `#iconClass` label on this note.
    @discardableResult
    func setNoteIconClass(_ iconClass: String?) async -> Bool {
        let nid = noteId
        guard let current = note else { return false }

        let trimmed = iconClass?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = {
            guard let trimmed, !trimmed.isEmpty, trimmed != "bx bx-empty" else { return nil }
            return IconClassResolver.usableIconClass(from: trimmed) ?? trimmed
        }()

        isSaving = true
        defer { isSaving = false }

        if let client, isOnline {
            do {
                if let existing = current.attributes.first(where: { $0.type == .label && $0.name == "iconClass" }) {
                    try await client.deleteAttribute(noteId: nid, attributeId: existing.attributeId)
                }
                if let normalized {
                    try await client.createAttribute(CreateAttributeRequest(
                        noteId: nid,
                        type: "label",
                        name: "iconClass",
                        value: normalized,
                        isInheritable: nil,
                        position: nil
                    ))
                }
                let updated = try await client.getNote(nid)
                self.note = NoteItem(from: updated)
                noteMetadataGeneration &+= 1
                if let profileId = serverProfileId {
                    persistNoteResponse(updated, profileId: profileId)
                    try? persistence.commitBatch()
                }
                NotificationCenter.default.post(
                    name: .trinoteTreeShouldRefresh,
                    object: nil,
                    userInfo: ["noteId": nid]
                )
                return true
            } catch {
                saveError = APIError.from(error).localizedDescription
                showSaveError = true
                return false
            }
        }

        guard let profileId = serverProfileId else { return false }
        do {
            try persistence.setCachedIconClass(normalized, noteId: nid, serverProfileId: profileId)
            self.note = current.replacingIconClass(normalized)
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": nid]
            )
            return true
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            return false
        }
    }

    /// Updates a code note’s MIME (language). Keeps `type` as `code` (Trilium’s model for Markdown too).
    func updateCodeNoteMime(_ mime: String) async {
        let nid = self.noteId
        let trimmed = mime.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let note, note.type == .code || note.type == .markdown else { return }
        guard note.mime != trimmed else { return }

        self.isSaving = true
        defer { self.isSaving = false }

        if let client, isOnline {
            do {
                let updated = try await client.updateNote(
                    nid,
                    request: UpdateNoteRequest(title: nil, type: "code", mime: trimmed)
                )
                self.note = NoteItem(from: updated)
                noteMetadataGeneration &+= 1
                if let profileId = serverProfileId {
                    persistNoteResponse(updated, profileId: profileId)
                    try? persistence.commitBatch()
                }
                return
            } catch {
                self.saveError = APIError.from(error).localizedDescription
                self.showSaveError = true
                return
            }
        }

        guard let profileId = serverProfileId else { return }
        if let cached = try? persistence.fetchCachedNote(id: nid, serverProfileId: profileId) {
            cached.mime = trimmed
            try? persistence.commitBatch()
        }
        if var n = self.note {
            n.mime = trimmed
            self.note = n
        }
        let title = self.note?.title
            ?? (try? persistence.fetchCachedNote(id: nid, serverProfileId: profileId)?.readableTitle)
            ?? ""
        try? persistence.upsertPendingNotePatch(
            noteId: nid,
            title: title,
            mime: trimmed,
            serverProfileId: profileId
        )
        appState.backgroundSyncPendingChanges()
    }

    // MARK: - Type and attribute changes (online)

    /// After the server changed this note's type or attributes: shows and caches what the note has now, drops
    /// cached attributes it no longer has, and tells the tree. The body is read again when the type or mime changed
    /// or a template was added (Trilium gives an empty note its template's type and content), so the new view gets
    /// the body in its own format.
    func applyServerNoteUpdate(_ response: NoteResponse, profileId: String) async {
        guard response.noteId == noteId else { return }
        let previous = note
        let updated = NoteItem(from: response)
        note = updated
        noteMetadataGeneration &+= 1
        persistNoteResponse(response, profileId: profileId)
        try? persistence.pruneCachedAttributes(
            noteId: response.noteId,
            keeping: Set(response.attributes.map(\.attributeId)),
            serverProfileId: profileId
        )
        let typeChanged = previous.map {
            $0.type != updated.type || $0.serverTypeName != updated.serverTypeName || $0.mime != updated.mime
        } ?? true
        if typeChanged {
            try? persistence.updateStoredNoteType(noteId: response.noteId, noteType: response.type, serverProfileId: profileId)
        }
        try? persistence.commitBatch()

        func signature(_ attribute: AttributeItem) -> String {
            "\(attribute.type.rawValue)|\(attribute.name)|\(attribute.value)|\(attribute.isInheritable)"
        }
        let before = Set((previous?.attributes ?? []).map(signature))
        let changed = updated.attributes.filter { !before.contains(signature($0)) }
            + (previous?.attributes ?? []).filter { attribute in !updated.attributes.contains { signature($0) == signature(attribute) } }
        let templateChanged = changed.contains { $0.type == .relation && ($0.name == "template" || $0.name == "inherit") }
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": response.noteId])
        // Children show what they inherit (icons, colours, sorting), and a template can add children.
        if templateChanged || changed.contains(where: \.isInheritable) || previous?.childNoteIds != updated.childNoteIds {
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        }
        if typeChanged || templateChanged {
            await refresh(force: true)
        }
    }

    // MARK: AI chat (online)

    /// The chat of a `llmChat` note, made when its body first shows and kept while the screen rebuilds its body.
    private(set) var chatSession: LlmChatSession?

    /// The note's chat session, made from `content` the first time; later a body changed elsewhere is handed to the
    /// session, which takes it while nothing streams.
    func chatSession(for content: LlmChatContent, defaultEnableNoteTools: Bool) -> LlmChatSession {
        if let chatSession {
            chatSession.reload(content: content)
            return chatSession
        }
        let session = LlmChatSession(
            noteId: noteId,
            content: content,
            defaultEnableNoteTools: defaultEnableNoteTools,
            client: { [weak self] in self?.client },
            aiConfig: { [weak self] in self?.appState.aiConfig },
            onContentSaved: { [weak self] json in self?.applyChatContentSaved(json) },
            onFirstTurnCompleted: { [weak self] in await self?.refreshNoteAfterChatTurn() }
        )
        chatSession = session
        return session
    }

    /// The chat about this note in the AI chat sheet (text and code notes). Kept while the note is open, so closing
    /// and reopening the sheet carries on the same conversation.
    @ObservationIgnored private var noteAIChatStorage: LlmChatSession?
    /// The sheet's chat was kept (moved out of Trilium's hidden history folder).
    var noteAIChatIsKept = false

    /// Trilium's note tools that change notes (`mutates: true` in `packages/trilium-core/src/services/llm/tools`).
    static let noteChangingAITools: Set<String> = [
        "set_note_content", "append_to_note", "edit_note_content", "create_note", "rename_note", "delete_note",
        "set_attribute", "delete_attribute", "move_note", "clone_note"
    ]

    /// The sheet's chat: about this note (`contextNoteId`), note tools on so the model can edit it, the chat note
    /// made on the first message. After a turn in which the model changed a note, this note is read again.
    func noteAIChat() -> LlmChatSession {
        if let noteAIChatStorage { return noteAIChatStorage }
        let session = LlmChatSession(
            noteId: nil,
            content: LlmChatContent(),
            defaultEnableNoteTools: true,
            client: { [weak self] in self?.client },
            aiConfig: { [weak self] in self?.appState.aiConfig },
            onContentSaved: { _ in },
            onFirstTurnCompleted: {},
            createChatNote: { [weak self] in
                guard let client = self?.client else { throw APIError.noToken }
                return try await client.createLlmChat().noteId
            },
            onTurnFinished: { [weak self] toolCalls in
                await self?.noteAIChatTurnFinished(toolCalls)
            }
        )
        session.contextNoteId = noteId
        noteAIChatStorage = session
        return session
    }

    /// "New Chat" in the sheet: the next message starts a new chat note.
    func startNewNoteAIChat() {
        guard noteAIChatStorage?.isStreaming != true else { return }
        noteAIChatStorage = nil
        noteAIChatIsKept = false
    }

    private func noteAIChatTurnFinished(_ toolCalls: [ToolCall]) async {
        let changed = toolCalls.contains { Self.noteChangingAITools.contains($0.toolName) && $0.isError != true }
        guard changed else { return }
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        await refresh(force: true)
    }

    /// After the first answered turn the server may have named the chat (`chat_title.ts`): show the new title.
    private func refreshNoteAfterChatTurn() async {
        guard let client, let profileId = serverProfileId, let response = try? await client.getNote(noteId) else { return }
        await applyServerNoteUpdate(response, profileId: profileId)
    }

    /// "Keep Chat": moves a chat out of Trilium's hidden history folder into the notes (`#llmChatHome`, the
    /// workspace, or today's day note), as desktop's sidebar does. The note keeps its id.
    @discardableResult
    func keepChat() async -> Bool {
        guard let client, isOnline else { return false }
        do {
            let result = try await client.keepLlmChat(noteId: noteId)
            guard result.success else {
                saveError = result.message ?? String(localized: "Trilium didn't keep the chat.", comment: "Keep Chat: the server refused without a reason")
                showSaveError = true
                return false
            }
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
            if let profileId = serverProfileId, let response = try? await client.getNote(noteId) {
                await applyServerNoteUpdate(response, profileId: profileId)
            }
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    /// After the chat session wrote its transcript to the server: show and cache the JSON it wrote, so the note
    /// reads the same offline and nothing re-uploads it.
    func applyChatContentSaved(_ json: String) {
        let data = Data(json.utf8)
        content = data
        contentString = json
        rawContentString = json
        serverContentHash = json.hashValue
        if let profileId = serverProfileId {
            cacheNoteContentIfAllowed(noteId, content: data, profileId: profileId)
        }
    }

    // MARK: Promoted fields (online)

    /// Saves one promoted field, as desktop does (`PUT /api/notes/:id/attribute`): the note's own attribute holding
    /// the value is updated, or one is created when the field was empty.
    @discardableResult
    func savePromotedValue(_ cell: PromotedAttributeCell, value: String) async -> Bool {
        guard value != cell.value else { return true }
        let nid = noteId
        return await writePromotedAttributes { client in
            _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                noteId: nid,
                attributeId: cell.valueAttribute?.attributeId,
                type: cell.type.rawValue,
                name: cell.name,
                value: value
            ))
        }
    }

    /// Saves a field holding several values: each in place, then the spare attributes deleted (desktop's
    /// `setAttributeValues`).
    @discardableResult
    func savePromotedValues(_ cell: PromotedAttributeCell, values: [String]) async -> Bool {
        guard let note else { return false }
        let writes = PromotedAttributeCells.valueWrites(type: cell.type, name: cell.name, values: values, existing: note.attributes)
        guard !writes.updates.isEmpty || !writes.deletions.isEmpty else { return true }
        let nid = noteId
        return await writePromotedAttributes { client in
            for update in writes.updates {
                _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                    noteId: nid,
                    attributeId: update.attributeId,
                    type: cell.type.rawValue,
                    name: cell.name,
                    value: update.value
                ))
            }
            for attributeId in writes.deletions {
                try await client.deleteAttribute(noteId: nid, attributeId: attributeId)
            }
        }
    }

    /// Adds a choice to a select field's definition, on whichever note owns it (often a parent or template), so
    /// every note sharing the field offers it from now on (desktop's `addSelectOption`).
    @discardableResult
    func addPromotedOption(_ cell: PromotedAttributeCell, option: String) async -> Bool {
        var definition = cell.definition
        let options = definition.selectOptions ?? []
        guard !options.contains(option) else { return true }
        definition.selectOptions = options + [option]
        let owner = cell.definitionAttribute
        return await writePromotedAttributes { client in
            _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                noteId: owner.noteId,
                attributeId: owner.attributeId,
                type: AttributeItem.AttributeKind.label.rawValue,
                name: owner.name,
                value: definition.serialized(for: .label)
            ))
        }
    }

    /// Runs promoted-field writes on the server, then shows what the note has now.
    private func writePromotedAttributes(_ write: (any TriliumClientProtocol) async throws -> Void) async -> Bool {
        guard let client, isOnline, let profileId = serverProfileId, !needsProtectedSession else {
            saveError = String(localized: "Connect to your server to change attributes.", comment: "Attributes sheet offline")
            showSaveError = true
            return false
        }
        do {
            try await write(client)
            let updated = try await client.getNote(noteId)
            // Signed in to another server meanwhile: its cache isn't this note's.
            guard serverProfileId == profileId else { return false }
            await applyServerNoteUpdate(updated, profileId: profileId)
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    /// A note's title for a relation field: cached, else the server's (protected titles hidden while locked).
    func noteTitle(_ noteId: String) async -> String? {
        if let cached = cachedNoteTitle(noteId) { return cached }
        guard let client, isOnline, TriliumEntityId.isValid(noteId),
              let response = try? await client.getNote(noteId) else { return nil }
        return response.isProtected && !appState.protectedSessionActive ? NoteItem.protectedTitlePlaceholder : response.title
    }

    /// The values a label holds elsewhere, offered for a promoted text field. Never for secrets.
    func promotedValueSuggestions(_ name: String) async -> [String] {
        guard !AttributeSecrets.isSecret(type: .label, name: name), let client, isOnline else { return [] }
        return (try? await client.attributeValues(name: name)) ?? []
    }

    /// The title of a cached note (a relation's target), hidden for a protected note while the session is locked.
    func cachedNoteTitle(_ noteId: String) -> String? {
        guard let profileId = serverProfileId,
              let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId) else { return nil }
        return cached.isProtected && !appState.protectedSessionActive ? NoteItem.protectedTitlePlaceholder : cached.readableTitle
    }

    /// The note's type as the server knows it (`book` for collections, `code` for Markdown).
    var serverNoteType: String? {
        note.map { $0.serverTypeName ?? $0.type.triliumStorageType }
    }

    /// The attachments the note's list shows: what someone put on the note, not what Trilium keeps for itself.
    var visibleAttachments: [AttachmentItem] {
        attachments.userVisible(onNoteOfServerType: serverNoteType, mime: note?.mime)
    }

    /// The attachments Trilium made for itself (link preview pictures, view settings, the note's own picture, …),
    /// which the list keeps folded away.
    var attachmentsMadeByTrilium: [AttachmentItem] {
        attachments.madeByTrilium(onNoteOfServerType: serverNoteType, mime: note?.mime)
    }

    /// Whether the note's type can be changed here at all: not for types Trilium makes itself (file, image,
    /// launcher, …) or whose content is their definition (saved search, note map), and not while a protected note
    /// is locked (its content can't be checked).
    var canChangeNoteType: Bool {
        guard let serverNoteType, !needsProtectedSession else { return false }
        return NoteTypeChange.canChange(serverType: serverNoteType, mime: note?.mime)
    }

    /// The question to ask before changing to `target`, or `nil` to change straight away (desktop asks when the
    /// note has content; publicly shared notes always ask).
    func typeChangeConfirmation(to target: NoteTypeChange.Target, targetTitle: String) async -> NoteTypeChange.Confirmation? {
        guard let serverNoteType,
              NoteTypeChange.changesKind(fromServerType: serverNoteType, fromMime: note?.mime, to: target)
        else { return nil }
        let body = await bodyForTypeChange()
        return NoteTypeChange.confirmation(
            fromServerType: serverNoteType,
            fromMime: note?.mime,
            to: target,
            targetTitle: targetTitle,
            content: body,
            isShared: isSharedPublicly
        )
    }

    /// The stored body, for deciding about a type change: what's loaded, or else the server's. `nil` when it
    /// couldn't be read.
    private func bodyForTypeChange() async -> String? {
        if let raw = rawContentString { return raw }
        guard let client, isOnline else { return contentString }
        guard let data = try? await client.getNoteContent(noteId) else { return contentString }
        return String(data: data, encoding: .utf8)
    }

    /// Changes the note's type and mime on the server, as desktop's Note type menu does. Online only, and never
    /// while editing: every editor saves through the note's type, so it mustn't change underneath one.
    @discardableResult
    func changeNoteType(to target: NoteTypeChange.Target) async -> Bool {
        guard let note, let currentType = serverNoteType, !isEditing, !isSaving, canChangeNoteType else { return false }
        guard currentType != target.serverType || note.mime != target.mime else { return true }
        guard let client, isOnline, let profileId = serverProfileId else {
            saveError = String(localized: "Connect to your server to change the note type.", comment: "Change note type offline")
            showSaveError = true
            return false
        }
        // Another language for a code note: the existing path, which also queues offline. Into or out of
        // handwriting is a change of kind, made on the server as any other.
        if currentType == "code", target.serverType == "code",
           !NoteTypeChange.changesKind(fromServerType: currentType, fromMime: note.mime, to: target) {
            await updateCodeNoteMime(target.mime)
            return !showSaveError
        }
        // A queued body or title change would reach the server after this one, and a queued title/language change
        // always says `code`, which would undo it.
        let hasQueuedPatch = ((try? persistence.fetchPendingNotePatches(serverProfileId: profileId)) ?? [])
            .contains { $0.noteId == noteId }
        if hasQueuedPatch || persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
            appState.backgroundSyncPendingChanges()
            saveError = String(
                localized: "This note still has changes waiting to upload. Try again in a moment.",
                comment: "Change note type while queued changes are pending"
            )
            showSaveError = true
            return false
        }

        isSaving = true
        let response: NoteResponse
        do {
            response = try await client.updateNote(
                noteId,
                request: UpdateNoteRequest(title: nil, type: target.serverType, mime: target.mime)
            )
        } catch {
            isSaving = false
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
        isSaving = false
        // Signed in to another server meanwhile: its cache isn't this note's.
        guard serverProfileId == profileId else { return false }
        // A draft holds the old type's format; the new editor couldn't use it.
        if hasDraft {
            discardDraft()
        }
        await applyServerNoteUpdate(response, profileId: profileId)
        return true
    }

    // MARK: Protect / unprotect subtree (online)

    /// While the server (un)protects this note and its subtree: true for Protect, false for Unprotect.
    private(set) var subtreeProtectionInProgress: Bool?
    var isChangingProtection: Bool { subtreeProtectionInProgress != nil }

    /// Whether the note ⋯ menu offers Protect/Unprotect Subtree. Not for the root (it would protect the whole tree,
    /// Trilium's hidden system notes included) or for those system notes themselves (ids starting with `_`).
    var canChangeSubtreeProtection: Bool {
        guard let note else { return false }
        return SubtreeProtection.canChange(noteId: note.noteId)
    }

    /// Desktop's tree menu "Protect subtree" / "Unprotect subtree": the server (un)protects this note and every note
    /// under it in one request, re-encrypting bodies, attachments and revisions. That needs the protected session, so
    /// `documentPassword` opens it first while it's closed. Then the note and the cached subtree are refreshed.
    @discardableResult
    func setSubtreeProtection(_ protect: Bool, documentPassword: String?) async -> Bool {
        guard note != nil, canChangeSubtreeProtection, !isEditing, !isSaving, !isChangingProtection else { return false }
        let profileId = serverProfileId
        subtreeProtectionInProgress = protect
        defer { subtreeProtectionInProgress = nil }
        do {
            try await SubtreeProtection.apply(
                noteId: noteId,
                protect: protect,
                documentPassword: documentPassword,
                appState: appState
            )
        } catch {
            saveError = SubtreeProtection.message(for: error)
            showSaveError = true
            return false
        }
        needsProtectedSession = false
        // Signed in to another server meanwhile: its cache isn't this note's.
        guard let profileId, serverProfileId == profileId, let client else { return true }
        if let response = try? await client.getNote(noteId) {
            await applyServerNoteUpdate(response, profileId: profileId)
        }
        await SubtreeProtection.refreshAfterChange(appState: appState)
        return true
    }

    /// Makes the note a collection if it isn't one, showing `view`: desktop's type menu, then its view switcher
    /// (which sets `#viewType`).
    @discardableResult
    func setCollectionView(_ view: NoteTypeChange.CollectionView) async -> Bool {
        guard serverNoteType != nil else { return false }
        if serverNoteType != NoteTypeChange.Entry.collection.serverType {
            guard await changeNoteType(to: NoteTypeChange.Entry.collection.target) else { return false }
        }
        return await setNoteLabel(noteId: noteId, name: "viewType", value: view.rawValue)
    }

    /// Duplicate this note as a sibling under the same parent (first parent if cloned). Opens via navigation from the view.
    func duplicateNote(withChildren: Bool = true) async -> (noteId: String, title: String)? {
        let nid = self.noteId
        guard let client, let note else {
            self.saveError = String(localized: "Cannot duplicate while offline.", comment: "Duplicating a note without a connection")
            self.showSaveError = true
            return nil
        }
        if note.isProtected, !appState.protectedSessionActive {
            self.saveError = String(localized: "Unlock this protected note before duplicating.", comment: "Duplicating a protected note")
            self.showSaveError = true
            return nil
        }
        let parentId = note.parentNoteIds.first ?? "root"
        self.isSaving = true
        defer { self.isSaving = false }

        do {
            let response = try await client.duplicateNoteAsChild(sourceNoteId: nid, parentNoteId: parentId, withChildren: withChildren)
            if let profileId = serverProfileId {
                try? persistence.cacheNoteIfAllowed(from: response.note, serverProfileId: profileId, policy: cacheExclusion)
                try? persistence.cacheBranchIfAllowed(
                    from: response.branch,
                    parentNoteIdsForNote: response.note.parentNoteIds,
                    serverProfileId: profileId,
                    policy: cacheExclusion
                )
                try? persistence.commitBatch()
            }
            return (response.note.noteId, response.note.title)
        } catch {
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            Log.api.error("Failed to duplicate note: \(error)")
            return nil
        }
    }

    /// Moves this note’s placement in the tree to under `targetParentNoteId`, using the target’s branch row (`targetParentBranchId`). Uses the first parent if the note is cloned (same as duplicate).
    func moveNoteToParent(targetParentNoteId: String, targetParentBranchId: String) async {
        let nid = self.noteId
        guard let note else { return }
        if note.isProtected, !appState.protectedSessionActive {
            self.saveError = String(localized: "Unlock this protected note before moving.", comment: "Move protected note")
            self.showSaveError = true
            return
        }
        if targetParentNoteId == nid {
            self.saveError = String(localized: "A note cannot be moved under itself.", comment: "Move validation")
            self.showSaveError = true
            return
        }
        if nid == TriliumTreeConstants.rootNoteId {
            self.saveError = String(localized: "The root notebook cannot be moved.", comment: "Move root note blocked")
            self.showSaveError = true
            return
        }
        let parentId = note.parentNoteIds.first ?? TriliumTreeConstants.rootNoteId
        self.isSaving = true
        defer { self.isSaving = false }

        if !appState.isOnline, let profileId = serverProfileId {
            do {
                guard let sourceBranch = try persistence.fetchCachedBranch(
                    noteId: nid,
                    parentNoteId: parentId,
                    serverProfileId: profileId
                ) else {
                    self.saveError = String(
                        localized: "Could not resolve the note’s branch in the local cache.",
                        comment: "Move branch missing offline"
                    )
                    self.showSaveError = true
                    return
                }
                try persistence.applyOptimisticBranchMove(
                    sourceBranchId: sourceBranch.branchId,
                    sourceNoteId: nid,
                    targetParentNoteId: targetParentNoteId,
                    serverProfileId: profileId
                )
                try persistence.enqueuePendingBranchMove(
                    sourceBranchId: sourceBranch.branchId,
                    targetParentBranchId: targetParentBranchId,
                    sourceNoteId: nid,
                    oldParentNoteId: parentId,
                    targetParentNoteId: targetParentNoteId,
                    serverProfileId: profileId
                )
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": nid])
                await self.load()
            } catch {
                self.saveError = APIError.from(error).localizedDescription
                self.showSaveError = true
                Log.api.error("Failed to queue offline move: \(error)")
            }
            return
        }

        guard let client else {
            self.saveError = String(localized: "Cannot move while offline.", comment: "Move note without client")
            self.showSaveError = true
            return
        }

        do {
            guard let sourceBranchId = try await client.branchId(fromParentNoteId: parentId, toChildNoteId: nid) else {
                self.saveError = String(localized: "Could not resolve the note’s branch in the tree.", comment: "Move branch lookup failed")
                self.showSaveError = true
                return
            }
            try await client.moveBranchToParent(branchId: sourceBranchId, parentBranchId: targetParentBranchId)
            NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": nid])
            await self.load()
        } catch {
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            Log.api.error("Failed to move note: \(error)")
        }
    }

    func createChildNote() async -> String? {
        let nid = self.noteId
        let title = NoteCreationTitle.resolved(from: self.newNoteTitle)
        guard let profileId = serverProfileId else { return nil }
        guard appState.isAuthenticated else {
            self.saveError = String(localized: "Sign in to create notes.", comment: "Error when creating child offline without session")
            self.showSaveError = true
            return nil
        }
        self.isSaving = true
        defer { self.isSaving = false }

        let mime = self.newNoteKind.creationMime(codeMime: NewCodeNoteLanguage.mime())
        let initial = self.newNoteKind.creationInitialContent
        let storageType = self.newNoteKind.triliumStorageType
        let attrs = self.newNoteKind.creationInitialAttributes

        do {
            let (newId, _) = try persistence.createOfflineChildNote(
                parentNoteId: nid,
                title: title,
                noteType: storageType,
                mime: mime,
                initialContent: initial,
                serverProfileId: profileId,
                initialAttributes: attrs,
                useParentTitleTemplate: self.newNoteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            self.showCreateChild = false
            self.newNoteTitle = ""
            await self.loadChildNotes()
            appState.backgroundSyncPendingChanges()
            return newId
        } catch {
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            Log.api.error("Failed to create child note locally: \(error)")
            return nil
        }
    }

    /// Creates a note from a user template under `parentNoteId` (this note, or the template's default parent).
    func createChildNote(fromTemplate template: UserNoteTemplate, parentNoteId: String) async -> String? {
        guard appState.isAuthenticated else {
            self.saveError = String(localized: "Sign in to create notes.", comment: "Error when creating child offline without session")
            self.showSaveError = true
            return nil
        }
        self.isSaving = true
        defer { self.isSaving = false }
        do {
            let newId = try NoteTemplates.createNote(from: template, parentNoteId: parentNoteId, title: newNoteTitle, appState: appState)
            self.showCreateChild = false
            self.newNoteTitle = ""
            await self.loadChildNotes()
            appState.backgroundSyncPendingChanges()
            return newId
        } catch {
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            Log.api.error("Failed to create note from template: \(error)")
            return nil
        }
    }

    private func handleServerDeletedNote(noteId: String) {
        self.error = String(localized: "This note was deleted on the server.", comment: "Note detail when server note is gone")
        if let profileId = serverProfileId {
            persistence.closeOpenNoteTabs(forDeletedNoteId: noteId, serverProfileId: profileId)
            try? persistence.deleteCachedNotes(noteIds: [noteId], serverProfileId: profileId)
        }
        shouldDismissAfterServerDeletion = true
        NotificationCenter.default.post(name: .noteDeleted, object: nil, userInfo: ["noteId": noteId])
    }

    func deleteNote(eraseNotes: Bool = false) async -> Bool {
        let nid = self.noteId
        guard passesProtectedDeleteGuard([nid]) else { return false }
        self.isSaving = true
        defer { self.isSaving = false }

        if let client, isOnline {
            do {
                try await client.deleteNote(nid, eraseNotes: eraseNotes)
                appState.unhoistIfDeleting([nid])
                if let profileId = serverProfileId {
                    endEditingForDeletedNote(profileId: profileId)
                    GhostNoteTracker.shared.add(nid, serverProfileId: profileId)
                    persistence.removeFavoritesForCachedSubtree(rootNoteId: nid, serverProfileId: profileId)
                    persistence.closeOpenNoteTabs(forDeletedNoteId: nid, serverProfileId: profileId)
                    try? persistence.deleteCachedNotes(noteIds: [nid], serverProfileId: profileId)
                }
                NotificationCenter.default.post(name: .noteDeleted, object: nil)
                return true
            } catch {
                Log.api.error("Failed to delete note: \(error)")
                self.saveError = APIError.from(error).localizedDescription
                self.showSaveError = true
                return false
            }
        }

        guard let profileId = serverProfileId else { return false }
        do {
            appState.unhoistIfDeleting([nid])
            try persistence.enqueueOfflineNoteDeletion(noteId: nid, serverProfileId: profileId, eraseNotes: eraseNotes)
            endEditingForDeletedNote(profileId: profileId)
            appState.backgroundSyncPendingChanges()
            NotificationCenter.default.post(name: .noteDeleted, object: nil)
            return true
        } catch {
            Log.api.error("Failed to enqueue offline deletion: \(error)")
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            return false
        }
    }

    /// False, with the reason shown, while deleting `noteIds` has to wait for protected notes to be unlocked (issue #44).
    func passesProtectedDeleteGuard(_ noteIds: [String]) -> Bool {
        do {
            try ProtectedDeleteGuard.check(noteIds: noteIds, appState: appState)
            return true
        } catch {
            saveError = error.localizedDescription
            showSaveError = true
            return false
        }
    }

    /// Deleting the note drops the edit and any queued body upload, so leaving the screen can't queue a save
    /// (or a draft) for a note that's gone. A body upload that fails stops the whole upload queue.
    private func endEditingForDeletedNote(profileId: String) {
        try? persistence.deletePendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId)
        guard isEditing else { return }
        draftAutoSaveTask?.cancel()
        _pendingEditorHTML = nil
        try? persistence.deleteDraft(noteId: noteId, serverProfileId: profileId)
        hasDraft = false
        isEditing = false
        editorDisplayContent = nil
        _editorPrepGeneration &+= 1
        endEditSession()
    }

    /// Deletes a direct child, or a note a geo map drew from deeper in its subtree (e.g. a location note in a folder
    /// under the map). Same cache cleanup as `deleteNote()` but keeps this detail screen open.
    func deleteChildNote(noteId childNoteId: String) async -> Bool {
        guard childNoteId != noteId else { return false }
        guard geoMapSubtreeNoteIds.contains(childNoteId) || resolvedChildNoteIdsForDetail().contains(childNoteId) else {
            saveError = String(
                localized: "That note is not a sub-note of this one.",
                comment: "Geo map delete pin: child not under current parent"
            )
            showSaveError = true
            return false
        }
        guard passesProtectedDeleteGuard([childNoteId]) else { return false }
        isSaving = true
        defer { isSaving = false }

        if let client, isOnline {
            do {
                try await client.deleteNote(childNoteId, eraseNotes: false)
                if let profileId = serverProfileId {
                    GhostNoteTracker.shared.add(childNoteId, serverProfileId: profileId)
                    persistence.removeFavoritesForCachedSubtree(rootNoteId: childNoteId, serverProfileId: profileId)
                    persistence.closeOpenNoteTabs(forDeletedNoteId: childNoteId, serverProfileId: profileId)
                    try? persistence.deleteCachedNotes(noteIds: [childNoteId], serverProfileId: profileId)
                    try? persistence.commitBatch()
                }
                NotificationCenter.default.post(name: .noteDeleted, object: nil)
                NotificationCenter.default.post(
                    name: .trinoteTreeShouldRefresh,
                    object: nil,
                    userInfo: ["noteId": childNoteId]
                )
                return true
            } catch {
                Log.geoMap.error("deleteChildNote failed: \(error.localizedDescription)")
                saveError = APIError.from(error).localizedDescription
                showSaveError = true
                return false
            }
        }

        guard let profileId = serverProfileId else { return false }
        do {
            try persistence.enqueueOfflineNoteDeletion(noteId: childNoteId, serverProfileId: profileId)
            appState.backgroundSyncPendingChanges()
            NotificationCenter.default.post(name: .noteDeleted, object: nil)
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": childNoteId]
            )
            return true
        } catch {
            Log.geoMap.error("Offline deleteChildNote failed: \(error.localizedDescription)")
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    // MARK: - Attachments

    func downloadAttachment(_ attachment: AttachmentItem) async -> (Data, String)? {
        guard let client else { return nil }
        do {
            let data = try await client.getAttachmentContent(attachment.attachmentId)
            return (data, attachment.title)
        } catch {
            Log.api.error("Failed to download attachment")
            return nil
        }
    }

    func prepareAttachmentPreview(for attachment: AttachmentItem) async -> AttachmentPreviewItem? {
        async let html = fetchSanitizedOfficePreviewHTML(
            noteId: nil,
            attachmentId: attachment.attachmentId,
            mime: attachment.mime,
            contentLength: attachment.contentLength
        )
        async let downloaded = downloadAttachment(attachment)
        let officeHTML = await html
        let pair = await downloaded
        if let officeHTML {
            return AttachmentPreviewItem.makeOfficeHTML(
                title: attachment.title,
                mime: attachment.mime,
                html: officeHTML,
                data: pair?.0 ?? Data()
            )
        }
        guard let (data, _) = pair else { return nil }
        return AttachmentPreviewItem.make(title: attachment.title, mime: attachment.mime, data: data)
    }

    func prepareAttachmentPreview(attachmentId: String) async -> AttachmentPreviewItem? {
        guard let client else { return nil }
        do {
            let meta = try await client.getAttachment(attachmentId)
            let attachment = AttachmentItem(from: meta)
            return await prepareAttachmentPreview(for: attachment)
        } catch {
            Log.api.error("Failed to prepare attachment preview")
            return nil
        }
    }

    /// Loads Trilium's Office / EPUB HTML preview for the current file note, if applicable.
    func loadFileNoteOfficePreviewIfNeeded() async {
        guard let note, OfficeMimeTypes.isOfficeMimeType(note.mime) else {
            fileNoteOfficePreview = .idle
            return
        }
        let key = "\(note.noteId):\(content?.count ?? 0):\(note.mime)"
        if key == officePreviewCacheKey {
            switch fileNoteOfficePreview {
            case .ready, .workbook, .failed:
                return
            case .idle, .loading:
                break
            }
        }
        officePreviewCacheKey = key
        officePreviewGeneration += 1
        let generation = officePreviewGeneration
        fileNoteOfficePreview = .loading
        // An Excel workbook opens as a grid with its sheets, as in Trilium v0.108; if the server can't read it that
        // way, the converted page below still shows it.
        if let workbook = await fetchFileNoteWorkbookJSON(noteId: note.noteId, mime: note.mime, contentLength: content?.count) {
            guard generation == officePreviewGeneration else { return }
            fileNoteOfficePreview = .workbook(workbook)
            return
        }
        guard generation == officePreviewGeneration else { return }
        if let html = await fetchSanitizedOfficePreviewHTML(
            noteId: note.noteId,
            attachmentId: nil,
            mime: note.mime,
            contentLength: content?.count
        ) {
            guard generation == officePreviewGeneration else { return }
            fileNoteOfficePreview = .ready(html)
        } else {
            guard generation == officePreviewGeneration else { return }
            fileNoteOfficePreview = .failed
        }
    }

    /// Loads the table of contents of the Word, OpenDocument or EPUB file note on screen (Trilium v0.108+): what the
    /// server keeps, built first when it has none or only one of an earlier version of the file. Its headings are the
    /// ones the preview marks, so the outline can go to each.
    func loadFileNoteOutlineIfNeeded() async {
        guard let note, OfficeMimeTypes.hasDocumentOutline(note.mime),
              appState.isOnline, let client,
              TriliumServerCompatibility.supportsFileOutlines(appState.serverAppInfo)
        else {
            fileNoteOutline = []
            return
        }
        let targetId = note.noteId
        do {
            var toc = try await client.getNoteToc(targetId)
            if toc.needsBuilding { toc = try await client.buildNoteToc(targetId) }
            guard targetId == noteId else { return }
            fileNoteOutline = toc.isReady ? FileOutline.entries(of: toc) : []
        } catch {
            Log.api.error("File outline failed: \(error.localizedDescription)")
            if targetId == noteId { fileNoteOutline = [] }
        }
    }

    /// `startPageIndex`: the PDF page the full-screen viewer opens at.
    func prepareFileNoteBodyPreviewItem(startPageIndex: Int = 0) -> AttachmentPreviewItem? {
        guard let note, let data = content, !data.isEmpty else { return nil }
        let filename = OfficeMimeTypes.filename(fromTitle: note.title, mime: note.mime)
        return AttachmentPreviewItem.make(title: filename, mime: note.mime, data: data, startPageIndex: startPageIndex)
    }

    /// The server's reading of an `.xlsx` file note as spreadsheet JSON (Trilium v0.108+), or `nil` when it isn't one,
    /// the server is older or out of reach, or what came back isn't a workbook the grid can draw.
    private func fetchFileNoteWorkbookJSON(noteId: String, mime: String, contentLength: Int?) async -> String? {
        guard OfficeMimeTypes.isXlsx(mime), !OfficeMimeTypes.exceedsPreviewSize(contentLength),
              appState.isOnline, let client,
              TriliumServerCompatibility.supportsFileWorkbooks(appState.serverAppInfo)
        else { return nil }
        do {
            let json = try await client.getNoteSpreadsheetWorkbook(noteId)
            guard UniverWorkbookPreview.parse(data: Data(json.utf8)) != nil else { return nil }
            return json
        } catch {
            Log.api.error("Spreadsheet workbook preview failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func shouldRequestOfficePreview(mime: String, contentLength: Int?) -> Bool {
        guard OfficeMimeTypes.isOfficeMimeType(mime) else { return false }
        guard !OfficeMimeTypes.exceedsPreviewSize(contentLength) else { return false }
        guard appState.isOnline, client != nil else { return false }
        return TriliumServerCompatibility.supportsOfficePreview(appState.serverAppInfo)
    }

    private func fetchSanitizedOfficePreviewHTML(
        noteId: String?,
        attachmentId: String?,
        mime: String,
        contentLength: Int?
    ) async -> String? {
        guard shouldRequestOfficePreview(mime: mime, contentLength: contentLength) else { return nil }
        guard let client else { return nil }
        do {
            let response: OfficePreviewResponse
            if let noteId {
                response = try await client.getNoteOfficePreview(noteId)
            } else if let attachmentId {
                response = try await client.getAttachmentOfficePreview(attachmentId)
            } else {
                return nil
            }
            let html = OfficeHTMLSanitizer.prepareForPreview(response.html)
            let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : html
        } catch {
            Log.api.error("Office preview failed: \(error.localizedDescription)")
            return nil
        }
    }

    func renameAttachmentTitle(attachmentId: String, title: String) async {
        guard let client else {
            presentAttachmentWriteError(String(localized: "Cannot rename while offline.", comment: "Attachment rename without session"))
            return
        }
        do {
            try await client.renameAttachment(attachmentId: attachmentId, title: title)
            await loadAttachments()
        } catch {
            presentAttachmentWriteError(APIError.from(error).localizedDescription)
        }
    }

    func deleteAttachment(_ attachment: AttachmentItem) async {
        guard let client else {
            presentAttachmentWriteError(String(localized: "Cannot delete while offline.", comment: "Attachment delete without session"))
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            try await client.deleteAttachment(attachment.attachmentId)
            await loadAttachments()
        } catch {
            presentAttachmentWriteError(APIError.from(error).localizedDescription)
        }
    }

    /// Deletes every attachment on this note. Stops on the first failure so the list stays
    /// consistent with what the server still holds; successful deletions before that point are kept.
    func deleteAllAttachments() async {
        guard let client else {
            presentAttachmentWriteError(String(localized: "Cannot delete while offline.", comment: "Attachment delete without session"))
            return
        }
        // What Trilium keeps for itself stays: Remove All is for what the list shows as the user's.
        let snapshot = attachments.removableByUser(onNoteOfServerType: serverNoteType, mime: note?.mime)
        guard !snapshot.isEmpty else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            for attachment in snapshot {
                try await client.deleteAttachment(attachment.attachmentId)
            }
            await loadAttachments()
        } catch {
            await loadAttachments()
            presentAttachmentWriteError(APIError.from(error).localizedDescription)
        }
    }

    func replaceAttachment(_ attachment: AttachmentItem, data: Data, filename: String, mime: String) async {
        guard let client else {
            presentAttachmentWriteError(String(localized: "Cannot replace while offline.", comment: "Attachment replace without session"))
            return
        }
        if !AttachmentFilename.replacementExtensionMatches(existingTitle: attachment.title, replacementFilename: filename) {
            let ext = AttachmentFilename.split(attachment.title).ext
            presentAttachmentWriteError(
                String(localized: "The replacement file must use the same extension (.\(ext)).", comment: "Attachment replace extension mismatch")
            )
            return
        }
        isSaving = true
        defer { isSaving = false }
        let contentType = mime.isEmpty ? attachment.mime : mime
        do {
            try await client.uploadAttachmentContent(attachment.attachmentId, data: data, contentType: contentType)
            await loadAttachments()
        } catch {
            presentAttachmentWriteError(APIError.from(error).localizedDescription)
        }
    }

    func fetchAttachmentOCR(_ attachment: AttachmentItem) async -> AttachmentOCRState {
        guard let client else {
            return .failed(String(localized: "Cannot load extracted text while offline.", comment: "OCR fetch without session"))
        }
        do {
            let response = try await client.getAttachmentOCRText(attachmentId: attachment.attachmentId)
            return Self.ocrState(from: response)
        } catch {
            return ocrState(fromError: error)
        }
    }

    func processAttachmentOCR(_ attachment: AttachmentItem) async -> AttachmentOCRState {
        guard let client else {
            return .failed(String(localized: "Cannot process OCR while offline.", comment: "OCR process without session"))
        }

        var processText: String?
        var processFailure: String?

        do {
            let processed = try await client.processAttachmentOCR(
                attachmentId: attachment.attachmentId,
                forceReprocess: true
            )
            processText = processed.extractedText
            if !processed.success {
                processFailure = processed.message
                    ?? String(localized: "OCR processing failed.", comment: "OCR process unsuccessful")
            }
        } catch {
            processFailure = APIError.from(error).localizedDescription
            if case .notFound = APIError.from(error) {
                return .unsupported
            }
        }

        if let processText {
            return .text(processText)
        }

        // The client may time out while the server is still writing OCR; always re-fetch.
        do {
            let refreshed = try await client.getAttachmentOCRText(attachmentId: attachment.attachmentId)
            let fromGet = Self.ocrState(from: refreshed)
            if case .text = fromGet { return fromGet }
        } catch {
            if let processFailure {
                return .failed(processFailure)
            }
            return ocrState(fromError: error)
        }

        if let processFailure {
            return .failed(processFailure)
        }
        return .empty
    }

    func convertAttachmentToNote(_ attachment: AttachmentItem) async -> (noteId: String, title: String)? {
        guard let client else {
            presentAttachmentWriteError(String(localized: "Cannot convert while offline.", comment: "Attachment convert without session"))
            return nil
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let response = try await client.convertAttachmentToNote(attachmentId: attachment.attachmentId)
            await loadAttachments()
            await loadChildNotes()
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": noteId]
            )
            return (response.note.noteId, response.note.title)
        } catch {
            presentAttachmentWriteError(APIError.from(error).localizedDescription)
            return nil
        }
    }

    private func presentAttachmentWriteError(_ message: String) {
        saveError = message
        showSaveError = true
    }

    /// Attachment rows own their own file picker, so they report read failures through here.
    func presentAttachmentError(_ message: String) {
        presentAttachmentWriteError(message)
    }

    private static func ocrState(from response: AttachmentOCRTextResponse) -> AttachmentOCRState {
        if let text = response.extractedText {
            return .text(text)
        }
        return .empty
    }

    private func ocrState(fromError error: Error) -> AttachmentOCRState {
        let apiError = APIError.from(error)
        if case .notFound = apiError {
            return .unsupported
        }
        return .failed(apiError.localizedDescription)
    }

    /// - Parameter ownerNoteId: Another note to attach it to: the one whose excerpt is being edited at the caret.
    func uploadAttachment(data: Data, filename: String, mime: String, ownerNoteId: String? = nil) async -> AttachmentItem? {
        let nid = ownerNoteId ?? self.noteId
        guard let client else {
            self.saveError = String(localized: "Cannot upload while offline.", comment: "Adding an attachment without a connection")
            self.showSaveError = true
            return nil
        }
        self.isSaving = true
        defer { self.isSaving = false }

        do {
            let attachmentId = try await client.uploadNoteAttachment(
                noteId: nid,
                data: data,
                filename: filename,
                contentType: mime
            )
            if ownerNoteId == nil {
                await self.loadAttachments()
                if let refreshed = attachments.first(where: { $0.attachmentId == attachmentId }) {
                    return refreshed
                }
            }
            let response = try await client.getAttachment(attachmentId)
            return AttachmentItem(from: response)
        } catch {
            self.saveError = APIError.from(error).localizedDescription
            self.showSaveError = true
            return nil
        }
    }

    /// Uploads picked photos as attachments of this note, handing each one to `onReady` the moment its
    /// upload lands so the editor can show it while the rest are still going. The note body then holds
    /// a short `api/attachments/…` reference instead of megabytes of base64, which is what Trilium's own
    /// editor stores and what keeps saving cheap no matter how many photos a note has.
    ///
    /// Uploads run one at a time so the photos appear in the order they were picked. A photo whose
    /// upload fails falls back to a full-size inline data URI, so nothing is ever lost — that note just
    /// pays the old cost for that one image.
    ///
    /// - Parameter ownerNoteId: Another note to attach them to: the one whose excerpt is being edited at the caret.
    func uploadPhotosAsAttachments(
        _ images: [PhotoLibraryImage],
        ownerNoteId: String? = nil,
        onReady: (EditorImageInsert) -> Void
    ) async {
        guard !images.isEmpty else { return }
        var uploaded = 0
        let stamp = Self.photoAttachmentTimestamp()
        for (index, image) in images.enumerated() {
            mediaUploadStatus = Self.photoUploadStatus(index: index, total: images.count)
            let filename = "photo-\(stamp)-\(index + 1).\(Self.photoFileExtension(mime: image.mime))"
            if let attachmentId = await uploadPhotoAttachment(image: image, filename: filename, noteId: ownerNoteId ?? noteId) {
                uploaded += 1
                seedImageCache(attachmentId: attachmentId, data: image.data)
                onReady(
                    EditorImageInsert(
                        src: TriliumImageScheme.url(routeType: "attachments", entityId: attachmentId),
                        originalSrc: Self.attachmentImageSrc(attachmentId: attachmentId, filename: filename)
                    )
                )
            } else {
                onReady(EditorImageInsert(src: Self.dataURI(image.data, mime: image.mime), originalSrc: nil))
            }
        }
        mediaUploadStatus = nil
        if uploaded > 0, ownerNoteId == nil {
            await loadAttachments()
        }
        if uploaded < images.count {
            showTransientEditorMessage(
                String(
                    localized: "Couldn't upload every photo; some are embedded in the note instead.",
                    comment: "Photo attachment upload partially failed"
                )
            )
        }
    }

    private func uploadPhotoAttachment(image: PhotoLibraryImage, filename: String, noteId: String) async -> String? {
        guard let client, isOnline else { return nil }
        do {
            return try await client.uploadNoteAttachment(
                noteId: noteId,
                data: image.data,
                filename: filename,
                contentType: image.mime
            )
        } catch {
            Log.api.error("Photo attachment upload failed: \(APIError.from(error).localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func seedImageCache(attachmentId: String, data: Data) {
        guard let profileId = serverProfileId else { return }
        TriliumInlineImageCaching.cacheUploadedImage(
            routeType: "attachments",
            entityId: attachmentId,
            data: data,
            persistence: persistence,
            serverProfileId: profileId,
            sourceNoteId: noteId,
            parentNoteIds: parentNoteIdsForCache(noteId: noteId)
        )
    }

    /// The shape Trilium's own editor writes for an image stored as an attachment, and the shape its
    /// `checkImageAttachments` looks for when deciding which attachments are still in use.
    private static func attachmentImageSrc(attachmentId: String, filename: String) -> String {
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: Self.attachmentFilenameAllowed)
            ?? filename
        return "api/attachments/\(attachmentId)/image/\(encoded)"
    }

    /// Matches JavaScript `encodeURIComponent`, which is what Trilium uses for the filename segment.
    private static let attachmentFilenameAllowed = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-_.!~*'()"))

    private static func dataURI(_ data: Data, mime: String) -> String {
        "data:\(mime);base64,\(data.base64EncodedString())"
    }

    private static func photoFileExtension(mime: String) -> String {
        switch mime.lowercased() {
        case "image/gif": return "gif"
        case "image/png": return "png"
        default: return "jpg"
        }
    }

    private static func photoAttachmentTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func photoUploadStatus(index: Int, total: Int) -> String {
        if total == 1 {
            return String(localized: "Adding photo…", comment: "Single photo upload progress")
        }
        return String(
            localized: "Adding photo \(index + 1) of \(total)…",
            comment: "Photo upload progress with counts"
        )
    }

    // MARK: - Child Notes

    /// Canonical child list: `CachedBranch` rows under this note only (not stale `CachedNote.childNoteIds`).
    func resolvedChildNoteIdsForDetail() -> [String] {
        guard let profileId = serverProfileId else { return [] }
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
        let fromBranches = (try? persistence.fetchChildNoteIdsOrderedFromBranches(
            parentNoteId: noteId,
            serverProfileId: profileId
        )) ?? []
        return fromBranches.filter { !ghosts.contains($0) }
    }

    /// Fetches the parent and each direct child from the server, updates the local cache when allowed, then refreshes `childNotes`.
    /// Use after geo-map pin changes or when child titles may have changed on the server.
    func refreshDirectChildrenMetadataFromServer() async {
        await fetchDirectChildrenFromServer()
    }

    /// Journal day notes: other notes created or modified on this `#dateNote` day (`GET /api/edited-notes/{date}`).
    func loadNotesEditedOnDay() async {
        guard let day = note?.dateNoteValue, JournalDayEditedNotes.isISODay(day) else {
            if !notesEditedOnDay.isEmpty {
                notesEditedOnDay = []
            }
            return
        }

        let canFetch = isOnline && client != nil && !noteId.isOfflineLocalNoteId
        // The offline answer, only built when the server's can't be had.
        func cachedList() -> [NoteIdTitle] {
            guard let profileId = serverProfileId else { return [] }
            return (try? persistence.fetchCachedNotesEditedOnISODay(
                dayISO: day,
                excludingNoteId: noteId,
                serverProfileId: profileId,
                limit: JournalDayEditedNotes.resultLimit
            )) ?? []
        }

        if !canFetch {
            let cached = cachedList()
            if notesEditedOnDay != cached {
                notesEditedOnDay = cached
            }
            return
        }

        guard let client else { return }
        do {
            let hits = try await client.getEditedNotes(onISODay: day)
            let list = JournalDayEditedNotes.displayList(from: hits, excludingNoteId: noteId)
            if notesEditedOnDay != list {
                notesEditedOnDay = list
            }
        } catch {
            if notesEditedOnDay.isEmpty {
                let cached = cachedList()
                if !cached.isEmpty {
                    notesEditedOnDay = cached
                }
            }
            Log.api.debug("Notes edited on day request failed: \(error.localizedDescription)")
        }
    }

    /// Loads sub-notes from cache first; when online, fills gaps from the server (required for cache-excluded subtrees).
    func loadChildNotes() async {
        let childIds = resolvedChildNoteIdsForDetail()
        if !childIds.isEmpty {
            loadChildNotesFromCache(childNoteIds: childIds)
        } else if let seed = seedChildSummaries, !seed.isEmpty, let profileId = serverProfileId {
            childNotes = seed.filter { summary in
                !GhostNoteTracker.shared.contains(summary.noteId, serverProfileId: profileId)
            }
        } else {
            childNotes = []
        }
        applySeedChildMetadataMerge()

        if needsDirectChildrenFromServer() {
            await fetchDirectChildrenFromServer()
        }
    }

    private func needsDirectChildrenFromServer() -> Bool {
        guard appState.isOnline, client != nil, let profileId = serverProfileId else { return false }
        guard !noteId.isOfflineLocalNoteId else { return false }

        let branchChildIds = resolvedChildNoteIdsForDetail()
        let loadedIds = Set(childNotes.map(\.noteId))
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)

        if branchChildIds.isEmpty {
            if childNotes.isEmpty { return true }
            if let note {
                let fromMeta = Set(note.childNoteIds.filter { !ghosts.contains($0) })
                if fromMeta.count > loadedIds.count { return true }
            }
            return false
        }

        if loadedIds.count < branchChildIds.count { return true }
        for childId in branchChildIds where !loadedIds.contains(childId) {
            return true
        }
        for childId in branchChildIds where loadedIds.contains(childId) {
            if (try? persistence.fetchCachedNote(id: childId, serverProfileId: profileId)) == nil {
                return true
            }
        }
        return false
    }

    func fetchDirectChildrenFromServer() async {
        guard let client, let profileId = serverProfileId else { return }
        let showSpinner = childNotes.isEmpty
        if showSpinner { isLoadingChildren = true }
        defer { if showSpinner { isLoadingChildren = false } }

        do {
            let generation = noteMetadataGeneration
            let (parentResp, liveBranches) = try await client.getNoteWithBranches(noteId)
            if parentResp.isDeleted {
                handleServerDeletedNote(noteId: noteId)
                return
            }
            // A write on this screen took a newer answer while this one was on its way: the children are still
            // wanted, the parent as read then isn't.
            if generation == noteMetadataGeneration {
                persistNoteResponse(parentResp, profileId: profileId)
                note = NoteItem(from: parentResp)
            }

            let liveBranchIds = Set(liveBranches.map(\.branchId))
            try? persistence.pruneStaleBranchesUnderParent(
                parentNoteId: noteId,
                liveBranchIds: liveBranchIds,
                serverProfileId: profileId,
                hiddenNoteIds: TriliumSharing.hiddenSystemChildNoteIds
            )

            let hidden = TriliumSharing.hiddenSystemChildNoteIds
            let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
            let childBranches = liveBranches
                .sorted(by: { $0.notePosition < $1.notePosition })
                .filter { !hidden.contains($0.noteId) && !ghosts.contains($0.noteId) }
            let childIds = childBranches.map(\.noteId)

            // Branch rows in one pass (rules read once, existing rows fetched together, one save below).
            let rules = cacheExclusion.snapshot(serverProfileId: profileId)
            let cachedBranches = (try? persistence.fetchCachedBranches(ids: childBranches.map(\.branchId), serverProfileId: profileId)) ?? [:]
            for branch in childBranches where !rules.isNoteExcludedFromCache(noteId: branch.noteId, parentNoteIds: [noteId]) {
                persistence.upsertBranchForFullSync(branch, existing: cachedBranches[branch.branchId], serverProfileId: profileId)
            }

            // Children the cache doesn't have come from the server in batches, not one `getNote` each.
            let cachedChildren = (try? persistence.fetchCachedNotes(ids: childIds, serverProfileId: profileId)) ?? [:]
            var fetchedChildren: [String: NoteResponse] = [:]
            let missing = childIds.filter { cachedChildren[$0] == nil }
            for response in await fetchNotesBatched(missing, client: client) where !response.isDeleted {
                persistNoteResponse(response, profileId: profileId)
                fetchedChildren[response.noteId] = response
            }

            var results: [ChildNoteSummary] = []
            results.reserveCapacity(childIds.count)
            for childId in childIds {
                if let cached = cachedChildren[childId] {
                    results.append(childSummaryFromCachedNote(cached, profileId: profileId))
                } else if let response = fetchedChildren[childId] {
                    results.append(childSummaryFromNoteResponse(response, profileId: profileId))
                }
            }

            try? persistence.commitBatch()
            childNotes = results
            geoMapDetectionTick &+= 1
            applySeedChildMetadataMerge()
        } catch {
            Log.api.error("fetchDirectChildrenFromServer failed: \(error)")
        }
    }

    private func childSummaryFromCachedNote(_ cached: CachedNote, profileId: String) -> ChildNoteSummary {
        let cachedAttrs = (try? persistence.fetchCachedAttributes(noteId: cached.noteId, serverProfileId: profileId)) ?? []
        let iconClass = cachedAttrs.first { $0.name == "iconClass" }?.value
        let childBranchCount = (try? persistence.fetchChildNoteIdsOrderedFromBranches(
            parentNoteId: cached.noteId,
            serverProfileId: profileId
        ).count) ?? cached.childBranchIds.count
        return ChildNoteSummary(
            noteId: cached.noteId,
            title: cached.readableTitle,
            isProtected: cached.isProtected,
            type: NoteType(serverType: cached.noteType),
            iconClass: iconClass,
            childCount: childBranchCount
        )
    }

    private func childSummaryFromNoteResponse(_ response: NoteResponse, profileId: String) -> ChildNoteSummary {
        let iconClass = response.attributes.first { $0.name == "iconClass" }?.value
        return ChildNoteSummary(
            noteId: response.noteId,
            title: response.title,
            isProtected: response.isProtected,
            type: NoteType(serverType: response.type),
            iconClass: iconClass,
            childCount: response.childBranchIds.count
        )
    }

    // MARK: Sub-note tree (geo map)

    /// The children of each of `parentIds` in tree order, as the cache holds them (hidden system notes and notes
    /// deleted here left out), in four batched queries. A parent the cache knows no children of is not in the answer.
    func cachedChildSummaries(ofParents parentIds: [String]) -> [String: [ChildNoteSummary]] {
        guard let profileId = serverProfileId, !parentIds.isEmpty else { return [:] }
        let hidden = TriliumSharing.hiddenSystemChildNoteIds
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
        func visible(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.filter { !hidden.contains($0) && !ghosts.contains($0) && seen.insert($0).inserted }
        }
        let branches = (try? persistence.fetchCachedChildBranchesByParent(parentNoteIds: parentIds, serverProfileId: profileId)) ?? [:]
        var idsByParent: [String: [String]] = [:]
        for parentId in parentIds {
            guard let rows = branches[parentId] else { continue }
            idsByParent[parentId] = visible(rows.map(\.noteId))
        }
        let childIds = Array(Set(idsByParent.values.joined()))
        let notes = (try? persistence.fetchCachedNotes(ids: childIds, serverProfileId: profileId)) ?? [:]
        let attributes = (try? persistence.fetchCachedAttributesByNote(noteIds: childIds, serverProfileId: profileId)) ?? [:]
        let grandchildren = (try? persistence.fetchCachedChildBranchesByParent(parentNoteIds: childIds, serverProfileId: profileId)) ?? [:]
        return idsByParent.mapValues { ids in
            ids.compactMap { id -> ChildNoteSummary? in
                guard let cached = notes[id] else { return nil }
                return ChildNoteSummary(
                    noteId: id,
                    title: cached.readableTitle,
                    isProtected: cached.isProtected,
                    type: NoteType(serverType: cached.noteType),
                    iconClass: attributes[id]?.first { $0.type == "label" && $0.name == "iconClass" }?.value,
                    childCount: visible((grandchildren[id] ?? []).map(\.noteId)).count
                )
            }
        }
    }

    /// The same from the server, in two batched loads (the parents, then their children). Nil offline, without a
    /// client, or when none of the parents could be loaded.
    func serverChildSummaries(ofParents parentIds: [String]) async -> [String: [ChildNoteSummary]]? {
        guard let client, isOnline, let profileId = serverProfileId, !parentIds.isEmpty else { return nil }
        let hidden = TriliumSharing.hiddenSystemChildNoteIds
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
        func visible(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.filter { !hidden.contains($0) && !ghosts.contains($0) && seen.insert($0).inserted }
        }
        let parents = await fetchNotesBatched(parentIds, client: client).filter { !$0.isDeleted }
        guard !parents.isEmpty else { return nil }
        var idsByParent: [String: [String]] = [:]
        for parent in parents {
            idsByParent[parent.noteId] = visible(parent.childNoteIds)
        }
        var childIds: [String] = []
        var queued = Set<String>()
        for id in idsByParent.values.joined() where queued.insert(id).inserted { childIds.append(id) }
        let children = Dictionary(
            await fetchNotesBatched(childIds, client: client).filter { !$0.isDeleted }.map { ($0.noteId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return idsByParent.mapValues { ids in
            ids.compactMap { id -> ChildNoteSummary? in
                guard let response = children[id] else { return nil }
                return ChildNoteSummary(
                    noteId: id,
                    title: response.title,
                    isProtected: response.isProtected,
                    type: NoteType(serverType: response.type),
                    iconClass: response.attributes.first { $0.type == "label" && $0.name == "iconClass" }?.value,
                    childCount: visible(response.childNoteIds).count
                )
            }
        }
    }

    private func applySeedChildMetadataMerge() {
        guard let seed = seedChildSummaries, !seed.isEmpty else { return }
        // A cached child list can name a note twice; `uniqueKeysWithValues` would trap on it.
        let byId = Dictionary(seed.map { ($0.noteId, $0) }, uniquingKeysWith: { first, _ in first })
        let placeholder = String(localized: "Sub-note", comment: "Child row title when this note is not in the local database yet (offline or not synced)")
        childNotes = childNotes.map { row in
            guard let s = byId[row.noteId] else { return row }
            let trimmed = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let useSeedTitle = trimmed.isEmpty || row.title == placeholder
            let title = useSeedTitle ? s.title : row.title
            return ChildNoteSummary(
                noteId: row.noteId,
                title: title,
                isProtected: row.isProtected,
                type: row.type,
                iconClass: s.iconClass ?? row.iconClass,
                childCount: max(row.childCount, s.childCount)
            )
        }
    }

    private func loadChildNotesFromCache(childNoteIds: [String]) {
        guard let profileId = self.serverProfileId else { return }
        guard !childNoteIds.isEmpty else {
            self.childNotes = []
            return
        }
        var results: [ChildNoteSummary] = []
        for childId in childNoteIds {
            if GhostNoteTracker.shared.contains(childId, serverProfileId: profileId) {
                continue
            }
            guard let cached = try? self.persistence.fetchCachedNote(id: childId, serverProfileId: profileId) else {
                continue
            }
            results.append(childSummaryFromCachedNote(cached, profileId: profileId))
        }
        self.childNotes = results
        geoMapDetectionTick &+= 1
    }

    /// True if any direct child has a `#geolocation` label in SwiftData (map pins). Used when the server reports
    /// `type=book` with an empty body but the note is a geographic map in Trilium desktop.
    func cachedAnyChildHasGeolocationLabel() -> Bool {
        guard let profileId = serverProfileId else { return false }
        for childId in resolvedChildNoteIdsForDetail() {
            guard let attrs = try? persistence.fetchCachedAttributes(noteId: childId, serverProfileId: profileId) else { continue }
            if attrs.contains(where: { $0.type == "label" && $0.name == "geolocation" }) {
                return true
            }
        }
        return false
    }

    /// The map's labels that decide which notes under it it draws (`#includeArchived`, `#maxNestingDepth`), read
    /// the way Trilium reads them, inherited and template labels included.
    private func subtreeOptions(rootNoteId: String, resolver: TriliumLabelResolver) -> GeoMapSubtree.Options {
        GeoMapSubtree.Options(
            includeArchived: CollectionNoteModels.isTruthyLabel(resolver.value(of: "includeArchived", noteId: rootNoteId)),
            maxDepth: CollectionNoteModels.maxNestingDepth(label: resolver.value(of: "maxNestingDepth", noteId: rootNoteId))
        )
    }

    /// What was read of a note's subtree from SwiftData.
    private struct CachedSubtree {
        var notes: [String: CachedNote] = [:]
        var attributes: [String: [AttributeItem]] = [:]
        var children: [String: [String]] = [:]
        var contexts: [String: TriliumLabelResolver.NoteContext] = [:]
    }

    /// The subtree under `rootId` within `options`, read a level at a time in batched queries.
    private func cachedSubtree(
        rootId: String,
        rootChildren: [String],
        options: GeoMapSubtree.Options,
        profileId: String
    ) -> CachedSubtree {
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
        let limit = GeoMapSubtree.noteLimit
        var notes: [String: CachedNote] = [:]
        var attributes: [String: [AttributeItem]] = [:]
        var children: [String: [String]] = [rootId: rootChildren]
        var parents: [String: [String]] = [:]
        var queued: Set<String> = [rootId]
        var level = children[rootId] ?? []
        for id in level { parents[id, default: []].append(rootId) }
        var depth = 0
        while !level.isEmpty, notes.count < limit {
            let wanted = Array(level.filter { queued.insert($0).inserted }.prefix(limit - notes.count))
            guard !wanted.isEmpty else { break }
            let rows = (try? persistence.fetchCachedNotes(ids: wanted, serverProfileId: profileId)) ?? [:]
            let attributeRows = (try? persistence.fetchCachedAttributesByNote(noteIds: Array(rows.keys), serverProfileId: profileId)) ?? [:]
            notes.merge(rows) { first, _ in first }
            for id in rows.keys {
                attributes[id] = (attributeRows[id] ?? []).map { row in
                    AttributeItem(
                        attributeId: row.attributeId,
                        noteId: row.noteId,
                        type: AttributeItem.AttributeKind(rawValue: row.type) ?? .label,
                        name: row.name,
                        value: row.value,
                        position: row.position,
                        isInheritable: row.isInheritable
                    )
                }
            }
            guard options.descends(below: depth) else { break }
            // An archived folder's notes are left out anyway, so they aren't read.
            let open = wanted.filter {
                rows[$0] != nil && (options.includeArchived || !Self.hasOwnArchivedLabel(attributes[$0] ?? []))
            }
            let branches = (try? persistence.fetchCachedChildBranchesByParent(parentNoteIds: open, serverProfileId: profileId)) ?? [:]
            var next: [String] = []
            for parentId in open {
                var seen = Set<String>()
                let ids = (branches[parentId] ?? []).map(\.noteId).filter { !ghosts.contains($0) && seen.insert($0).inserted }
                children[parentId] = ids
                for id in ids { parents[id, default: []].append(parentId) }
                next += ids
            }
            level = next
            depth += 1
        }

        var contexts: [String: TriliumLabelResolver.NoteContext] = [:]
        for (id, row) in notes {
            var parentIds = row.parentNoteIds
            for parentId in parents[id] ?? [] where !parentIds.contains(parentId) { parentIds.append(parentId) }
            contexts[id] = TriliumLabelResolver.NoteContext(attributes: attributes[id] ?? [], parentNoteIds: parentIds)
        }
        return CachedSubtree(notes: notes, attributes: attributes, children: children, contexts: contexts)
    }

    /// The subtree under `rootId` within `options`, loaded a level at a time in batches.
    private func serverSubtree(
        rootId: String,
        firstLevel: [String],
        options: GeoMapSubtree.Options,
        client: any TriliumClientProtocol
    ) async -> [String: NoteResponse] {
        let limit = GeoMapSubtree.noteLimit
        var loaded: [String: NoteResponse] = [:]
        var queued: Set<String> = [rootId]
        var level = firstLevel
        var depth = 0
        while !level.isEmpty, loaded.count < limit {
            let wanted = Array(level.filter { queued.insert($0).inserted }.prefix(limit - loaded.count))
            guard !wanted.isEmpty else { break }
            for response in await fetchNotesBatched(wanted, client: client) where loaded[response.noteId] == nil {
                loaded[response.noteId] = response
            }
            guard options.descends(below: depth) else { break }
            // An archived folder's notes are left out anyway, so they aren't loaded.
            level = wanted.flatMap { id -> [String] in
                guard let response = loaded[id] else { return [] }
                let item = NoteItem(from: response)
                guard options.includeArchived || !Self.hasOwnArchivedLabel(item.attributes) else { return [] }
                return item.childNoteIds
            }
            depth += 1
        }
        return loaded
    }

    private static func hasOwnArchivedLabel(_ attributes: [AttributeItem]) -> Bool {
        attributes.contains { $0.type == .label && $0.name == "archived" }
    }

    /// Pins (`#geolocation`), shapes (`#geoShape`) and GPX tracks anywhere under the map, from SwiftData. Used
    /// offline or when the API is unavailable. The subtree is read a level at a time in batched queries, then walked
    /// in Trilium's order (see `GeoMapSubtree`).
    func geoMapLayersFromCache(space: GeoMapSpace = .geo) -> (pins: [GeoMapPin], shapes: [GeoMapShape], tracks: [GeoMapTrack]) {
        guard let profileId = serverProfileId else { return ([], [], []) }
        let mapId = noteId
        var contexts: [String: TriliumLabelResolver.NoteContext] = [:]
        if let map = note, map.noteId == mapId {
            contexts[mapId] = TriliumLabelResolver.NoteContext(attributes: map.attributes, parentNoteIds: map.parentNoteIds)
        }
        let options = subtreeOptions(rootNoteId: mapId, resolver: labelResolver(contexts: contexts))

        let tree = cachedSubtree(rootId: mapId, rootChildren: resolvedChildNoteIdsForDetail(), options: options, profileId: profileId)
        let notes = tree.notes
        let attributes = tree.attributes
        let children = tree.children
        contexts.merge(tree.contexts) { _, new in new }
        let resolver = labelResolver(contexts: contexts)
        let ordered = GeoMapSubtree.noteIds(
            mapNoteId: mapId,
            options: options,
            children: { id in id == mapId ? children[mapId] : (notes[id] == nil ? nil : children[id] ?? []) },
            isArchived: { resolver.value(of: "archived", noteId: $0) != nil }
        )
        geoMapSubtreeNoteIds = Set(ordered)

        var pins: [GeoMapPin] = []
        var shapes: [GeoMapShape] = []
        var tracks: [GeoMapTrack] = []
        for childId in ordered {
            guard let cached = notes[childId] else { continue }
            let attrs = attributes[childId] ?? []
            func label(_ name: String) -> String? {
                attrs.first { $0.type == .label && $0.name == name }?.value
            }
            let trimmedTitle = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmedTitle.isEmpty ? childId : trimmedTitle
            let color = attrs.first(where: { $0.type == .label && $0.name.caseInsensitiveCompare("color") == .orderedSame })?.value
            if let position = label(space.locationLabel), let (lat, lng) = space.parseLocation(position) {
                let iconClass = GeoMapMarkerIconClass.forNote(
                    type: cached.parsedType ?? .text,
                    mime: cached.mime,
                    iconClassLabel: label("iconClass"),
                    childNoteCount: cached.childNoteIds.count,
                    labelValue: { label($0) }
                )
                pins.append(GeoMapPin(noteId: childId, title: title, lat: lat, lng: lng, iconClass: iconClass, color: color))
            }
            if let value = label(space.shapeLabel),
               let shape = space.shape(noteId: childId, title: title, value: value, color: color) {
                shapes.append(shape)
            }
            // On an image a GPX note is a marker like any other: only a world map draws the file.
            if !space.isImage, cached.mime == GeoMapDisplaySettings.gpxMIME,
               let body = cached.readableContent,
               let xml = String(data: body, encoding: .utf8) {
                let iconClass = GeoMapMarkerIconClass.forNote(
                    type: cached.parsedType ?? .file,
                    mime: cached.mime,
                    iconClassLabel: label("iconClass"),
                    childNoteCount: cached.childNoteIds.count
                )
                if let track = GeoMapTrack.make(noteId: childId, title: title, gpxXML: xml, iconClass: iconClass, color: color) {
                    tracks.append(track)
                }
            }
        }
        return (pins, shapes, tracks)
    }

    /// Pins (`#geolocation`), shapes (`#geoShape`) and GPX tracks anywhere under the map, from the server: the
    /// subtree is loaded a level at a time in batches (bodies only for tracks), then walked in Trilium's order (see
    /// `GeoMapSubtree`). Empty when there is no client or the app is offline.
    /// The picture an image map is drawn over, and the coordinate space its natural size makes. `fresh` asks the server
    /// even when the picture is on the device (the map's refresh button).
    func loadGeoMapImage(_ request: GeoMapImageRequest, fresh: Bool = false) async -> GeoMapImageState {
        let imageId = request.imageNoteId
        let profileId = serverProfileId ?? ""
        let onlineClient = isOnline ? client : nil
        var mime = (try? persistence.fetchCachedNotes(ids: [imageId], serverProfileId: profileId))?[imageId]?.mime
        if mime == nil, let onlineClient {
            mime = (try? await onlineClient.getNote(imageId))?.mime
        }
        // WebKit's image decoder for map textures refuses SVG, as Trilium's does.
        if mime?.lowercased() == "image/svg+xml" { return .unavailable(isSVG: true) }

        var bytes: Data?
        if fresh, let onlineClient, let body = try? await onlineClient.getNoteContent(imageId), body.isPlausibleInlineImagePayload {
            bytes = body
            try? persistence.cacheImageIfAllowed(
                entityId: imageId, entityType: "images", data: body, mime: mime ?? "image/png", sourceNoteId: noteId,
                parentNoteIds: parentNoteIdsForCache(noteId: noteId), serverProfileId: profileId, policy: cacheExclusion
            )
        }
        if bytes == nil { bytes = await loadImageBytes(routeType: "images", entityId: imageId) }
        // A map kept off this device doesn't have its picture stored, so it's fetched each time.
        if bytes == nil, let onlineClient { bytes = try? await onlineClient.getNoteContent(imageId) }

        guard let bytes else { return .unavailable(isSVG: false) }
        let decoded = await Task.detached(priority: .userInitiated) { GeoMapImageDecoder.decode(bytes) }.value
        guard let decoded,
              let space = GeoMapImageSpace(width: decoded.width, height: decoded.height, extent: request.extent)
        else { return .unavailable(isSVG: false) }
        let extent = request.extent.map { "\($0.left),\($0.top),\($0.right),\($0.bottom)" } ?? ""
        return .image(GeoMapImage(
            key: "\(imageId)|\(decoded.digest)|\(extent)|\(request.darkLabels)",
            dataURL: decoded.dataURL,
            space: space,
            darkLabels: request.darkLabels
        ))
    }

    func fetchGeoMapLayersFromServer(note: NoteItem, space: GeoMapSpace = .geo) async -> (pins: [GeoMapPin], shapes: [GeoMapShape], tracks: [GeoMapTrack]) {
        guard let client, isOnline else { return ([], [], []) }
        let mapId = note.noteId
        let map = (try? await client.getNote(mapId)).map { NoteItem(from: $0) } ?? note
        var contexts = [mapId: TriliumLabelResolver.NoteContext(attributes: map.attributes, parentNoteIds: map.parentNoteIds)]
        let options = subtreeOptions(rootNoteId: mapId, resolver: labelResolver(contexts: contexts))

        let loaded = await serverSubtree(rootId: mapId, firstLevel: map.childNoteIds, options: options, client: client)
            .mapValues { NoteItem(from: $0) }

        for (id, item) in loaded {
            contexts[id] = TriliumLabelResolver.NoteContext(attributes: item.attributes, parentNoteIds: item.parentNoteIds)
        }
        let resolver = labelResolver(contexts: contexts)
        let ordered = GeoMapSubtree.noteIds(
            mapNoteId: mapId,
            options: options,
            children: { id in id == mapId ? map.childNoteIds : loaded[id]?.childNoteIds },
            isArchived: { resolver.value(of: "archived", noteId: $0) != nil }
        )
        geoMapSubtreeNoteIds = Set(ordered)

        var pins: [GeoMapPin] = []
        var shapes: [GeoMapShape] = []
        var tracks: [GeoMapTrack] = []
        for childId in ordered {
            guard let childItem = loaded[childId] else { continue }
            if let shapeAttr = childItem.attributes.first(where: { $0.type == .label && $0.name == space.shapeLabel }),
               let shape = space.shape(
                   noteId: childId,
                   title: childItem.title,
                   value: shapeAttr.value,
                   color: childItem.colorLabelValue
               ) {
                shapes.append(shape)
            }
            if let positionAttr = childItem.attributes.first(where: { $0.type == .label && $0.name == space.locationLabel }) {
                if let (lat, lng) = space.parseLocation(positionAttr.value) {
                    pins.append(GeoMapPin(
                        noteId: childId,
                        title: childItem.title,
                        lat: lat,
                        lng: lng,
                        iconClass: GeoMapMarkerIconClass.forNoteItem(childItem),
                        color: childItem.colorLabelValue
                    ))
                }
            }
            if !space.isImage, childItem.mime == GeoMapDisplaySettings.gpxMIME,
               let content = try? await client.getNoteContent(childId),
               let xml = String(data: content, encoding: .utf8),
               let track = GeoMapTrack.make(
                   noteId: childId,
                   title: childItem.title,
                   gpxXML: xml,
                   iconClass: GeoMapMarkerIconClass.forNoteItem(childItem),
                   color: childItem.colorLabelValue
               ) {
                tracks.append(track)
            }
        }
        return (pins, shapes, tracks)
    }

    func importGeoMapGpxFile(data: Data, filename: String, parentNoteId: String) async throws -> GeoMapTrack {
        let baseName = filename
            .replacingOccurrences(of: ".gpx", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = baseName.isEmpty ? String(localized: "Track", comment: "Default GPX track title") : baseName
        guard let xml = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "GeoMap", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The GPX file cannot be read.", comment: "Geo map: importing a GPX track")])
        }
        guard GeoMapGPXParser.readTrackLines(from: xml).isEmpty == false else {
            throw NSError(domain: "GeoMap", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "There is no track in the GPX file.", comment: "Geo map: importing a GPX track")])
        }

        if let profileId = serverProfileId, client == nil || !isOnline {
            let (noteId, _) = try persistence.createOfflineChildNote(
                parentNoteId: parentNoteId,
                title: title,
                noteType: "file",
                mime: GeoMapDisplaySettings.gpxMIME,
                initialContent: xml,
                serverProfileId: profileId
            )
            guard let track = GeoMapTrack.make(
                noteId: noteId,
                title: title,
                gpxXML: xml,
                iconClass: nil,
                color: nil
            ) else {
                throw NSError(domain: "GeoMap", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "There is no track in the GPX file.", comment: "Geo map: importing a GPX track")])
            }
            return track
        }

        guard let client else {
            throw NSError(domain: "GeoMap", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "No server connection", comment: "Geo map: importing a GPX track")])
        }
        let response = try await client.createChildNoteWithContent(
            parentNoteId: parentNoteId,
            title: title,
            noteType: "file",
            mime: GeoMapDisplaySettings.gpxMIME,
            body: data,
            isProtected: serverProfileId.map {
                persistence.isNewNoteProtected(parentNoteId: parentNoteId, serverProfileId: $0)
            } ?? false
        )
        if let profileId = serverProfileId {
            try? persistence.cacheNoteIfAllowed(from: response.note, serverProfileId: profileId, policy: cacheExclusion)
            try? persistence.cacheBranchIfAllowed(
                from: response.branch,
                parentNoteIdsForNote: response.note.parentNoteIds,
                serverProfileId: profileId,
                policy: cacheExclusion
            )
            cacheNoteContentIfAllowed(response.note.noteId, content: data, profileId: profileId, response: response.note)
            try? persistence.commitBatch()
        }
        guard let track = GeoMapTrack.make(
            noteId: response.note.noteId,
            title: title,
            gpxXML: xml,
            iconClass: nil,
            color: nil
        ) else {
            throw NSError(domain: "GeoMap", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "There is no track in the GPX file.", comment: "Geo map: importing a GPX track")])
        }
        return track
    }

    func geoMapChildHTML(for noteId: String) async -> String? {
        if let profileId = serverProfileId,
           let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId),
           let data = cached.readableContent,
           let html = String(data: data, encoding: .utf8), !html.isEmpty {
            return html
        }
        guard let client, isOnline else { return nil }
        do {
            let content = try await client.getNoteContent(noteId)
            if let profileId = serverProfileId {
                try? persistence.cacheNoteContent(noteId, content: content, serverProfileId: profileId)
            }
            return String(data: content, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// When the parent is a semantic geo map (`geoMap` or `book` + `#viewType=geoMap`) with an empty body, child `#geolocation` may not be in SwiftData yet. Fetches a limited set of children so routing can recognize pins.
    /// Skips calendar roots — those are handled by CalendarNoteView.
    func prefetchChildNotesForGeoMapBookIfNeeded() async {
        guard let note, note.isSemanticGeoMap, !note.isCalendarRoot else { return }
        guard let client, isOnline, let profileId = serverProfileId else { return }
        let body = (contentString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.isEmpty else { return }
        let childIds = resolvedChildNoteIdsForDetail()
        let hasGeoChild = cachedAnyChildHasGeolocationLabel()
        guard !childIds.isEmpty, !hasGeoChild else { return }

        for childId in childIds.prefix(16) {
            do {
                let response = try await client.getNote(childId)
                persistNoteResponse(response, profileId: profileId)
            } catch {
            }
        }
        try? persistence.commitBatch()
        geoMapDetectionTick &+= 1
    }

    // MARK: - Kanban Board

    /// Group-by attribute from `#board:groupBy` (default `status`); a relation keeps its `~`.
    func kanbanGroupByAttributeName(for note: NoteItem) -> String {
        let raw = note.attributes.first(where: {
            $0.type == .label && $0.name.caseInsensitiveCompare("board:groupBy") == .orderedSame
        })?.value
        return KanbanBoardModels.GroupBy(raw).rawValue
    }

    /// Loads Kanban cards + `board.json` columns.
    /// When online, merges server children with cache so freshly queued offline cards (`ol_*`) still appear
    /// before `backgroundSyncPendingChanges` finishes flushing them.
    func loadKanbanBoard(for requestedNote: NoteItem) async -> KanbanBoardModels.BoardLoad {
        // The board's labels as last loaded here: a view holding an older copy still sees a grouping or setting
        // just changed from the board.
        let note = self.note?.noteId == requestedNote.noteId ? (self.note ?? requestedNote) : requestedNote
        let groupBy = KanbanBoardModels.GroupBy(kanbanGroupByAttributeName(for: note))
        let showArchived = KanbanBoardModels.showsArchived(note.attributes)
        let showInbox = KanbanBoardModels.showsInbox(note.attributes)
        let config = await loadBoardConfig(for: note)
        lastKanbanConfig = config
        let nestedInbox = config?.columns(forKey: kanbanColumnsKey(for: groupBy, config: config))?
            .first(where: { $0.value == KanbanBoardModels.inboxColumnValue })?.fields["nested"] == .bool(true)
        let cacheCards = kanbanCardsFromCache(groupBy: groupBy, showInbox: showInbox, nestedInbox: nestedInbox)
        var cards: [KanbanBoardModels.Card]
        if client != nil, isOnline {
            let serverCards = await fetchKanbanCardsFromServer(note: note, groupBy: groupBy, showInbox: showInbox, nestedInbox: nestedInbox)
            var byId: [String: KanbanBoardModels.Card] = [:]
            for card in serverCards { byId[card.noteId] = card }
            for card in cacheCards where byId[card.noteId] == nil {
                byId[card.noteId] = card
            }
            cards = Array(byId.values)
        } else {
            cards = cacheCards
        }

        // v0.106 "filter" narrows the board with a search. Offline, the board shows unfiltered.
        let filterQuery = config?.fields["filterQuery"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        var filterApplied = false
        if let filterQuery, !filterQuery.isEmpty, let client, isOnline,
           let matches = try? await client.searchNoteIds(query: filterQuery, ancestorNoteId: note.noteId) {
            let matching = Set(matches)
            cards = cards.filter { matching.contains($0.noteId) }
            filterApplied = true
        }

        let cardProperties = KanbanBoardModels.cardProperties(
            boardAttributes: note.attributes,
            settings: config?.fields["promotedAttributes"],
            groupBy: groupBy
        )
        let relationTitles = kanbanRelationTitles(for: cards)
        let stored = config?.columns(forKey: kanbanColumnsKey(for: groupBy, config: config))
        let boardSort = KanbanBoardModels.boardSort(note.attributes)
        var columns = KanbanBoardModels.buildColumns(
            storedColumns: stored,
            cards: cards,
            showInbox: showInbox,
            showArchived: showArchived,
            boardSort: boardSort,
            relationTitle: { relationTitles[$0] }
        )
        if groupBy.isRelation {
            columns = await titledRelationColumns(columns)
        }
        return KanbanBoardModels.BoardLoad(
            columns: columns,
            groupBy: groupBy.rawValue,
            columnWidth: note.attributes.first { $0.type == .label && $0.name == "board:columnWidth" }?.value,
            filterQuery: filterApplied ? filterQuery : nil,
            cardProperties: cardProperties,
            relationTitles: relationTitles,
            boardSort: boardSort,
            showsArchived: showArchived,
            groupingOptions: KanbanBoardModels.groupingOptions(boardAttributes: note.attributes, current: groupBy),
            hidesAddColumn: KanbanBoardModels.hidesAddColumn(note.attributes)
        )
    }

    /// Titles of the notes cards point at through relations, for property values and relation sort keys.
    private func kanbanRelationTitles(for cards: [KanbanBoardModels.Card]) -> [String: String] {
        guard let profileId = serverProfileId else { return [:] }
        var titles: [String: String] = [:]
        for targetId in Set(cards.flatMap { $0.relations.values }) {
            if let cached = try? persistence.fetchCachedNote(id: targetId, serverProfileId: profileId),
               !cached.readableTitle.isEmpty {
                titles[targetId] = cached.readableTitle
            }
        }
        return titles
    }

    /// Where `board.json` keeps the columns of `groupBy`. A per-grouping list is only written for servers that
    /// read one (v0.106+, or a config that already holds one); reading falls back to a legacy `columns` list.
    private func kanbanColumnsKey(for groupBy: KanbanBoardModels.GroupBy, config: KanbanBoardModels.BoardConfig?) -> String {
        let configHasGroupedLists = config?.fields.keys.contains(where: KanbanBoardModels.isGroupedColumnsKey) ?? false
        let perGroupingLists = configHasGroupedLists
            || TriliumServerCompatibility.supportsBoardOverhaul(appState.serverAppInfo)
        return groupBy.columnsKey(perGroupingLists: perGroupingLists)
    }

    /// A relation grouping's column values are note ids; show the target notes' titles.
    private func titledRelationColumns(_ columns: [KanbanBoardModels.Column]) async -> [KanbanBoardModels.Column] {
        var titled = columns
        for index in titled.indices where !titled[index].isInbox && titled[index].title == nil {
            let targetId = titled[index].value
            if let profileId = serverProfileId,
               let cached = try? persistence.fetchCachedNote(id: targetId, serverProfileId: profileId),
               !cached.readableTitle.isEmpty {
                titled[index].title = cached.readableTitle
            } else if let client, isOnline, let target = try? await client.getNote(targetId) {
                titled[index].title = target.title
            }
        }
        return titled
    }

    func kanbanCardsFromCache(groupBy: KanbanBoardModels.GroupBy, showInbox: Bool, nestedInbox: Bool = false) -> [KanbanBoardModels.Card] {
        guard let profileId = serverProfileId else { return [] }
        let boardId = noteId
        var contexts: [String: TriliumLabelResolver.NoteContext] = [:]
        if let board = note, board.noteId == boardId {
            contexts[boardId] = TriliumLabelResolver.NoteContext(attributes: board.attributes, parentNoteIds: board.parentNoteIds)
        }
        let options = subtreeOptions(rootNoteId: boardId, resolver: labelResolver(contexts: contexts))
        let direct = resolvedChildNoteIdsForDetail()
        let tree = cachedSubtree(rootId: boardId, rootChildren: direct, options: options, profileId: profileId)
        contexts.merge(tree.contexts) { _, new in new }
        let resolver = labelResolver(contexts: contexts)
        let candidates = KanbanBoardModels.subtreeCandidates(
            boardNoteId: boardId,
            options: options,
            children: { id in id == boardId ? direct : (tree.notes[id] == nil ? nil : tree.children[id] ?? []) },
            isArchived: { resolver.value(of: "archived", noteId: $0) != nil },
            isSearch: { tree.notes[$0]?.noteType == NoteType.search.rawValue }
        )

        var cards: [KanbanBoardModels.Card] = []
        for (index, candidate) in candidates.enumerated() {
            let childId = candidate.noteId
            guard let cached = tree.notes[childId] else { continue }
            let attrs = tree.attributes[childId] ?? []
            guard !KanbanBoardModels.isTemplate(attrs),
                  let column = KanbanBoardModels.cardColumn(attributes: attrs, groupBy: groupBy, showInbox: showInbox, nestedInbox: nestedInbox, depth: candidate.depth)
            else { continue }
            let branch = try? persistence.fetchCachedBranch(noteId: childId, parentNoteId: candidate.parentNoteId, serverProfileId: profileId)
            let branchId = branch?.branchId ?? ""
            let trimmedTitle = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let icon = persistence.tabRowIconContext(
                noteId: childId,
                fallbackNoteType: cached.noteType,
                serverProfileId: profileId
            )
            let maps = KanbanBoardModels.Card.attributeMaps(attrs)
            cards.append(KanbanBoardModels.Card(
                noteId: childId,
                branchId: branchId,
                title: trimmedTitle.isEmpty ? childId : trimmedTitle,
                columnValue: column,
                notePosition: index,
                iconClass: icon.iconClass,
                fallbackNoteType: icon.fallbackNoteType,
                colorLabel: persistence.cachedNoteColorLabel(noteId: childId, serverProfileId: profileId),
                labels: maps.labels,
                relations: maps.relations,
                parentNoteCount: max(1, cached.parentNoteIds.count),
                parentNoteId: candidate.depth == 0 ? nil : candidate.parentNoteId
            ))
        }
        return cards
    }

    func fetchKanbanCardsFromServer(
        note: NoteItem,
        groupBy: KanbanBoardModels.GroupBy,
        showInbox: Bool,
        nestedInbox: Bool = false
    ) async -> [KanbanBoardModels.Card] {
        guard let client, isOnline else { return [] }
        var cards: [KanbanBoardModels.Card] = []
        do {
            let (parentResp, liveBranches) = try await client.getNoteWithBranches(note.noteId)
            if let profileId = serverProfileId {
                persistNoteResponse(parentResp, profileId: profileId)
                for branch in liveBranches {
                    try? persistence.cacheBranchIfAllowed(
                        from: branch,
                        parentNoteIdsForNote: [note.noteId],
                        serverProfileId: profileId,
                        policy: cacheExclusion
                    )
                }
                try? persistence.commitBatch()
            }
            let board = NoteItem(from: parentResp)
            let boardId = note.noteId
            let orderedBranches = liveBranches.sorted(by: { $0.notePosition < $1.notePosition })
            let direct = orderedBranches.map(\.noteId)
            var contexts = [boardId: TriliumLabelResolver.NoteContext(attributes: board.attributes, parentNoteIds: board.parentNoteIds)]
            let options = subtreeOptions(rootNoteId: boardId, resolver: labelResolver(contexts: contexts))
            // Cards load in batches (one tree/load, plus one metadata call on Trilium 0.106+) rather than a request per card.
            let responses = await serverSubtree(rootId: boardId, firstLevel: direct, options: options, client: client)
            let loaded = responses.mapValues { NoteItem(from: $0) }
            for (id, item) in loaded {
                contexts[id] = TriliumLabelResolver.NoteContext(attributes: item.attributes, parentNoteIds: item.parentNoteIds)
            }
            let resolver = labelResolver(contexts: contexts)
            let candidates = KanbanBoardModels.subtreeCandidates(
                boardNoteId: boardId,
                options: options,
                children: { id in id == boardId ? direct : loaded[id]?.childNoteIds },
                isArchived: { resolver.value(of: "archived", noteId: $0) != nil },
                isSearch: { loaded[$0]?.type == .search }
            )
            let directBranches = Dictionary(orderedBranches.map { ($0.noteId, $0) }, uniquingKeysWith: { first, _ in first })
            for (index, candidate) in candidates.enumerated() {
                guard let childResp = responses[candidate.noteId], let childItem = loaded[candidate.noteId] else { continue }
                if let profileId = serverProfileId {
                    persistNoteResponse(childResp, profileId: profileId)
                }
                guard !KanbanBoardModels.isTemplate(childItem.attributes),
                      let column = KanbanBoardModels.cardColumn(attributes: childItem.attributes, groupBy: groupBy, showInbox: showInbox, nestedInbox: nestedInbox, depth: candidate.depth)
                else { continue }
                let maps = KanbanBoardModels.Card.attributeMaps(childItem.attributes)
                cards.append(KanbanBoardModels.Card(
                    noteId: childItem.noteId,
                    // Trilium's branch ids are `parent_note`; the board's own children come with theirs.
                    branchId: directBranches[candidate.noteId]?.branchId ?? "\(candidate.parentNoteId)_\(candidate.noteId)",
                    title: childItem.title,
                    columnValue: column,
                    notePosition: index,
                    iconClass: effectiveIconClass(for: childItem),
                    fallbackNoteType: childItem.iconFallbackNoteType,
                    colorLabel: childItem.colorLabelValue,
                    creationDate: childResp.utcDateCreated,
                    labels: maps.labels,
                    relations: maps.relations,
                    parentNoteCount: max(1, childResp.parentNoteIds.count),
                    parentNoteId: candidate.depth == 0 ? nil : candidate.parentNoteId
                ))
            }
            try? persistence.commitBatch()
        } catch {
            Log.api.error("fetchKanbanCardsFromServer failed: \(error)")
            return kanbanCardsFromCache(groupBy: groupBy, showInbox: showInbox, nestedInbox: nestedInbox)
        }
        return cards
    }

    func loadBoardConfig(for note: NoteItem) async -> KanbanBoardModels.BoardConfig? {
        if let client, isOnline {
            do {
                let attachments = try await client.getNoteAttachments(note.noteId)
                self.attachments = attachments.map(AttachmentItem.init)
                if let att = attachments.first(where: { $0.title == KanbanBoardModels.boardConfigAttachmentTitle }) {
                    let data = try await client.getAttachmentContent(att.attachmentId)
                    return KanbanBoardModels.decodeBoardConfig(from: data)
                }
            } catch {
                Log.api.debug("loadBoardConfig online failed: \(error)")
            }
        }
        if let att = attachments.first(where: { $0.title == KanbanBoardModels.boardConfigAttachmentTitle }),
           let client {
            if let data = try? await client.getAttachmentContent(att.attachmentId) {
                return KanbanBoardModels.decodeBoardConfig(from: data)
            }
        }
        return nil
    }

    /// The server's current `board.json` for a save, so the save builds on what the web client last wrote.
    /// Throws when it cannot be read, rather than letting a save replace a config it never saw;
    /// `nil` means the board has no `board.json` yet.
    private func fetchBoardConfigForSave(boardNoteId: String) async throws -> KanbanBoardModels.BoardConfig? {
        guard let client else { throw APIError.unauthorized }
        let attachments = try await client.getNoteAttachments(boardNoteId)
        self.attachments = attachments.map(AttachmentItem.init)
        guard let att = attachments.first(where: { $0.title == KanbanBoardModels.boardConfigAttachmentTitle }) else {
            return nil
        }
        let data = try await client.getAttachmentContent(att.attachmentId)
        guard let config = KanbanBoardModels.decodeBoardConfig(from: data) else {
            throw APIError.decodingFailed(String(localized: "The board's configuration could not be read.", comment: "Kanban unreadable board.json"))
        }
        return config
    }

    /// Persists `board.json` (create or replace content). Online-only.
    @discardableResult
    func saveBoardConfig(_ config: KanbanBoardModels.BoardConfig) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to edit board columns.", comment: "Kanban offline column edit")
            showSaveError = true
            return false
        }
        do {
            let data = try KanbanBoardModels.encodeBoardConfig(config)
            let existing = attachments.first {
                $0.title == KanbanBoardModels.boardConfigAttachmentTitle && $0.mime == "application/json"
            }
            if let existing {
                try await client.uploadAttachmentContent(existing.attachmentId, data: data, contentType: "application/json")
            } else {
                // The server stores `content` as sent, so the JSON goes as text (not base64).
                let request = CreateAttachmentRequest(
                    ownerId: noteId,
                    role: "viewConfig",
                    mime: "application/json",
                    title: KanbanBoardModels.boardConfigAttachmentTitle,
                    content: String(decoding: data, as: UTF8.self),
                    position: 0
                )
                _ = try await client.createAttachment(request)
            }
            await loadAttachments()
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("saveBoardConfig failed: \(error)")
            return false
        }
    }

    /// Saves the board's shown columns in `shownOrder` (add, delete, reorder), keeping every other
    /// `board.json` key and column field (icons, colours, limits, archived columns, other groupings). Online-only.
    @discardableResult
    func saveKanbanColumns(shownOrder: [String], for note: NoteItem, groupBy rawGroupBy: String) async -> Bool {
        guard client != nil, isOnline else {
            saveError = String(localized: "Connect to the server to edit board columns.", comment: "Kanban offline column edit")
            showSaveError = true
            return false
        }
        let groupBy = KanbanBoardModels.GroupBy(rawGroupBy)
        let config: KanbanBoardModels.BoardConfig
        do {
            config = try await fetchBoardConfigForSave(boardNoteId: note.noteId) ?? KanbanBoardModels.BoardConfig()
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("saveKanbanColumns: reading board.json failed: \(error)")
            return false
        }
        let key = kanbanColumnsKey(for: groupBy, config: config)
        let columns = KanbanBoardModels.reorderedColumns(
            stored: config.columns(forKey: key) ?? [],
            shownOrder: shownOrder,
            showInbox: KanbanBoardModels.showsInbox(currentBoardAttributes(note)),
            showArchived: KanbanBoardModels.showsArchived(currentBoardAttributes(note)),
            makeColumnId: KanbanBoardModels.makeColumnId
        )
        return await saveBoardConfig(config.settingColumns(columns, forKey: key))
    }

    /// Writes fields onto one stored column in `board.json` (collapse flags, sort), keeping everything else; a field
    /// patched to `nil` or `false` is removed. Returns `false` without an alert while offline, so the caller decides
    /// whether the change lasts for the session or needs the server.
    @discardableResult
    func saveKanbanColumnFields(
        value: String,
        patch: [String: JSONValue?],
        for note: NoteItem,
        groupBy rawGroupBy: String,
        shownOrder: [String]
    ) async -> Bool {
        guard client != nil, isOnline else { return false }
        let groupBy = KanbanBoardModels.GroupBy(rawGroupBy)
        let config: KanbanBoardModels.BoardConfig
        do {
            config = try await fetchBoardConfigForSave(boardNoteId: note.noteId) ?? KanbanBoardModels.BoardConfig()
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("saveKanbanColumnFields: reading board.json failed: \(error)")
            return false
        }
        let key = kanbanColumnsKey(for: groupBy, config: config)
        let columns = KanbanBoardModels.patchingColumn(
            value,
            with: patch,
            stored: config.columns(forKey: key) ?? [],
            shownOrder: shownOrder
        )
        return await saveBoardConfig(config.settingColumns(columns, forKey: key))
    }

    /// Puts an existing note on the board as a card in `column`: clones it under the board (unless it is already
    /// there), then sets its grouping value like a card move. The grouping attribute is the note's own, so its
    /// other clones carry it too. Online-only.
    @discardableResult
    func addExistingNoteAsKanbanCard(noteId cardNoteId: String, column: String, groupBy rawGroupBy: String) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to add notes to the board.", comment: "Kanban offline add existing note")
            showSaveError = true
            return false
        }
        guard cardNoteId != noteId else { return false }
        do {
            let (_, boardBranches) = try await client.getNoteWithBranches(noteId)
            if !boardBranches.contains(where: { $0.noteId == cardNoteId }) {
                let result = try await client.cloneNote(cardNoteId, toParentNoteId: noteId)
                guard result.success else {
                    saveError = result.message ?? String(
                        localized: "The note could not be added to the board.",
                        comment: "Kanban add existing note refused by server"
                    )
                    showSaveError = true
                    return false
                }
            }
            if let profileId = serverProfileId {
                let (_, liveBranches) = try await client.getNoteWithBranches(noteId)
                for branch in liveBranches where branch.noteId == cardNoteId {
                    try? persistence.cacheBranchIfAllowed(
                        from: branch,
                        parentNoteIdsForNote: [noteId],
                        serverProfileId: profileId,
                        policy: cacheExclusion
                    )
                }
                try? persistence.commitBatch()
            }
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("addExistingNoteAsKanbanCard failed: \(error)")
            return false
        }
        // Sets (or, for the inbox, clears) the grouping value and refreshes the cached note and its parents.
        guard await moveKanbanCard(noteId: cardNoteId, toColumn: column, groupBy: rawGroupBy) else { return false }
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        return true
    }

    /// Takes a card off the board. By default only the board's branch goes, so the note stays wherever else it is
    /// cloned (with no other parent, the note itself is deleted, as in the tree). `alsoRemoveClones` deletes the note
    /// everywhere. Online-only.
    @discardableResult
    func deleteKanbanCard(noteId cardNoteId: String, branchId: String, alsoRemoveClones: Bool, under parentNoteId: String? = nil) async -> Bool {
        guard passesProtectedDeleteGuard([cardNoteId]) else { return false }
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to delete cards.", comment: "Kanban offline delete card")
            showSaveError = true
            return false
        }
        do {
            if alsoRemoveClones {
                try await client.deleteNote(cardNoteId, eraseNotes: false)
                if let profileId = serverProfileId {
                    GhostNoteTracker.shared.add(cardNoteId, serverProfileId: profileId)
                    persistence.removeFavoritesForCachedSubtree(rootNoteId: cardNoteId, serverProfileId: profileId)
                    persistence.closeOpenNoteTabs(forDeletedNoteId: cardNoteId, serverProfileId: profileId)
                    try? persistence.deleteCachedNotes(noteIds: [cardNoteId], serverProfileId: profileId)
                }
            } else {
                var resolvedBranchId = branchId
                if resolvedBranchId.isEmpty {
                    resolvedBranchId = try await client.branchId(fromParentNoteId: parentNoteId ?? noteId, toChildNoteId: cardNoteId) ?? ""
                }
                guard !resolvedBranchId.isEmpty else { throw APIError.notFound(cardNoteId) }
                try await client.deleteBranchWithNoProgressTask(resolvedBranchId)
                forgetRemovedKanbanCardBranch(noteId: cardNoteId, branchId: resolvedBranchId, under: parentNoteId)
            }
            NotificationCenter.default.post(name: .noteDeleted, object: nil, userInfo: ["noteId": cardNoteId])
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("deleteKanbanCard failed: \(error)")
            return false
        }
    }

    /// Takes several cards off the board as `deleteKanbanCard` does, without `alsoRemoveClones`. Trilium 0.106+
    /// removes them in one `POST /api/delete-notes`, so all go or none; older servers take one request per card.
    /// Stops at the first failure. Online-only.
    @discardableResult
    func deleteKanbanCards(_ cards: [(noteId: String, branchId: String)]) async -> Bool {
        guard passesProtectedDeleteGuard(cards.map(\.noteId)) else { return false }
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to delete cards.", comment: "Kanban offline delete card")
            showSaveError = true
            return false
        }
        let canSendAtOnce = cards.count > 1
            && cards.allSatisfy { !$0.branchId.isEmpty }
            && TriliumServerCompatibility.supportsBulkNoteDeletion(appState.serverAppInfo)
        guard canSendAtOnce else {
            for card in cards {
                guard await deleteKanbanCard(noteId: card.noteId, branchId: card.branchId, alsoRemoveClones: false) else { return false }
            }
            return true
        }
        do {
            try await client.deleteNotes(
                branchIds: cards.map(\.branchId),
                deleteAllClones: false,
                eraseNotes: false,
                totalCount: nil,
                taskId: "no-progress-reporting"
            )
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("deleteKanbanCards failed: \(error)")
            return false
        }
        for card in cards {
            forgetRemovedKanbanCardBranch(noteId: card.noteId, branchId: card.branchId)
            NotificationCenter.default.post(name: .noteDeleted, object: nil, userInfo: ["noteId": card.noteId])
        }
        return true
    }

    /// Cache cleanup once the board's branch of a card is gone on the server.
    private func forgetRemovedKanbanCardBranch(noteId cardNoteId: String, branchId: String, under parentNoteId: String? = nil) {
        guard let profileId = serverProfileId else { return }
        let parentId = parentNoteId ?? noteId
        // Without another parent, Trilium deleted the note with its last branch, so its tabs close too.
        let otherParents = ((try? persistence.fetchCachedNote(id: cardNoteId, serverProfileId: profileId))?.parentNoteIds ?? [])
            .filter { $0 != parentId }
        if otherParents.isEmpty {
            persistence.closeOpenNoteTabs(forDeletedNoteId: cardNoteId, serverProfileId: profileId)
        }
        try? persistence.deleteCachedBranchAndReconcilePlacement(
            branchId: branchId,
            noteId: cardNoteId,
            parentNoteId: parentId,
            serverProfileId: profileId,
            hiddenNoteIds: []
        )
    }

    /// Moves a card to another column by rewriting its group-by label or relation (delete + create).
    /// Moving to the inbox only removes it. Online-only.
    @discardableResult
    func moveKanbanCard(noteId cardNoteId: String, toColumn: String, groupBy rawGroupBy: String) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to move cards.", comment: "Kanban offline move")
            showSaveError = true
            return false
        }
        let groupBy = KanbanBoardModels.GroupBy(rawGroupBy)
        let attributeKind: AttributeItem.AttributeKind = groupBy.isRelation ? .relation : .label
        do {
            let noteResp = try await client.getNote(cardNoteId)
            let item = NoteItem(from: noteResp)
            for existing in item.attributes where
                existing.type == attributeKind && existing.name.caseInsensitiveCompare(groupBy.name) == .orderedSame {
                try await client.deleteAttribute(noteId: cardNoteId, attributeId: existing.attributeId)
            }
            if toColumn != KanbanBoardModels.inboxColumnValue {
                try await client.createAttribute(CreateAttributeRequest(
                    noteId: cardNoteId, type: groupBy.attributeType, name: groupBy.name,
                    value: toColumn, isInheritable: nil, position: nil
                ))
            }
            if let profileId = serverProfileId {
                persistNoteResponse(try await client.getNote(cardNoteId), profileId: profileId)
                try? persistence.commitBatch()
            }
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("moveKanbanCard failed: \(error)")
            return false
        }
    }

    /// Reorders a card among siblings under this board note. Online-only.
    @discardableResult
    func reorderKanbanCard(branchId: String, orderedSiblingBranchIds: [String]) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to reorder cards.", comment: "Kanban offline reorder")
            showSaveError = true
            return false
        }
        do {
            try await client.placeBranchInSiblingOrder(branchId, orderedSiblingBranchIds: orderedSiblingBranchIds)
            await loadChildNotes()
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            Log.api.error("reorderKanbanCard failed: \(error)")
            return false
        }
    }

    /// Creates a text card under this board with the group-by label or relation set (offline-queued).
    /// A card created in the inbox carries no grouping value.
    func createKanbanCard(title: String, column: String, groupBy rawGroupBy: String) async -> String? {
        guard let profileId = serverProfileId else { return nil }
        guard appState.isAuthenticated else {
            saveError = String(localized: "Sign in to create notes.", comment: "Error when creating child offline without session")
            showSaveError = true
            return nil
        }
        let groupBy = KanbanBoardModels.GroupBy(rawGroupBy)
        let resolvedTitle = NoteCreationTitle.resolved(from: title)
        // The board's card template (v0.106 "Board properties"): a note type, or a template note whose ~template the
        // server applies. The column label is still the card's own, so it survives the template.
        var noteType = NoteType.text
        var mime = "text/html"
        var initialAttributes = column == KanbanBoardModels.inboxColumnValue
            ? []
            : [NoteCreationAttribute(type: groupBy.attributeType, name: groupBy.name, value: column, applyAfterTemplate: true)]
        switch KanbanBoardModels.CardTemplate(config: lastKanbanConfig) {
        case .template(let templateNoteId)?:
            initialAttributes.append(NoteCreationAttribute(type: "relation", name: "template", value: templateNoteId))
        case .noteType(let type, let templateMime)?:
            if let known = NoteType(rawValue: type), known != .text, known != .unsupported {
                noteType = known
                mime = templateMime ?? known.creationMime
            }
        case nil:
            break
        }
        do {
            let (newId, _) = try persistence.createOfflineChildNote(
                parentNoteId: noteId,
                title: resolvedTitle,
                noteType: noteType.triliumStorageType,
                mime: mime,
                initialContent: noteType == .text ? "" : noteType.creationInitialContent,
                serverProfileId: profileId,
                initialAttributes: initialAttributes,
                useParentTitleTemplate: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            await loadChildNotes()
            // Flush immediately when online so the card lands on the server before the next board pull.
            if isOnline, client != nil {
                await appState.flushPendingLocalChangesIfPossible()
            } else {
                appState.backgroundSyncPendingChanges()
            }
            return newId
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return nil
        }
    }

    /// Renames a column and the grouping value on its cards. v0.106+ does it server-side in one transaction
    /// (cards, column definition and `board.json`); older servers get per-card rewrites, then the stored column
    /// is renamed in place so its other fields survive. Online-only.
    @discardableResult
    func renameKanbanColumn(
        from oldValue: String,
        to newValue: String,
        for note: NoteItem,
        groupBy rawGroupBy: String,
        cards: [KanbanBoardModels.Card],
        shownOrder: [String]
    ) async -> Bool {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != oldValue else { return false }
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to edit board columns.", comment: "Kanban offline column edit")
            showSaveError = true
            return false
        }
        let groupBy = KanbanBoardModels.GroupBy(rawGroupBy)
        if TriliumServerCompatibility.supportsBoardOverhaul(appState.serverAppInfo) {
            do {
                try await client.renameBoardColumn(
                    boardNoteId: note.noteId,
                    request: RenameBoardColumnRequest(
                        attribute: groupBy.name,
                        isRelation: groupBy.isRelation,
                        oldValue: oldValue,
                        newValue: trimmed
                    )
                )
                await loadAttachments()
                return true
            } catch {
                saveError = APIError.from(error).localizedDescription
                showSaveError = true
                Log.api.error("renameKanbanColumn failed: \(error)")
                return false
            }
        }

        for card in cards where card.columnValue == oldValue {
            let ok = await moveKanbanCard(noteId: card.noteId, toColumn: trimmed, groupBy: rawGroupBy)
            if !ok { return false }
        }
        let config: KanbanBoardModels.BoardConfig
        do {
            config = try await fetchBoardConfigForSave(boardNoteId: note.noteId) ?? KanbanBoardModels.BoardConfig()
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
        let key = kanbanColumnsKey(for: groupBy, config: config)
        let renamedStored = (config.columns(forKey: key) ?? []).map { column in
            var column = column
            if column.value == oldValue { column.value = trimmed }
            return column
        }
        let columns = KanbanBoardModels.reorderedColumns(
            stored: renamedStored,
            shownOrder: shownOrder.map { $0 == oldValue ? trimmed : $0 },
            showInbox: KanbanBoardModels.showsInbox(currentBoardAttributes(note)),
            showArchived: KanbanBoardModels.showsArchived(currentBoardAttributes(note)),
            makeColumnId: KanbanBoardModels.makeColumnId
        )
        return await saveBoardConfig(config.settingColumns(columns, forKey: key))
    }

    // MARK: - Presentation

    /// Presentation themes the connected server can store and show (v0.106 added four).
    var availablePresentationThemes: [String] {
        PresentationModels.availableThemes(
            includeExtended: TriliumServerCompatibility.supportsExtendedPresentationThemes(appState.serverAppInfo)
        )
    }

    /// Loads horizontal slides (and nested vertical slides) for a presentation note.
    func loadPresentationSlides(for note: NoteItem) async -> (slides: [PresentationModels.Slide], theme: String) {
        let cachedTheme = Self.presentationThemeLabel(in: note.attributes)
        if client != nil, isOnline {
            let (slides, serverTheme) = await fetchPresentationSlidesFromServer(note: note)
            // The note the view was built with can predate a theme change; the server copy is current.
            return (slides, PresentationModels.normalizedTheme(serverTheme ?? cachedTheme))
        }
        return (await presentationSlidesFromCache(), PresentationModels.normalizedTheme(cachedTheme))
    }

    private static func presentationThemeLabel(in attributes: [AttributeItem]) -> String? {
        attributes.first(where: {
            $0.type == .label && $0.name.caseInsensitiveCompare("presentation:theme") == .orderedSame
        })?.value
    }

    func presentationSlidesFromCache() async -> [PresentationModels.Slide] {
        guard let profileId = serverProfileId else { return [] }
        var horizontal: [(noteId: String, branchId: String, title: String, html: String, background: String?)] = []
        var verticalByParent: [String: [(noteId: String, branchId: String, title: String, html: String, background: String?)]] = [:]
        var kinds: [String: PresentationModels.SlideKind] = [:]

        for childId in resolvedChildNoteIdsForDetail() {
            guard let cached = try? persistence.fetchCachedNote(id: childId, serverProfileId: profileId) else { continue }
            let attrs = ((try? persistence.fetchCachedAttributes(noteId: childId, serverProfileId: profileId)) ?? []).map { a in
                AttributeItem(
                    attributeId: a.attributeId,
                    noteId: a.noteId,
                    type: AttributeItem.AttributeKind(rawValue: a.type) ?? .label,
                    name: a.name,
                    value: a.value,
                    position: a.position,
                    isInheritable: a.isInheritable
                )
            }
            let background = attrs.first(where: {
                $0.type == .label && $0.name.caseInsensitiveCompare("slide:background") == .orderedSame
            })?.value
            kinds[childId] = Self.presentationSlideKind(type: cached.parsedType, attributes: attrs)
            let branch = try? persistence.fetchCachedBranch(noteId: childId, parentNoteId: noteId, serverProfileId: profileId)
            let html = cached.readableContent.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let trimmedTitle = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            horizontal.append((
                noteId: childId,
                branchId: branch?.branchId ?? "",
                title: trimmedTitle.isEmpty ? childId : trimmedTitle,
                html: html,
                background: background
            ))

            let grandIds = (try? persistence.fetchChildNoteIdsOrderedFromBranches(parentNoteId: childId, serverProfileId: profileId)) ?? []
            var vertical: [(noteId: String, branchId: String, title: String, html: String, background: String?)] = []
            for grandId in grandIds {
                guard let gCached = try? persistence.fetchCachedNote(id: grandId, serverProfileId: profileId) else { continue }
                let gAttrs = ((try? persistence.fetchCachedAttributes(noteId: grandId, serverProfileId: profileId)) ?? []).map { a in
                    AttributeItem(
                        attributeId: a.attributeId,
                        noteId: a.noteId,
                        type: AttributeItem.AttributeKind(rawValue: a.type) ?? .label,
                        name: a.name,
                        value: a.value,
                        position: a.position,
                        isInheritable: a.isInheritable
                    )
                }
                let gBg = gAttrs.first(where: {
                    $0.type == .label && $0.name.caseInsensitiveCompare("slide:background") == .orderedSame
                })?.value
                kinds[grandId] = Self.presentationSlideKind(type: gCached.parsedType, attributes: gAttrs)
                let gBranch = try? persistence.fetchCachedBranch(noteId: grandId, parentNoteId: childId, serverProfileId: profileId)
                let gHtml = gCached.readableContent.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let gTitle = gCached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                vertical.append((
                    noteId: grandId,
                    branchId: gBranch?.branchId ?? "",
                    title: gTitle.isEmpty ? grandId : gTitle,
                    html: gHtml,
                    background: gBg
                ))
            }
            if !vertical.isEmpty {
                verticalByParent[childId] = vertical
            }
        }
        return PresentationModels.buildSlides(horizontal: horizontal, verticalByParent: verticalByParent, kinds: kinds)
    }

    private static func presentationSlideKind(type: NoteType?, attributes: [AttributeItem]) -> PresentationModels.SlideKind {
        func label(_ name: String) -> String? {
            attributes.first { $0.type == .label && $0.name == name }?.value
        }
        let template = attributes.first { $0.type == .relation && $0.name == "template" }?.value
        return PresentationModels.slideKind(
            type: type,
            viewType: label("viewType") ?? template.flatMap { TriliumBuiltinTemplateLabels.viewType(ofTemplate: $0) },
            webViewSrc: label("webViewSrc")
        )
    }

    /// A note shown inside a presentation slide: the note and its children, without counting as a visit to it.
    func loadForSlide() async {
        loadFromCache()
        if isOnline, let client, let response = try? await client.getNote(noteId) {
            note = NoteItem(from: response)
        }
        await loadChildNotes()
    }

    /// Slides plus the presentation's `#presentation:theme` as the server has it (`nil` when the fetch fell back to cache).
    /// Slide notes and their vertical slides come from batched `tree/load`s (each entry carries its own child
    /// branches); bodies download a few at a time.
    func fetchPresentationSlidesFromServer(note: NoteItem) async -> (slides: [PresentationModels.Slide], theme: String?) {
        guard let client, isOnline else { return (await presentationSlidesFromCache(), nil) }
        typealias SlideRow = (noteId: String, branchId: String, title: String, html: String, background: String?)
        do {
            let (parentResp, liveBranches) = try await client.getNoteWithBranches(note.noteId)
            let serverTheme = Self.presentationThemeLabel(in: NoteItem(from: parentResp).attributes)
            let horizontalBranches = liveBranches.sorted(by: { $0.notePosition < $1.notePosition })
            let horizontalEntries = try await fetchTreeEntriesBatched(horizontalBranches.map(\.noteId), client: client)
            let verticalBranchesByParent = horizontalEntries.mapValues { entry in
                entry.childBranches.sorted(by: { $0.notePosition < $1.notePosition })
            }
            let verticalIds = horizontalBranches.flatMap { verticalBranchesByParent[$0.noteId]?.map(\.noteId) ?? [] }
            let verticalEntries = try await fetchTreeEntriesBatched(verticalIds, client: client)
            let slideNotes = horizontalEntries.merging(verticalEntries) { first, _ in first }.mapValues(\.note)
            let kinds = slideNotes.mapValues { response -> PresentationModels.SlideKind in
                let item = NoteItem(from: response)
                return PresentationModels.slideKind(
                    type: item.type,
                    viewType: item.resolvedViewTypeLabelValue,
                    webViewSrc: item.attributes.first { $0.type == .label && $0.name == "webViewSrc" }?.value
                )
            }
            // What a web page, board or table slide shows doesn't come from its body.
            let bodies = await fetchBodies(slideNotes.keys.filter { kinds[$0] == .content }, client: client)

            if let profileId = serverProfileId {
                persistNoteResponse(parentResp, profileId: profileId)
                for response in slideNotes.values {
                    persistNoteResponse(response, profileId: profileId)
                }
                let rules = cacheExclusion.snapshot(serverProfileId: profileId)
                var placements = horizontalBranches.map { ($0, note.noteId) }
                for branch in horizontalBranches {
                    placements += (verticalBranchesByParent[branch.noteId] ?? []).map { ($0, branch.noteId) }
                }
                let cachedBranches = (try? persistence.fetchCachedBranches(ids: placements.map(\.0.branchId), serverProfileId: profileId)) ?? [:]
                for (branch, parentId) in placements where !rules.isNoteExcludedFromCache(noteId: branch.noteId, parentNoteIds: [parentId]) {
                    persistence.upsertBranchForFullSync(branch, existing: cachedBranches[branch.branchId], serverProfileId: profileId)
                }
                for (noteId, data) in bodies where !data.isEmpty {
                    cacheNoteContentIfAllowed(noteId, content: data, profileId: profileId, utcDateModified: slideNotes[noteId]?.utcDateModified)
                }
                try? persistence.commitBatch()
            }

            func slideRow(_ branch: BranchResponse) -> SlideRow? {
                guard let response = slideNotes[branch.noteId] else { return nil }
                let item = NoteItem(from: response)
                let background = item.attributes.first(where: {
                    $0.type == .label && $0.name.caseInsensitiveCompare("slide:background") == .orderedSame
                })?.value
                let html = bodies[branch.noteId].flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return (noteId: item.noteId, branchId: branch.branchId, title: item.title, html: html, background: background)
            }
            var horizontal: [SlideRow] = []
            var verticalByParent: [String: [SlideRow]] = [:]
            for branch in horizontalBranches {
                guard let row = slideRow(branch) else { continue }
                horizontal.append(row)
                let vertical = (verticalBranchesByParent[branch.noteId] ?? []).compactMap(slideRow)
                if !vertical.isEmpty {
                    verticalByParent[branch.noteId] = vertical
                }
            }
            return (PresentationModels.buildSlides(horizontal: horizontal, verticalByParent: verticalByParent, kinds: kinds), serverTheme)
        } catch {
            Log.api.error("fetchPresentationSlidesFromServer failed: \(error)")
            return (await presentationSlidesFromCache(), nil)
        }
    }

    /// Batched `tree/load` entries (note plus its child branches) keyed by note id, 100 notes per request.
    func fetchTreeEntriesBatched(_ noteIds: [String], client: any TriliumClientProtocol) async throws -> [String: FullSyncTreeBatchEntry] {
        var entries: [String: FullSyncTreeBatchEntry] = [:]
        for chunk in noteIds.chunked(into: Self.noteBatchSize) {
            for entry in try await client.fullSyncFetchTreeBatch(noteIds: chunk) {
                entries[entry.note.noteId] = entry
            }
        }
        return entries
    }

    /// Note bodies, a few requests at a time; a body that fails is left out.
    func fetchBodies(_ noteIds: [String], client: any TriliumClientProtocol) async -> [String: Data] {
        await withTaskGroup(of: (String, Data?).self) { group in
            var bodies: [String: Data] = [:]
            var next = 0
            func startNext() {
                guard next < noteIds.count else { return }
                let id = noteIds[next]
                next += 1
                group.addTask { (id, try? await client.getNoteContent(id)) }
            }
            for _ in 0..<min(6, noteIds.count) { startNext() }
            for await (id, data) in group {
                if let data { bodies[id] = data }
                startNext()
            }
            return bodies
        }
    }

    func createPresentationSlide(title: String) async -> String? {
        guard let profileId = serverProfileId else { return nil }
        guard appState.isAuthenticated else {
            saveError = String(localized: "Sign in to create notes.", comment: "Error when creating child offline without session")
            showSaveError = true
            return nil
        }
        let resolvedTitle = NoteCreationTitle.resolved(from: title)
        do {
            let (newId, _) = try persistence.createOfflineChildNote(
                parentNoteId: noteId,
                title: resolvedTitle,
                noteType: "text",
                mime: "text/html",
                initialContent: "<p></p>",
                serverProfileId: profileId,
                initialAttributes: [
                    NoteCreationAttribute(type: "label", name: "slide", value: ""),
                ],
                useParentTitleTemplate: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            await loadChildNotes()
            appState.backgroundSyncPendingChanges()
            return newId
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return nil
        }
    }

    @discardableResult
    func reorderPresentationSlide(branchId: String, orderedSiblingBranchIds: [String]) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to reorder slides.", comment: "Presentation offline reorder")
            showSaveError = true
            return false
        }
        do {
            try await client.placeBranchInSiblingOrder(branchId, orderedSiblingBranchIds: orderedSiblingBranchIds)
            await loadChildNotes()
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    /// The board's labels as last loaded here (newer than a copy a view may hold).
    private func currentBoardAttributes(_ board: NoteItem) -> [AttributeItem] {
        self.note?.noteId == board.noteId ? (self.note?.attributes ?? board.attributes) : board.attributes
    }

    /// Switches the board's grouping: `#board:groupBy` holds it, and the default grouping is no label at all.
    @discardableResult
    func setKanbanGroupBy(_ value: String, for board: NoteItem) async -> Bool {
        let grouping = KanbanBoardModels.GroupBy(value)
        if grouping == .default {
            return await removeNoteLabel(noteId: board.noteId, name: "board:groupBy")
        }
        return await setNoteLabel(noteId: board.noteId, name: "board:groupBy", value: grouping.rawValue)
    }

    /// Removes a note's own label(s) named `name`. Online-only.
    @discardableResult
    func removeNoteLabel(noteId targetNoteId: String, name: String) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to update this label.", comment: "Label edit offline")
            showSaveError = true
            return false
        }
        do {
            let item = NoteItem(from: try await client.getNote(targetNoteId))
            for existing in item.attributes where existing.type == .label && existing.name.caseInsensitiveCompare(name) == .orderedSame {
                try await client.deleteAttribute(noteId: targetNoteId, attributeId: existing.attributeId)
            }
            await applyNoteAfterLabelWrite(try await client.getNote(targetNoteId))
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    /// Sets a label on a note: the value of its existing label changes in place (Trilium's own `setLabel`), so no
    /// read under way elsewhere (a sync's children refetch, the tree, another device) ever sees the note without it;
    /// a note without the label gets one. Online-only.
    @discardableResult
    func setNoteLabel(noteId targetNoteId: String, name: String, value: String) async -> Bool {
        guard let client, isOnline else {
            saveError = String(localized: "Connect to the server to update this label.", comment: "Label edit offline")
            showSaveError = true
            return false
        }
        do {
            let item = NoteItem(from: try await client.getNote(targetNoteId))
            let existing = item.attributes.filter {
                $0.type == .label && $0.name.caseInsensitiveCompare(name) == .orderedSame
            }
            if let first = existing.first {
                _ = try await client.updateNoteAttribute(UpdateNoteAttributeRequest(
                    noteId: targetNoteId, attributeId: first.attributeId, type: "label", name: first.name, value: value
                ))
                // Trilium reads the first label of a name; copies would keep answering for it.
                for duplicate in existing.dropFirst() {
                    try await client.deleteAttribute(noteId: targetNoteId, attributeId: duplicate.attributeId)
                }
            } else {
                try await client.createAttribute(CreateAttributeRequest(
                    noteId: targetNoteId, type: "label", name: name,
                    value: value, isInheritable: nil, position: nil
                ))
            }
            await applyNoteAfterLabelWrite(try await client.getNote(targetNoteId))
            return true
        } catch {
            saveError = APIError.from(error).localizedDescription
            showSaveError = true
            return false
        }
    }

    /// Whether another note's cached copy has an `#archived` label of its own.
    func isCachedNoteArchived(_ id: String) -> Bool {
        guard let profileId = serverProfileId else { return false }
        let cached = (try? persistence.fetchCachedAttributes(noteId: id, serverProfileId: profileId)) ?? []
        return cached.contains { $0.type == "label" && $0.name == NoteArchiving.labelName }
    }

    /// Turns a boolean label of the note on screen on or off as Trilium does: off removes the note's own label, and
    /// writes `false` over one it inherits.
    @discardableResult
    func setBooleanLabel(_ name: String, _ isOn: Bool) async -> Bool {
        guard let note, note.isLabelTruthy(name) != isOn else { return true }
        let inherits = note.inheritedAttributes.first { $0.type == .label && $0.name.caseInsensitiveCompare(name) == .orderedSame }
            .map { $0.value != "false" } ?? false
        if isOn != inherits { return await setNoteLabel(noteId: noteId, name: name, value: isOn ? "" : "false") }
        return await removeNoteLabel(noteId: noteId, name: name)
    }

    /// After a label write: the note on screen takes the server's answer at once, as the newest state (a refresh
    /// or children refetch that began earlier can't put the old labels back); another note just updates the cache.
    func applyNoteAfterLabelWrite(_ fresh: NoteResponse) async {
        guard let profileId = serverProfileId else {
            if fresh.noteId == noteId {
                note = NoteItem(from: fresh)
                noteMetadataGeneration &+= 1
            }
            return
        }
        if fresh.noteId == noteId {
            await applyServerNoteUpdate(fresh, profileId: profileId)
            return
        }
        persistNoteResponse(fresh, profileId: profileId)
        // A label just deleted would otherwise stay cached until the next sync.
        try? persistence.pruneCachedAttributes(
            noteId: fresh.noteId,
            keeping: Set(fresh.attributes.map(\.attributeId)),
            serverProfileId: profileId
        )
        try? persistence.commitBatch()
    }

    // MARK: - Cache Fallback

    private func hasUsableDisplayedBodyContent() -> Bool {
        !((contentString ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Fetches note metadata when `load()` has not run yet but we need to download the body.
    /// Routes through the shared metadata-refresh task so only one `getNote` runs even when
    /// `load()` and `loadContent()` race on an uncached note.
    private func ensureNoteMetadataIfNeeded() async {
        guard note == nil else { return }
        guard !noteId.isOfflineLocalNoteId, appState.isOnline, client != nil else { return }
        await startOrGetMetadataRefresh().value
    }

    private func loadFromCache() {
        guard let profileId = self.serverProfileId else {
            return
        }
        if let cachedNote = Self.cachedNoteItem(noteId: self.noteId, serverProfileId: profileId, persistence: persistence) {
            note = cachedNote
            isSharedPublicly = TriliumSharing.isPublishedUnderShareRoot(note: cachedNote)
        }
    }

    /// The note as last cached on this device, labels included (title color, icon), without its body.
    static func cachedNoteItem(
        noteId nid: String,
        serverProfileId profileId: String,
        persistence: PersistenceManager = .shared
    ) -> NoteItem? {
        guard let cached = try? persistence.fetchCachedNote(id: nid, serverProfileId: profileId) else { return nil }
        let cachedAttrs = (try? persistence.fetchCachedAttributes(noteId: nid, serverProfileId: profileId)) ?? []
        let attrs = cachedAttrs.map { a in
            AttributeItem(
                attributeId: a.attributeId,
                noteId: a.noteId,
                type: AttributeItem.AttributeKind(rawValue: a.type) ?? .label,
                name: a.name,
                value: a.value,
                position: a.position,
                isInheritable: a.isInheritable
            )
        }
        return NoteItem(
            noteId: cached.noteId,
            title: cached.readableTitle,
            type: NoteType(serverType: cached.noteType),
            mime: cached.mime,
            isProtected: cached.isProtected,
            dateCreated: "",
            dateModified: "",
            parentNoteIds: cached.parentNoteIds,
            childNoteIds: cached.childNoteIds,
            parentBranchIds: cached.parentBranchIds,
            childBranchIds: cached.childBranchIds,
            attributes: attrs,
            serverTypeName: cached.noteType
        )
    }

    /// Without a server answer (offline, or `getNote` failed) there's no `tree/load` to read inherited attributes
    /// from, so they come from cached ancestors and templates. Kept off the note-opening path: online, the server
    /// refresh brings them.
    private func fillInheritedAttributesFromCache() {
        guard let note, note.inheritedAttributes.isEmpty, let profileId = serverProfileId else { return }
        let inherited = TriliumAttributeInheritance.cachedInheritedAttributes(
            of: note.noteId,
            serverProfileId: profileId,
            persistence: persistence
        )
        guard !inherited.isEmpty else { return }
        var updated = note
        updated.inheritedAttributes = inherited
        self.note = updated
    }

    // MARK: - Sharing (Trilium /share)

    var isUpdatingShare = false
    /// Matches Trilium desktop: note is shared when it has a clone under `_share` (ancestor `_share`).
    var isSharedPublicly = false

    func shareURLForCurrentNote() -> URL? {
        guard let note, let base = externalServerBaseURL else { return nil }
        guard isSharedPublicly else { return nil }
        return TriliumSharing.publicShareURL(baseURL: base, note: note)
    }

    /// Updates `isSharedPublicly` from current `note` (fast path), the ancestry a server response carried, or the server.
    private func updateSharedPublicState(client: any TriliumClientProtocol, fromResponse response: NoteResponse? = nil) async {
        guard let note else {
            isSharedPublicly = false
            return
        }
        if TriliumSharing.isPublishedUnderShareRoot(note: note) {
            isSharedPublicly = true
            return
        }
        if let known = response?.hasShareAncestor {
            isSharedPublicly = known
            return
        }
        do {
            isSharedPublicly = try await TriliumSharing.noteHasShareAncestor(noteId: note.noteId, client: client)
        } catch {
            Log.api.debug("Share state update failed for \(note.noteId): \(error)")
            isSharedPublicly = false
        }
    }

    /// Toggles Trilium sharing: clone to `_share` or remove that branch (same as the web “Shared” switch).
    func setNoteSharing(enabled: Bool) async {
        guard let client, let note else {
            saveError = String(localized: "Cannot change sharing while offline.", comment: "Share toggle without client")
            showSaveError = true
            return
        }
        if note.isProtected || needsProtectedSession {
            saveError = String(localized: "Protected notes cannot be shared.", comment: "Share disabled for protected note")
            showSaveError = true
            return
        }
        if [TriliumSharing.shareRootNoteId, "_hidden", "root"].contains(note.noteId) || note.noteId.hasPrefix("_options") {
            saveError = String(localized: "This note cannot be shared.", comment: "Share disabled for system notes")
            showSaveError = true
            return
        }

        let previousSharing = isSharedPublicly
        isSharedPublicly = enabled
        isUpdatingShare = true
        defer { isUpdatingShare = false }

        do {
            try await TriliumSharing.mutatePublicSharing(
                noteId: noteId,
                noteForAttributes: note,
                enable: enabled,
                client: client
            )
            await refresh()
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": noteId]
            )
        } catch {
            isSharedPublicly = previousSharing
            if let pe = error as? TriliumSharing.PublicSharingMutationError {
                saveError = pe.localizedDescription
            } else {
                saveError = APIError.from(error).localizedDescription
            }
            showSaveError = true
        }
    }

    private static func protectedSessionLikelyEnded(_ error: Error) -> Bool {
        let apiError = APIError.from(error)
        switch apiError {
        case .unauthorized:
            return true
        case .serverError(let code, let msg):
            if code == 401 || code == 403 { return true }
            if let msg, msg.localizedCaseInsensitiveContains("protect") { return true }
            return false
        default:
            return false
        }
    }

    func refreshUploadRefusal() {
        guard let profileId = serverProfileId else { return }
        let refusal = persistence.pendingBodyRefusal(noteId: noteId, serverProfileId: profileId)
        if uploadRefusal != refusal { uploadRefusal = refusal }
    }

    /// The refused-upload notice's Try Again: one more pass over the queue now.
    func retryRefusedUpload() async {
        await appState.flushPendingLocalChangesIfPossible()
        refreshUploadRefusal()
    }

    /// The body saved here that is still waiting to upload. Until it lands it is what the note shows, whatever the
    /// server holds meanwhile: showing the server's would hide the edit, and a handwriting note showed only the
    /// strokes drawn elsewhere (issue #48). A real conflict is settled when it uploads.
    private func queuedLocalBody() -> Data? {
        guard let profileId = serverProfileId else { return nil }
        return persistence.readablePendingNoteBody(noteId: noteId, serverProfileId: profileId)
    }

    private func showQueuedLocalBody(_ data: Data) async {
        let html = String(data: data, encoding: .utf8)
        content = data
        rawContentString = html
        var display = html
        if let raw = html, bodyNeedsImageRewrite(raw) {
            display = await inlineAttachmentImages(in: raw)
        }
        contentString = display
    }

    /// A note made on this device with nothing in it has an empty body, not one still loading: the cache keeps no body
    /// for it. A handwriting note can't be written on until its body is known (its view waits for it), so a new one
    /// stayed on "Loading handwriting…" and its edit button did nothing until it was opened again (issue #48).
    /// `loadedNoteId` is the id the load began with: the server's id may have replaced it since.
    func showEmptyBodyOfNewNoteIfNeeded(_ note: NoteItem, loadedNoteId: String) {
        guard loadedNoteId.isOfflineLocalNoteId, note.isHandwriting, contentString == nil, content == nil else { return }
        content = Data()
        rawContentString = ""
        contentString = ""
    }

    /// An icon pack file note's JSON (Trilium's official packs are file notes, whose body isn't always loaded): what is
    /// loaded, else the cached body, else the server's.
    func iconPackManifestText() async -> String? {
        if let contentString { return contentString }
        if let content, let text = String(data: content, encoding: .utf8) { return text }
        if let profileId = serverProfileId,
           let cached = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId),
           !cached.isProtected || appState.protectedSessionActive,
           let data = cached.readableContent, let text = String(data: data, encoding: .utf8) {
            return text
        }
        guard isOnline, let client, let data = try? await client.getNoteContent(noteId) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func loadContentFromCache() {
        guard let profileId = self.serverProfileId else { return }
        let nid = self.noteId
        if cacheExclusion.isNoteExcludedFromCache(
            noteId: nid,
            parentNoteIds: parentNoteIdsForCache(noteId: nid),
            serverProfileId: profileId
        ) {
            return
        }
        if let cached = try? self.persistence.fetchCachedNote(id: nid, serverProfileId: profileId),
           let data = cached.readableContent {
            if cached.isProtected, !appState.protectedSessionActive {
                return
            }
            content = data
            let html = String(data: data, encoding: .utf8)
            rawContentString = html
            let isTextHTMLNote = NoteType(rawValue: cached.noteType) == .text
            let needsDeferredBody: Bool = {
                guard isTextHTMLNote, let h = html else { return false }
                return self.bodyNeedsImageRewrite(h)
            }()
            // Defer publishing HTML with unresolved Trilium image URLs so the read-only web view does not paint broken `<img>`s before the `trinote-img://` rewrite runs.
            if needsDeferredBody {
                contentString = nil
            } else {
                contentString = html
            }
            checkForDraft()
        }
    }
}

struct ChildNoteSummary: Identifiable, Sendable {
    let noteId: String
    let title: String
    let isProtected: Bool
    let type: NoteType
    let iconClass: String?
    let childCount: Int

    var id: String { noteId }
}
