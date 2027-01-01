import SwiftUI

/// A Trilium v0.108+ handwriting note. Its content is JSON of pen strokes, pictures and text boxes, which this draws
/// itself: every page, on the note's paper, as Trilium does. The note's edit button opens it for writing with a finger
/// or a pencil (`NoteDetailViewModel.handwritingEditRequest`). Where the content isn't at hand, the picture Trilium
/// saves with the note (`handwriting-export.svg`: the first page) stands in.
struct HandwritingNoteView: View {
    let note: NoteItem
    /// The note's JSON; `nil` while it isn't loaded.
    let json: String?
    let attachments: [AttachmentItem]
    /// Whether `attachments` is the full list, so "none" means none rather than "not loaded yet".
    var attachmentsLoaded = false
    let client: (any TriliumClientProtocol)?
    let viewModel: NoteDetailViewModel
    /// Whether the pages are zoomed in, so that a finger moves them.
    var onZoomedChanged: (Bool) -> Void = { _ in }

    /// The widest the saved picture is drawn: an A4 page at 96 dpi, the size of a page in Trilium (`PAGE_WIDTH`).
    static let maxPictureWidth: CGFloat = 794

    private enum PicturePhase: Equatable {
        case loading
        case picture(Data)
        /// Trilium saved a picture of nothing: the note has no ink yet.
        case empty
        case noPicture
        case failed
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState
    @State private var document: InkDocument?
    @State private var scene: InkScene?
    @State private var sceneRevision = 0
    @State private var assets = InkAssetStore()
    @State private var pagesHeight: CGFloat = 480
    @State private var showEditor = false
    @State private var showNewerVersionAlert = false
    @State private var picturePhase: PicturePhase = .loading
    @State private var pictureHeight: CGFloat = 300

    private var pictureAttachment: AttachmentItem? {
        Self.pictureAttachment(in: attachments)
    }

    /// The note's picture among its attachments: the SVG Trilium names `handwriting-export.svg`.
    static func pictureAttachment(in attachments: [AttachmentItem]) -> AttachmentItem? {
        attachments.first { $0.title == TriliumNotePicture.handwritingTitle && $0.mime == "image/svg+xml" }
            ?? attachments.first { $0.title == TriliumNotePicture.handwritingTitle }
    }

    /// Trilium saves `<svg … width="0" height="0">` for a note with nothing on it.
    static func isEmptyPicture(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(300), encoding: .utf8) else { return false }
        return head.contains("width=\"0\"") && head.contains("height=\"0\"")
    }

    /// Whether the note can be written on here: the server saves it, and no newer Trilium wrote it (this couldn't
    /// tell what a save would lose, so it shows such a note without changing it, as Trilium does).
    private var canWrite: Bool {
        guard let document else { return false }
        return note.isContentWritable && !document.isNewerThanSupported && !viewModel.needsProtectedSession
    }

    var body: some View {
        Group {
            if let scene {
                VStack(spacing: 0) {
                    InkPagesView(
                        scene: scene,
                        revision: sceneRevision,
                        noteId: note.noteId,
                        onHeightChanged: { pagesHeight = $0 },
                        onZoomedChanged: onZoomedChanged
                    )
                    .frame(height: pagesHeight)
                    .onDisappear { onZoomedChanged(false) }
                    if document?.isNewerThanSupported == true { newerVersionNotice }
                }
            } else if json != nil {
                ProgressView(String(localized: "Loading handwriting…", comment: "Handwriting note: its picture is loading"))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            } else {
                savedPicture
            }
        }
        // The note's content, the theme and its pictures each change what is drawn.
        .task(id: json) { await readDocument() }
        .onChange(of: colorScheme) { _, _ in rebuildScene() }
        .task(id: "\(pictureAttachment?.attachmentId ?? "")-\(pictureAttachment?.contentLength ?? 0)-\(attachmentsLoaded)-\(json == nil)") {
            if json == nil { await loadSavedPicture() }
        }
        .onAppear { answerEditRequest() }
        .onChange(of: viewModel.handwritingEditRequest) { _, _ in answerEditRequest() }
        .alert(String(localized: "Can't Change This Note", comment: "Handwriting note in a newer format: edit refused"), isPresented: $showNewerVersionAlert) {
            Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) {}
        } message: {
            Text(Self.newerVersionMessage)
        }
        .fullScreenCover(isPresented: $showEditor) {
            if let document {
                HandwritingEditorView(
                    document: document,
                    assets: assets,
                    title: note.uiTitle(forProtectedSessionActive: true),
                    noteId: note.noteId,
                    client: client,
                    // A note made offline isn't on the server yet, so nothing can be attached to it.
                    canUpload: viewModel.isOnline && !note.noteId.isOfflineLocalNoteId,
                    keepsTurnedObjects: appState.serverIsV0109,
                    imageData: { await viewModel.loadImageBytes(routeType: "attachments", entityId: $0) },
                    noteTitle: { viewModel.cachedNoteTitle($0) },
                    isAlwaysLight: note.isAlwaysLight,
                    onSetAlwaysLight: appState.serverIsV0109 && viewModel.isOnline
                        ? { await viewModel.setBooleanLabel(AlwaysLight.labelName, $0) } : nil
                ) { json, thumbnailSVG in
                    viewModel.saveHandwritingContent(json: json, thumbnailSVG: thumbnailSVG)
                }
            }
        }
    }

    /// Opens the editor for an edit request not answered yet, once the note's content is in.
    private func answerEditRequest() {
        guard document != nil, viewModel.takeHandwritingEditRequest() else { return }
        if canWrite {
            showEditor = true
        } else if document?.isNewerThanSupported == true {
            showNewerVersionAlert = true
        }
    }

    // MARK: The note drawn here

    private func readDocument() async {
        guard let json else {
            document = nil
            scene = nil
            return
        }
        let parsed = InkDocument(content: json)
        document = parsed
        rebuildScene()
        answerEditRequest()
        let loaded = await HandwritingAssetLoader.load(
            for: parsed,
            into: assets,
            imageData: { await viewModel.loadImageBytes(routeType: "attachments", entityId: $0) },
            fileData: { attachmentId in
                guard let client else { return nil }
                return try? await client.getAttachmentContent(attachmentId)
            }
        )
        if loaded, !Task.isCancelled { rebuildScene() }
    }

    private func rebuildScene() {
        guard let document else { return }
        scene = InkScene(
            document: document,
            assets: assets,
            appearance: InkAppearance(isDark: colorScheme == .dark),
            noteTitle: { viewModel.cachedNoteTitle($0) }
        )
        sceneRevision += 1
    }

    private static var newerVersionMessage: String {
        String(
            localized: "This note was saved by a newer version of Trilium, so it can be read here but not changed.",
            comment: "Handwriting note in a newer format than this app writes"
        )
    }

    private var newerVersionNotice: some View {
        Text(Self.newerVersionMessage)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal)
            .padding(.vertical, 16)
    }

    // MARK: The picture Trilium saved

    @ViewBuilder
    private var savedPicture: some View {
        switch picturePhase {
        case .loading:
            ProgressView(String(localized: "Loading handwriting…", comment: "Handwriting note: its picture is loading"))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        case .picture(let data):
            VStack(spacing: 0) {
                CanvasSVGWebView(
                    svgData: data,
                    fillsWidthUpTo: Self.maxPictureWidth,
                    onHeightChanged: { pictureHeight = $0 }
                )
                .frame(height: pictureHeight)
                Text(String(
                    localized: "This is the picture Trilium keeps of the note. For a note with pages it shows the first page only.",
                    comment: "Handwriting note: caption under its picture, shown while its content isn't downloaded"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .padding(.vertical, 16)
            }
        case .empty:
            unavailable(
                title: String(localized: "Empty Handwriting Note", comment: "Handwriting note with nothing written"),
                message: String(
                    localized: "Nothing is written here yet.",
                    comment: "Handwriting note with nothing written"
                )
            )
        case .noPicture:
            unavailable(
                title: String(localized: "No Preview Yet", comment: "Handwriting note without a saved picture"),
                message: String(
                    localized: "Trilium saves a picture of a handwriting note when the note is opened there. Open this note in Trilium once to see it here.",
                    comment: "Handwriting note without a saved picture"
                )
            )
        case .failed:
            unavailable(
                title: String(localized: "Can't Load the Preview", comment: "Handwriting note whose picture didn't download"),
                message: String(
                    localized: "The picture of this handwriting note couldn't be downloaded. Pull down to try again.",
                    comment: "Handwriting note whose picture didn't download"
                )
            )
        }
    }

    private func unavailable(title: String, message: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "pencil.and.scribble")
        } description: {
            Text(message)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private func loadSavedPicture() async {
        guard let attachment = pictureAttachment else {
            // Attachments may still be on their way; once they're in, there's simply no picture.
            if attachmentsLoaded { picturePhase = .noPicture }
            return
        }
        guard let client else {
            picturePhase = .failed
            return
        }
        do {
            let data = try await client.getAttachmentContent(attachment.attachmentId)
            picturePhase = Self.isEmptyPicture(data) ? .empty : .picture(data)
        } catch {
            Log.api.error("Failed to load handwriting picture: \(error)")
            if case .picture = picturePhase { return }
            picturePhase = .failed
        }
    }
}
