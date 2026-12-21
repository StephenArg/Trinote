import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Writing on a handwriting note, with every tool and option of Trilium's handwriting editor: pen, highlighter, eraser
/// (whole strokes or parts), select (tap, lasso, move, resize, recolour, duplicate, delete), text boxes, pan; colours
/// with a custom one, thickness, pressure sensitivity, finger drawing, paper, layout, and pictures (cropped and
/// turned here too), PDFs and other notes put on the paper. Done saves the note as Trilium does, with the picture of
/// it that Trilium keeps.
struct HandwritingEditorView: View {
    let title: String
    let noteId: String
    /// Uploads pictures and PDFs; `nil`, or `canUpload` false, while the server is out of reach.
    let client: (any TriliumClientProtocol)?
    let canUpload: Bool
    /// A picture attachment's file, from the cache or the server, for cropping and turning it.
    let imageData: (String) async -> Data?
    /// The note's JSON as it is now saved, and its `handwriting-export.svg`.
    let onSave: (_ json: String, _ thumbnailSVG: String) -> Void

    @State private var model: InkEditorModel
    @State private var surface = SurfaceHandle()
    @State private var showDiscardConfirm = false
    @State private var textEdit: TextBoxEdit?
    @State private var showPhotoPicker = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showCamera = false
    @State private var fileImport: FileImportKind?
    @State private var showNotePicker = false
    @State private var showCustomSensitivity = false
    @State private var busyMessage: String?
    @State private var failureMessage: String?
    /// The failure alert's title, when it isn't about adding something.
    @State private var failureTitle: String?
    @State private var pictureCrop: PictureCropRequest?
    @Environment(\.dismiss) private var dismiss

    /// Holds the writing surface, which knows where the view is.
    final class SurfaceHandle {
        weak var surface: InkEditorSurface?
    }

    enum FileImportKind: Identifiable {
        case image, pdf
        var id: Self { self }
    }

    /// A picture opened in the crop screen: the picture `imageId` as it is drawn.
    struct PictureCropRequest: Identifiable {
        let id = UUID()
        let imageId: String
        let picture: CGImage
    }

    /// A text box being written: a new one at `point`, or the box `boxId`.
    struct TextBoxEdit: Identifiable {
        let id = UUID()
        let boxId: String?
        let point: CGPoint
        let originalText: String
        let hasFormatting: Bool
    }

    init(
        document: InkDocument,
        assets: InkAssetStore,
        title: String,
        noteId: String,
        client: (any TriliumClientProtocol)?,
        canUpload: Bool,
        imageData: @escaping (String) async -> Data?,
        noteTitle: @escaping (String) -> String?,
        onSave: @escaping (_ json: String, _ thumbnailSVG: String) -> Void
    ) {
        self.title = title
        self.noteId = noteId
        self.client = client
        self.canUpload = canUpload
        self.imageData = imageData
        self.onSave = onSave
        let model = InkEditorModel(document: document, assets: assets)
        model.noteTitle = noteTitle
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            canvas
                .ignoresSafeArea(.container, edges: .horizontal)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HandwritingToolsBar(
                        model: model,
                        onEditText: editSelectedTextBox,
                        onRotatePicture: rotateSelectedPicture,
                        onCropPicture: cropSelectedPicture
                    )
                }
                .overlay(alignment: .topTrailing) { pageCounter }
                .overlay { busyOverlay }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbarContent }
        }
        .interactiveDismissDisabled()
        .confirmationDialog(
            String(localized: "Discard what you wrote?", comment: "Handwriting editor: leaving without saving"),
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard", comment: "Handwriting editor: leave without saving"), role: .destructive) { dismiss() }
            Button(String(localized: "Keep Writing", comment: "Handwriting editor: stay in the editor"), role: .cancel) {}
        }
        .sheet(item: $textEdit) { edit in
            HandwritingTextBoxSheet(edit: edit) { text in finishTextEdit(edit, text: text) }
        }
        .sheet(isPresented: $showNotePicker) {
            NotePickerSheet(
                excludeNoteId: noteId,
                navigationTitleOverride: String(localized: "Show a Note on the Paper", comment: "Handwriting editor: picker title for a note box"),
                hidesEmbeddedTreeToolbar: true,
                hidesEmbeddedTreeRootHeader: true,
                hidesEmbeddedTreeTabsBar: true
            ) { pickedId, _ in
                guard pickedId != noteId else { return }
                model.addNoteBoxes(noteIds: [pickedId])
            }
        }
        .sheet(isPresented: $showCustomSensitivity) {
            HandwritingSensitivitySheet(sensitivity: Binding(get: { model.sensitivity }, set: { model.sensitivity = $0 }))
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { await addPickedPhoto(item) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            ChatCameraPicker(
                onImage: { data in Task { await addImage(data: data, filename: Self.photoFilename(), mime: "image/jpeg") } },
                onDismiss: {
                    showCamera = false
                    EditorCameraCapture.endPortraitSession()
                }
            )
            .ignoresSafeArea()
        }
        .fileImporter(
            isPresented: Binding(get: { fileImport != nil }, set: { if !$0 { fileImport = nil } }),
            allowedContentTypes: fileImport == .pdf ? [.pdf] : [.image]
        ) { result in
            let kind = fileImport
            fileImport = nil
            guard case .success(let url) = result else { return }
            Task { await addFile(at: url, isPDF: kind == .pdf) }
        }
        .fullScreenCover(item: $pictureCrop) { request in
            HandwritingPictureCropView(picture: request.picture) { edit in
                Task { await applyPictureEdit(edit, to: request.imageId) }
            }
        }
        .alert(
            failureTitle ?? String(localized: "Couldn't Add It", comment: "Handwriting editor: a picture or PDF couldn't be added"),
            isPresented: Binding(
                get: { failureMessage != nil },
                set: { if !$0 { failureMessage = nil; failureTitle = nil } }
            )
        ) {
            Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) {}
        } message: {
            Text(failureMessage ?? "")
        }
    }

    private var canvas: some View {
        InkEditorCanvas(
            model: model,
            tool: model.tool,
            fingerDrawing: model.fingerDrawing,
            onTextTap: { point, boxId in startTextEdit(at: point, boxId: boxId) },
            onReady: { surface.surface = $0 }
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(String(localized: "Done", comment: "Close the file outline")) { save() }
                .fontWeight(.semibold)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.undo() } label: {
                Label(String(localized: "Undo", comment: "Handwriting editor"), systemImage: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)
            Button { model.redo() } label: {
                Label(String(localized: "Redo", comment: "Handwriting editor"), systemImage: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo)
            insertMenu
            HandwritingMoreMenu(
                model: model,
                onCustomSensitivity: { showCustomSensitivity = true },
                onZoomToFit: { surface.surface?.zoomToFit() },
                onCancel: {
                    if model.hasChanges { showDiscardConfirm = true } else { dismiss() }
                }
            )
        }
    }

    private var insertMenu: some View {
        Menu {
            Section {
                Button { showPhotoPicker = true } label: {
                    Label(String(localized: "Photo Library", comment: "Insert photo source"), systemImage: "photo.on.rectangle")
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        EditorCameraCapture.preparePortraitSession { showCamera = true }
                    } label: {
                        Label(String(localized: "Take Photo", comment: "Insert photo source"), systemImage: "camera")
                    }
                }
                Button { fileImport = .image } label: {
                    Label(String(localized: "Image File…", comment: "Handwriting editor: insert a picture from Files"), systemImage: "doc.richtext")
                }
                Button { fileImport = .pdf } label: {
                    Label(String(localized: "PDF…", comment: "Handwriting editor: put a PDF's pages under the writing"), systemImage: "doc.text")
                }
            } header: {
                // A menu shows a section's header, not its footer.
                if !canUpload {
                    Text(String(localized: "Pictures and PDFs can be added while the server is reachable.", comment: "Handwriting editor: insert menu while offline"))
                }
            }
            .disabled(!canUpload || client == nil)
            Button { showNotePicker = true } label: {
                Label(String(localized: "Note…", comment: "Handwriting editor: show another note on the paper"), systemImage: "note.text")
            }
        } label: {
            Label(String(localized: "Insert", comment: "Handwriting editor: insert menu"), systemImage: "plus")
        }
    }

    @ViewBuilder
    private var pageCounter: some View {
        if model.document.layout == .pages, model.pageCount > 1 {
            Text(String(
                localized: "\(model.visiblePage + 1) / \(model.pageCount)",
                comment: "Handwriting editor: the page in view and how many there are"
            ))
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .padding(10)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if let busyMessage {
            ProgressView(busyMessage)
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func save() {
        guard model.hasChanges else {
            dismiss()
            return
        }
        let json = model.savedJSON(view: surface.surface?.currentView())
        // The picture is Trilium's: ink as saved on no paper, which whoever shows it darkens, over pictures that keep
        // their colours.
        let picture = InkScene(document: model.document, assets: model.assets, appearance: InkAppearance(isDark: false))
        onSave(json, picture.thumbnailSVG())
        dismiss()
    }

    // MARK: Text boxes

    private func startTextEdit(at point: CGPoint, boxId: String?) {
        if let boxId, let box = model.textBox(id: boxId) {
            textEdit = TextBoxEdit(
                boxId: boxId, point: point,
                originalText: HandwritingText.plainText(fromHTML: box.html),
                hasFormatting: HandwritingText.hasFormatting(html: box.html)
            )
        } else {
            textEdit = TextBoxEdit(boxId: nil, point: point, originalText: "", hasFormatting: false)
        }
    }

    private func editSelectedTextBox() {
        guard case .textBox(let id) = model.selection, let box = model.textBox(id: id) else { return }
        startTextEdit(at: CGPoint(x: box.x, y: box.y), boxId: id)
    }

    /// `nil` takes the box away.
    private func finishTextEdit(_ edit: TextBoxEdit, text: String?) {
        guard let boxId = edit.boxId else {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            model.addTextBox(at: edit.point, html: HandwritingText.html(fromPlainText: text), fontSize: nil)
            return
        }
        guard let box = model.textBox(id: boxId) else { return }
        guard let text else {
            model.updateTextBox(id: boxId, html: "", fontSize: box.fontSize)
            return
        }
        // Unchanged text keeps its formatting.
        guard text != edit.originalText else { return }
        model.updateTextBox(id: boxId, html: HandwritingText.html(fromPlainText: text), fontSize: box.fontSize)
    }

    // MARK: Pictures and PDFs

    private static func photoFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Photo \(formatter.string(from: Date())).jpg"
    }

    private func addPickedPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            failureMessage = Self.imageFailed(String(localized: "Photo", comment: "Handwriting editor: name of a picked photo in an error"))
            return
        }
        let type = item.supportedContentTypes.first { $0.conforms(to: .image) } ?? .jpeg
        let mime = type.preferredMIMEType ?? "image/jpeg"
        let filename = "Photo." + (type.preferredFilenameExtension ?? "jpg")
        await addImage(data: data, filename: filename, mime: mime)
    }

    private func addFile(at url: URL, isPDF: Bool) async {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            failureMessage = isPDF ? Self.pdfFailed(url.lastPathComponent) : Self.imageFailed(url.lastPathComponent)
            return
        }
        if isPDF {
            await addPDF(data: data, filename: url.lastPathComponent)
        } else {
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            await addImage(data: data, filename: url.lastPathComponent, mime: mime)
        }
    }

    /// Uploads a picture as an attachment of the note and puts it in the middle of the view (Trilium's `uploadImage`).
    private func addImage(data: Data, filename: String, mime: String) async {
        guard let client else { return }
        var data = data
        var filename = filename
        var mime = mime
        // A HEIC photo is one Trilium's browsers can't all show: it goes up as a JPEG, as shared pictures do.
        if SharedImportImageConverter.isHEIC(mime: mime, data: data), let jpeg = SharedImportImageConverter.jpegCopy(ofHEIC: data) {
            data = jpeg
            filename = SharedImportImageConverter.jpegFilename(for: filename) ?? "Photo.jpg"
            mime = "image/jpeg"
        }
        busyMessage = String(localized: "Adding the picture…", comment: "Handwriting editor: uploading a picture")
        defer { busyMessage = nil }
        guard let picture = await HandwritingAssetLoader.picture(from: data) else {
            failureMessage = Self.imageFailed(filename)
            return
        }
        do {
            let attachmentId = try await client.uploadNoteAttachment(noteId: noteId, data: data, filename: filename, contentType: mime)
            model.assets.setImage(picture.image, attachmentId: attachmentId)
            model.addImage(
                url: InkDocument.imageURL(attachmentId: attachmentId, filename: filename),
                attachmentId: attachmentId,
                naturalSize: picture.naturalSize
            )
        } catch {
            Log.api.error("Failed to add a picture to a handwriting note: \(error)")
            failureMessage = Self.imageFailed(filename)
        }
    }

    /// Turns the selected picture a quarter turn to the left, as Photos' rotate button does.
    private func rotateSelectedPicture() {
        guard let image = model.selectedImage else { return }
        Task { await applyPictureEdit(InkPictureEdit(quarterTurns: 3), to: image.id) }
    }

    /// Opens the selected picture in the crop screen.
    private func cropSelectedPicture() {
        guard let image = model.selectedImage else { return }
        guard canUpload, client != nil else {
            failPictureEdit(Self.pictureEditOffline)
            return
        }
        guard let picture = model.assets.image(attachmentId: image.attachmentId) else {
            failPictureEdit(String(
                localized: "The picture is still loading. Try again in a moment.",
                comment: "Handwriting editor: crop asked for before the picture loaded"
            ))
            return
        }
        pictureCrop = PictureCropRequest(imageId: image.id, picture: picture)
    }

    /// Saves the picture `imageId` cropped and turned as a new attachment of the note, from its file where it can
    /// be read, and puts it in the picture's place.
    private func applyPictureEdit(_ edit: InkPictureEdit, to imageId: String) async {
        guard !edit.isUnchanged, busyMessage == nil, let image = model.image(id: imageId) else { return }
        guard canUpload, let client else {
            failPictureEdit(Self.pictureEditOffline)
            return
        }
        busyMessage = String(localized: "Saving the picture…", comment: "Handwriting editor: uploading a cropped or turned picture")
        defer { busyMessage = nil }
        let original = await imageData(image.attachmentId)
        let fallback = model.assets.image(attachmentId: image.attachmentId)
        let name = InkDocument.imageFilename(fromURL: image.url)
        let maxSide = HandwritingAssetLoader.maxImageSide
        let rendered = await Task.detached(priority: .userInitiated) {
            InkPictureEdit.render(edit, originalData: original, fallback: fallback, originalName: name, maxDisplaySide: maxSide)
        }.value
        guard let rendered else {
            failPictureEdit(Self.pictureEditFailed)
            return
        }
        do {
            let attachmentId = try await client.uploadNoteAttachment(noteId: noteId, data: rendered.file, filename: rendered.filename, contentType: rendered.mime)
            model.assets.setImage(rendered.picture, attachmentId: attachmentId)
            model.replaceImage(
                id: imageId,
                with: edit,
                url: InkDocument.imageURL(attachmentId: attachmentId, filename: rendered.filename),
                attachmentId: attachmentId
            )
        } catch {
            Log.api.error("Failed to save a cropped or turned picture on a handwriting note: \(error)")
            failPictureEdit(Self.pictureEditFailed)
        }
    }

    private func failPictureEdit(_ message: String) {
        failureTitle = String(localized: "Couldn't Change the Picture", comment: "Handwriting editor: a picture couldn't be cropped or turned")
        failureMessage = message
    }

    private static var pictureEditOffline: String {
        String(
            localized: "Pictures can be cropped and rotated while the server is reachable.",
            comment: "Handwriting editor: crop or rotate asked for while offline"
        )
    }

    private static var pictureEditFailed: String {
        String(
            localized: "The changed picture couldn't be saved on the server. Try again.",
            comment: "Handwriting editor: a cropped or turned picture couldn't be made or uploaded"
        )
    }

    /// Uploads a PDF as an attachment of the note and lays its pages under the writing, one per sheet, after the
    /// sheets in use (Trilium's `addPdf`).
    private func addPDF(data: Data, filename: String) async {
        guard let client else { return }
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
            failureMessage = Self.pdfFailed(filename)
            return
        }
        let sizes = Self.sheetSizes(of: pdf)
        busyMessage = String(localized: "Adding the PDF…", comment: "Handwriting editor: uploading a PDF")
        defer { busyMessage = nil }
        do {
            let attachmentId = try await client.uploadNoteAttachment(noteId: noteId, data: data, filename: filename, contentType: "application/pdf")
            model.addPDF(attachmentId: attachmentId, pageSizes: sizes)
            let loaded = await HandwritingAssetLoader.load(
                for: model.document, into: model.assets,
                imageData: { _ in nil },
                fileData: { $0 == attachmentId ? data : nil }
            )
            if loaded { model.assetsChanged() }
        } catch {
            Log.api.error("Failed to add a PDF to a handwriting note: \(error)")
            failureMessage = Self.pdfFailed(filename)
        }
    }

    /// The sheet each page of `pdf` lies on, turned as the page is shown.
    static func sheetSizes(of pdf: PDFDocument) -> [CGSize] {
        (0..<min(pdf.pageCount, InkFormat.maxSheets)).compactMap { index in
            guard let page = pdf.page(at: index) else { return nil }
            let box = page.bounds(for: .mediaBox).size
            let turned = (page.rotation / 90) % 2 != 0
            return InkEditorModel.sheetSize(ofPagePoints: turned ? CGSize(width: box.height, height: box.width) : box)
        }
    }

    private static func imageFailed(_ name: String) -> String {
        String(localized: "The image “\(name)” could not be added.", comment: "Handwriting editor: a picture couldn't be added")
    }

    private static func pdfFailed(_ name: String) -> String {
        String(localized: "The PDF “\(name)” could not be added.", comment: "Handwriting editor: a PDF couldn't be added")
    }
}

// MARK: - Tools bar

/// The bar at the bottom of the editor: what the tool in hand offers (colours and thickness, the eraser's mode, what
/// to do with the selection), and the tools.
private struct HandwritingToolsBar: View {
    let model: InkEditorModel
    var onEditText: () -> Void
    var onRotatePicture: () -> Void
    var onCropPicture: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HandwritingToolOptions(model: model, onEditText: onEditText, onRotatePicture: onRotatePicture, onCropPicture: onCropPicture)
                .frame(minHeight: 40)
            HStack(spacing: 2) {
                ForEach(InkEditorModel.Tool.allCases) { tool in
                    Button {
                        model.tool = tool
                    } label: {
                        // Named under the symbol, so Select is plain to find again.
                        VStack(spacing: 2) {
                            Image(systemName: HandwritingToolNames.symbol(for: tool))
                                .font(.title3)
                                .frame(height: 24)
                            Text(HandwritingToolNames.name(of: tool))
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .padding(.horizontal, 2)
                        .frame(minHeight: 44)
                        .frame(maxWidth: .infinity)
                        .background(model.tool == tool ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(HandwritingToolNames.name(of: tool))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct HandwritingToolOptions: View {
    let model: InkEditorModel
    var onEditText: () -> Void
    var onRotatePicture: () -> Void
    var onCropPicture: () -> Void

    var body: some View {
        switch model.tool {
        case .pen, .highlighter:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    HandwritingSwatches(
                        includesTextColor: model.tool == .pen,
                        current: model.tool == .highlighter ? model.highlighterColor : model.penColor,
                        onPick: { color in
                            if model.tool == .highlighter {
                                if let color { model.highlighterColor = color }
                            } else {
                                model.penColor = color
                            }
                        }
                    )
                    Divider().frame(height: 28)
                    HandwritingThickness(
                        size: model.currentSize,
                        presets: model.tool == .highlighter ? InkEditorModel.highlighterSizes : InkEditorModel.penSizes,
                        onChange: { model.currentSize = $0 }
                    )
                }
                .padding(.horizontal, 16)
            }
        case .eraser:
            Picker(String(localized: "Eraser", comment: "Handwriting tool"), selection: Binding(get: { model.eraserMode }, set: { model.eraserMode = $0 })) {
                Text(String(localized: "Whole Strokes", comment: "Handwriting eraser: erase whole strokes")).tag(InkEditorModel.EraserMode.stroke)
                Text(String(localized: "Parts of Strokes", comment: "Handwriting eraser: erase only where it passes")).tag(InkEditorModel.EraserMode.partial)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
        case .select:
            HandwritingSelectionOptions(model: model, onEditText: onEditText, onRotatePicture: onRotatePicture, onCropPicture: onCropPicture)
        case .text:
            hint(String(localized: "Tap where the text goes, or tap a text box to change it.", comment: "Handwriting editor: the text tool's hint"))
        case .pan:
            hint(String(localized: "One finger scrolls. Nothing is written.", comment: "Handwriting editor: the pan tool's hint"))
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
    }
}

private struct HandwritingSelectionOptions: View {
    let model: InkEditorModel
    var onEditText: () -> Void
    var onRotatePicture: () -> Void
    var onCropPicture: () -> Void

    var body: some View {
        switch model.selection {
        case .none:
            HStack {
                Text(String(localized: "Tap something to select it, or draw around it.", comment: "Handwriting editor: the select tool's hint"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(String(localized: "Select All", comment: "Handwriting editor: select everything")) { model.selectAll() }
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16)
        case .objects:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    iconButton(String(localized: "Delete", comment: "Handwriting editor: delete the selection"), systemImage: "trash", role: .destructive) {
                        model.deleteSelection()
                    }
                    iconButton(String(localized: "Duplicate", comment: "Handwriting editor: copy the selection"), systemImage: "plus.square.on.square") {
                        model.duplicateSelection()
                    }
                    if model.selectedImage != nil {
                        Divider().frame(height: 28)
                        iconButton(
                            String(localized: "Rotate Left", comment: "Handwriting editor: turn the selected picture a quarter turn to the left"),
                            systemImage: "rotate.left",
                            action: onRotatePicture
                        )
                        iconButton(
                            String(localized: "Crop and Rotate", comment: "Handwriting editor: crop or turn the selected picture"),
                            systemImage: "crop.rotate",
                            action: onCropPicture
                        )
                    }
                    if let style = model.selectionStyle {
                        Divider().frame(height: 28)
                        HandwritingSwatches(
                            includesTextColor: !style.isHighlighter,
                            current: style.color ?? "mixed",
                            onPick: { model.restyleSelection(color: .some($0)) }
                        )
                        Divider().frame(height: 28)
                        HandwritingThickness(
                            size: style.size,
                            presets: style.isHighlighter ? InkEditorModel.highlighterSizes : InkEditorModel.penSizes,
                            onChange: { model.restyleSelection(size: $0) }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        case .textBox:
            HStack(spacing: 16) {
                Button(String(localized: "Edit Text", comment: "Handwriting editor: change a text box's text"), systemImage: "character.cursor.ibeam", action: onEditText)
                Button(String(localized: "Remove Text Box", comment: "Handwriting editor"), systemImage: "trash", role: .destructive) {
                    model.deleteSelection()
                }
            }
            .font(.subheadline.weight(.medium))
        case .noteBox:
            Button(String(localized: "Remove Note", comment: "Handwriting editor: take a note box off the paper"), systemImage: "trash", role: .destructive) {
                model.deleteSelection()
            }
            .font(.subheadline.weight(.medium))
        }
    }

    private func iconButton(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        .accessibilityLabel(title)
    }
}

/// The ink colours: the theme's text colour, Trilium's palette, and any other colour.
private struct HandwritingSwatches: View {
    let includesTextColor: Bool
    /// The colour in use; `nil` is the text colour, and anything not in the palette ticks the custom one.
    let current: String?
    var onPick: (String?) -> Void

    @State private var customColor = Color.red

    var body: some View {
        HStack(spacing: 6) {
            if includesTextColor {
                swatch(color: nil, name: String(localized: "Text Color", comment: "Handwriting ink: the theme's text colour"))
            }
            ForEach(Array(InkEditorModel.palette.enumerated()), id: \.offset) { index, color in
                swatch(color: color, name: HandwritingToolNames.colorNames[index])
            }
            ColorPicker(
                String(localized: "Custom Color", comment: "Handwriting ink: pick any colour"),
                selection: Binding(
                    get: { current.flatMap(Self.color(hex:)) ?? customColor },
                    set: { color in
                        customColor = color
                        if let hex = Self.hex(of: color) { onPick(hex) }
                    }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
            .frame(width: 38, height: 38)
            .overlay {
                if isCustom { Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).frame(width: 36, height: 36) }
            }
        }
    }

    private var isCustom: Bool {
        guard let current else { return false }
        return Self.color(hex: current) != nil && !InkEditorModel.palette.contains { $0.caseInsensitiveCompare(current) == .orderedSame }
    }

    private func swatch(color: String?, name: String) -> some View {
        let isCurrent = color == nil ? current == nil : current?.caseInsensitiveCompare(color ?? "") == .orderedSame
        return Button {
            onPick(color)
        } label: {
            Group {
                if let color, let cgColor = InkColor.cgColor(color) {
                    Circle().fill(Color(cgColor: cgColor))
                } else {
                    // The theme's own ink: black on a light paper, light on a dark one.
                    Circle().fill(Color.primary)
                }
            }
            .frame(width: 26, height: 26)
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1) }
            .overlay {
                if isCurrent { Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-4) }
            }
            .frame(width: 36, height: 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    static func color(hex: String) -> Color? {
        InkColor.cgColor(hex).map { Color(cgColor: $0) }
    }

    /// `#rrggbb`, as Trilium saves a custom colour.
    static func hex(of color: Color) -> String? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}

/// Thinner and thicker by half a unit, the presets, and the size, which resets to the middle preset.
private struct HandwritingThickness: View {
    /// `nil` for a selection of several sizes.
    let size: Double?
    let presets: [Double]
    var onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button {
                onChange(max(InkEditorModel.minSize, (size ?? presets[1]) - InkEditorModel.sizeStep))
            } label: {
                Image(systemName: "minus").frame(width: 32, height: 38)
            }
            .disabled((size ?? .infinity) <= InkEditorModel.minSize)
            .accessibilityLabel(String(localized: "Thinner", comment: "Handwriting editor: thinner ink"))
            Button {
                onChange(presets[1])
            } label: {
                Text(size.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "–")
                    .font(.subheadline.monospacedDigit())
                    .frame(minWidth: 34, minHeight: 38)
            }
            .accessibilityLabel(String(localized: "Reset Thickness", comment: "Handwriting editor: back to the medium size"))
            .accessibilityValue(size.map { $0.formatted() } ?? "")
            Button {
                onChange(min(InkEditorModel.maxSize, (size ?? presets[1]) + InkEditorModel.sizeStep))
            } label: {
                Image(systemName: "plus").frame(width: 32, height: 38)
            }
            .disabled((size ?? -.infinity) >= InkEditorModel.maxSize)
            .accessibilityLabel(String(localized: "Thicker", comment: "Handwriting editor: thicker ink"))
            ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in
                Button {
                    onChange(preset)
                } label: {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: CGFloat(5 + index * 5), height: CGFloat(5 + index * 5))
                        .frame(width: 34, height: 38)
                        .background(size == preset ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel(HandwritingToolNames.sizeNames[index])
                .accessibilityAddTraits(size == preset ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - More menu

/// Trilium's toolbar settings: layout, paper, PDFs, pressure sensitivity and finger drawing.
private struct HandwritingMoreMenu: View {
    let model: InkEditorModel
    var onCustomSensitivity: () -> Void
    var onZoomToFit: () -> Void
    /// Leaves without saving, asking first when something was written.
    var onCancel: () -> Void

    var body: some View {
        Menu {
            Button(String(localized: "Zoom to Fit", comment: "Handwriting editor"), systemImage: "arrow.up.left.and.down.right.magnifyingglass", action: onZoomToFit)
            Picker(selection: Binding(get: { model.document.layout }, set: { model.setLayout($0) })) {
                Text(String(localized: "Pages", comment: "Handwriting layout")).tag(InkDocument.Layout.pages)
                Text(String(localized: "Infinite Canvas", comment: "Handwriting layout")).tag(InkDocument.Layout.infinite)
            } label: {
                Label(String(localized: "Layout", comment: "Handwriting editor"), systemImage: "doc.on.doc")
            }
            .pickerStyle(.menu)
            Picker(selection: Binding(get: { model.document.paper }, set: { model.setPaper($0) })) {
                ForEach(InkDocument.Paper.allCases, id: \.self) { paper in
                    Text(HandwritingToolNames.name(of: paper)).tag(paper)
                }
            } label: {
                Label(String(localized: "Paper", comment: "Handwriting editor"), systemImage: "square.grid.3x3")
            }
            .pickerStyle(.menu)
            pdfSection
            Menu {
                Picker(selection: Binding(get: { model.sensitivity }, set: { model.sensitivity = $0 })) {
                    ForEach(Array(InkEditorModel.sensitivityPresets.enumerated()), id: \.offset) { index, value in
                        Text(HandwritingToolNames.sensitivityNames[index]).tag(value)
                    }
                    if !InkEditorModel.sensitivityPresets.contains(model.sensitivity) {
                        Text(String(localized: "Custom (\(model.sensitivity))", comment: "Handwriting pressure sensitivity: a value of the user's own")).tag(model.sensitivity)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                Button(String(localized: "Custom…", comment: "Handwriting pressure sensitivity: set a value of one's own"), action: onCustomSensitivity)
            } label: {
                Label(String(localized: "Pressure Sensitivity", comment: "Handwriting editor"), systemImage: "hand.point.up.braille")
            }
            Toggle(isOn: Binding(get: { model.fingerDrawing }, set: { model.fingerDrawing = $0 })) {
                Label(String(localized: "Draw with Finger", comment: "Handwriting editor: one finger writes; off, only a pencil does"), systemImage: "hand.draw")
            }
            Section {
                // Asks first when something was written.
                Button(role: model.hasChanges ? .destructive : nil, action: onCancel) {
                    Label(String(localized: "Cancel", comment: "Dismiss sheet"), systemImage: "xmark")
                }
            }
        } label: {
            Label(String(localized: "More", comment: "Handwriting editor: settings menu"), systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder
    private var pdfSection: some View {
        let pdfs = model.pdfAttachmentIds
        if pdfs.count == 1, let only = pdfs.first {
            Button(String(localized: "Remove PDF", comment: "Handwriting editor: take a PDF's pages off the sheets"), systemImage: "doc.badge.ellipsis", role: .destructive) {
                model.removePDF(attachmentId: only)
            }
        } else if pdfs.count > 1 {
            Menu {
                ForEach(Array(pdfs.enumerated()), id: \.offset) { index, attachmentId in
                    Button(String(localized: "PDF \(index + 1)", comment: "Handwriting editor: one of the note's PDFs, by number"), role: .destructive) {
                        model.removePDF(attachmentId: attachmentId)
                    }
                }
            } label: {
                Label(String(localized: "Remove PDF", comment: "Handwriting editor: take a PDF's pages off the sheets"), systemImage: "doc.badge.ellipsis")
            }
        }
    }
}

/// A pressure sensitivity of one's own, from 0 to 100.
private struct HandwritingSensitivitySheet: View {
    @Binding var sensitivity: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(sensitivity.formatted())
                    .font(.title2.monospacedDigit())
                Slider(
                    value: Binding(get: { Double(sensitivity) }, set: { sensitivity = Int($0.rounded()) }),
                    in: 0...100,
                    step: 1
                ) {
                    Text(String(localized: "Pressure Sensitivity", comment: "Handwriting editor"))
                } minimumValueLabel: {
                    Text(String(localized: "Off", comment: "Handwriting pressure sensitivity"))
                } maximumValueLabel: {
                    Text(String(localized: "Maximum", comment: "Handwriting pressure sensitivity"))
                }
                Text(String(
                    localized: "How much a pencil's pressure widens and narrows the pen. Strokes already written keep theirs.",
                    comment: "Handwriting editor: what pressure sensitivity does"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .padding()
            .navigationTitle(String(localized: "Pressure Sensitivity", comment: "Handwriting editor"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Close the file outline")) { dismiss() }
                }
            }
        }
        .presentationDetents([.height(260)])
    }
}

// MARK: - Text box sheet

/// Writes a text box's text. A box whose text has formatting (bold, lists, formulas…) keeps it unless the text is
/// changed here, which writes plain paragraphs.
private struct HandwritingTextBoxSheet: View {
    let edit: HandwritingEditorView.TextBoxEdit
    /// The text, or `nil` to take the box away.
    var onFinish: (String?) -> Void

    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(edit: HandwritingEditorView.TextBoxEdit, onFinish: @escaping (String?) -> Void) {
        self.edit = edit
        self.onFinish = onFinish
        _text = State(initialValue: edit.originalText)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $text)
                    .focused($isFocused)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                if edit.hasFormatting {
                    Text(String(
                        localized: "This text has formatting from Trilium. It stays as long as the text isn't changed here.",
                        comment: "Handwriting editor: editing a formatted text box as plain text"
                    ))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if edit.boxId != nil {
                    Button(String(localized: "Remove Text Box", comment: "Handwriting editor"), systemImage: "trash", role: .destructive) {
                        onFinish(nil)
                        dismiss()
                    }
                    .padding(.top, 4)
                }
            }
            .padding()
            .navigationTitle(edit.boxId == nil
                ? String(localized: "New Text Box", comment: "Handwriting editor: writing a new text box")
                : String(localized: "Text Box", comment: "Handwriting editor: changing a text box"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Dismiss sheet")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Close the file outline")) {
                        onFinish(text)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Names

enum HandwritingToolNames {
    static func symbol(for tool: InkEditorModel.Tool) -> String {
        switch tool {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        // The pointer people know for selecting; drawing around things still selects them too.
        case .select: return "cursorarrow"
        case .text: return "character.textbox"
        case .pan: return "hand.raised"
        }
    }

    static func name(of tool: InkEditorModel.Tool) -> String {
        switch tool {
        case .pen: return String(localized: "Pen", comment: "Handwriting tool")
        case .highlighter: return String(localized: "Highlighter", comment: "Handwriting tool")
        case .eraser: return String(localized: "Eraser", comment: "Handwriting tool")
        case .select: return String(localized: "Select", comment: "Handwriting tool")
        case .text: return String(localized: "Text", comment: "Handwriting tool: text boxes")
        case .pan: return String(localized: "Pan", comment: "Handwriting tool: one finger scrolls and nothing is written")
        }
    }

    static func name(of paper: InkDocument.Paper) -> String {
        switch paper {
        case .ruled: return String(localized: "Ruled", comment: "Handwriting paper")
        case .grid: return String(localized: "Grid", comment: "Handwriting paper")
        case .dots: return String(localized: "Dots", comment: "Handwriting paper")
        case .blank: return String(localized: "Blank", comment: "Handwriting paper")
        }
    }

    static var sizeNames: [String] {
        [
            String(localized: "Fine", comment: "Handwriting pen size"),
            String(localized: "Medium", comment: "Handwriting pen size"),
            String(localized: "Bold", comment: "Handwriting pen size"),
        ]
    }

    /// The names of `InkEditorModel.sensitivityPresets`, in its order.
    static var sensitivityNames: [String] {
        [
            String(localized: "Off", comment: "Handwriting pressure sensitivity"),
            String(localized: "Low", comment: "Handwriting pressure sensitivity"),
            String(localized: "Normal", comment: "Handwriting pressure sensitivity"),
            String(localized: "High", comment: "Handwriting pressure sensitivity"),
            String(localized: "Maximum", comment: "Handwriting pressure sensitivity"),
        ]
    }

    /// The names of `InkEditorModel.palette`, in its order (Trilium's `HUE_NAMES`).
    static var colorNames: [String] {
        [
            String(localized: "Red", comment: "Aside background colour"),
            String(localized: "Orange", comment: "Aside background colour"),
            String(localized: "Yellow", comment: "Aside background colour"),
            String(localized: "Light Green", comment: "Handwriting ink colour"),
            String(localized: "Green", comment: "Aside background colour"),
            String(localized: "Aquamarine", comment: "Handwriting ink colour"),
            String(localized: "Cyan", comment: "Handwriting ink colour"),
            String(localized: "Light Blue", comment: "Handwriting ink colour"),
            String(localized: "Blue", comment: "Aside background colour"),
            String(localized: "Purple", comment: "Aside background colour"),
            String(localized: "Pink", comment: "Handwriting ink colour"),
        ]
    }
}

/// Loads the pictures a handwriting note shows: its images, and the PDF pages that lie on its sheets.
@MainActor
enum HandwritingAssetLoader {
    /// The longest side a picture is kept at: more than a phone shows, less than fills its memory.
    static let maxImageSide: CGFloat = 2048
    private static let maxPDFPageSide: CGFloat = 2400

    /// Loads what `document` needs and `store` lacks. `imageData` gives an image attachment's bytes, `fileData` any
    /// attachment's. Returns whether anything new was loaded.
    static func load(
        for document: InkDocument,
        into store: InkAssetStore,
        imageData: (String) async -> Data?,
        fileData: (String) async -> Data?
    ) async -> Bool {
        var changed = false
        for attachmentId in Set(document.images.map(\.attachmentId)) where store.image(attachmentId: attachmentId) == nil {
            guard let data = await imageData(attachmentId) else { continue }
            // Upright, as a browser draws it: a photo can be stored sideways with its turn noted in its EXIF data.
            var picture = UIImage(data: data).flatMap { downscaled($0.normalizedToUpOrientation(), maxSide: maxImageSide) }
            // An SVG isn't a picture iOS decodes: a web view draws it once.
            if picture == nil, InkSVGRasterizer.looksLikeSVG(data) {
                picture = await InkSVGRasterizer.rasterize(data, maxSide: maxImageSide)
            }
            guard let picture else { continue }
            store.setImage(picture, attachmentId: attachmentId)
            changed = true
        }
        guard document.layout == .pages else { return changed }
        var pdfs: [String: PDFDocument] = [:]
        for sheet in document.sheets {
            guard let source = sheet.pdf, store.pdfPage(source, isDark: false) == nil else { continue }
            if pdfs[source.attachmentId] == nil, let data = await fileData(source.attachmentId), let pdf = PDFDocument(data: data), !pdf.isLocked {
                pdfs[source.attachmentId] = pdf
            }
            guard let page = pdfs[source.attachmentId]?.page(at: source.page) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = maxPDFPageSide / max(bounds.width, bounds.height, 1)
            let picture = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            if let cgImage = picture.cgImage {
                store.setPDFPage(cgImage, source: source)
                changed = true
            }
        }
        return changed
    }

    /// A picture to put on the paper: as it is drawn, and its size in pixels, which is its size on the paper before
    /// it is fitted (Trilium's `naturalWidth` and `naturalHeight`).
    static func picture(from data: Data) async -> (image: CGImage, naturalSize: CGSize)? {
        if let image = UIImage(data: data) {
            let upright = image.normalizedToUpOrientation()
            guard let picture = downscaled(upright, maxSide: maxImageSide) else { return nil }
            return (picture, CGSize(width: upright.size.width * upright.scale, height: upright.size.height * upright.scale))
        }
        guard InkSVGRasterizer.looksLikeSVG(data), let picture = await InkSVGRasterizer.rasterize(data, maxSide: maxImageSide) else { return nil }
        return (picture, CGSize(width: picture.width, height: picture.height))
    }

    private static func downscaled(_ image: UIImage, maxSide: CGFloat) -> CGImage? {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longest = max(pixelSize.width, pixelSize.height)
        guard longest > maxSide else { return image.cgImage }
        let scale = maxSide / longest
        let size = CGSize(width: (pixelSize.width * scale).rounded(), height: (pixelSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }
}

/// Draws an SVG picture into an image, which iOS has no decoder for: a web view lays it out at its own size and is
/// photographed once.
@MainActor
enum InkSVGRasterizer {
    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?

        func finish() {
            continuation?.resume()
            continuation = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
    }

    static func looksLikeSVG(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(1024), encoding: .utf8) else { return false }
        return head.range(of: "<svg", options: .caseInsensitive) != nil
    }

    static func rasterize(_ data: Data, maxSide: CGFloat) async -> CGImage? {
        let page = """
        <html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html, body { margin: 0; background: transparent; } img { display: block; }</style></head>
        <body><img id="picture" src="data:image/svg+xml;base64,\(data.base64EncodedString())"></body></html>
        """
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1024), configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            webView.loadHTMLString(page, baseURL: nil)
        }
        let measure = "(function() { var i = document.getElementById('picture'); return i && i.naturalWidth ? [i.naturalWidth, i.naturalHeight] : null; })()"
        guard let size = (try? await webView.evaluateJavaScript(measure)) as? [Double], size.count == 2, size[0] >= 1, size[1] >= 1 else { return nil }
        let width = CGFloat(size[0])
        let height = CGFloat(size[1])
        webView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: width, height: height)
        // A small picture is photographed larger than its own size, so it stays sharp when the note is zoomed.
        let pixelWidth = min(maxSide, max(width, 1200)) * (width >= height ? 1 : width / height)
        snapshot.snapshotWidth = NSNumber(value: Double(pixelWidth / webView.traitCollection.displayScale.clamped(to: 1...3)))
        snapshot.afterScreenUpdates = true
        return (try? await webView.takeSnapshot(configuration: snapshot))?.cgImage
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
