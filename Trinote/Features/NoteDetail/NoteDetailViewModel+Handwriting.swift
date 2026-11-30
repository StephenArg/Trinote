import Foundation
import PDFKit

/// Trilium v0.108's ways into a handwriting note from another note: a canvas converted in place, and a PDF (a file
/// note or an attachment) annotated by hand in a handwriting note of its own.
extension NoteDetailViewModel {
    var supportsHandwriting: Bool {
        TriliumServerCompatibility.supportsHandwriting(appState.serverAppInfo)
    }

    /// The note ⋯ menu's Convert to Handwriting Note, offered for a canvas, as Trilium's note actions do.
    var canConvertToHandwriting: Bool {
        serverNoteType == NoteType.canvas.rawValue && supportsHandwriting && note?.isContentWritable == true
            && !needsProtectedSession
    }

    /// The note ⋯ menu's Annotate by Hand, offered for a PDF file note.
    var canAnnotatePDFByHand: Bool {
        serverNoteType == NoteType.file.rawValue && Self.isPDF(note?.mime) && supportsHandwriting && !needsProtectedSession
    }

    /// An attachment row's Annotate by Hand, offered for a PDF.
    func canAnnotateByHand(_ attachment: AttachmentItem) -> Bool {
        Self.isPDF(attachment.mime) && supportsHandwriting && !needsProtectedSession
    }

    private static func isPDF(_ mime: String?) -> Bool {
        mime?.trimmingCharacters(in: .whitespaces).lowercased() == "application/pdf"
    }

    /// Makes this canvas note a handwriting note on the server, which saves a revision of the canvas first. Returns how
    /// many elements were left out, or `nil` when it didn't happen (the error is shown).
    func convertToHandwriting() async -> Int? {
        guard let client, isOnline, let profileId = serverProfileId else {
            presentHandwritingError(String(localized: "Connect to your server to convert the note.", comment: "Convert canvas to handwriting offline"))
            return nil
        }
        guard !isEditing, !isSaving else { return nil }
        // A canvas change still on its way up would land on the handwriting note as its content.
        if persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
            appState.backgroundSyncPendingChanges()
            presentHandwritingError(String(
                localized: "This note still has changes waiting to upload. Try again in a moment.",
                comment: "Change note type while queued changes are pending"
            ))
            return nil
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let skipped = try await client.convertNoteToHandwriting(noteId)
            if hasDraft { discardDraft() }
            await refresh(force: true)
            await loadAttachments()
            return skipped
        } catch {
            Log.api.error("Failed to convert a canvas to handwriting: \(error)")
            presentHandwritingError(APIError.from(error).localizedDescription)
            return nil
        }
    }

    /// The handwriting note that annotates this PDF file note, or the PDF `attachment`: the one made before, or a new
    /// child of this note with a sheet for each page. `nil` when there is none (the error is shown).
    func annotatePDFByHand(attachment: AttachmentItem? = nil) async -> String? {
        guard let client, isOnline else {
            presentHandwritingError(String(localized: "Connect to your server to annotate the PDF.", comment: "Annotate a PDF by hand offline"))
            return nil
        }
        let title = attachment?.title ?? note?.title ?? ""
        let sourceNoteId = attachment == nil ? noteId : nil
        isSaving = true
        defer { isSaving = false }
        // The server answers with the note made before without the pages, so the PDF is only read for a new one.
        if let existing = try? await client.annotatePDF(noteId: sourceNoteId, attachmentId: attachment?.attachmentId, sheets: []) {
            return existing.noteId
        }
        do {
            let data: Data
            if let attachment {
                data = try await client.getAttachmentContent(attachment.attachmentId)
            } else {
                data = try await client.getNoteContent(noteId)
            }
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
                presentHandwritingError(Self.annotateFailed(title))
                return nil
            }
            let sheets = HandwritingEditorView.sheetSizes(of: pdf).map { [Double($0.width), Double($0.height)] }
            let response = try await client.annotatePDF(noteId: sourceNoteId, attachmentId: attachment?.attachmentId, sheets: sheets)
            if response.created {
                await loadChildNotes()
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": noteId])
            }
            return response.noteId
        } catch {
            Log.api.error("Failed to annotate a PDF by hand: \(error)")
            presentHandwritingError(Self.annotateFailed(title))
            return nil
        }
    }

    private static func annotateFailed(_ title: String) -> String {
        String(
            localized: "The PDF “\(title)” could not be opened for annotation.",
            comment: "Annotate a PDF by hand: the PDF couldn't be read or the note made"
        )
    }

    private func presentHandwritingError(_ message: String) {
        saveError = message
        showSaveError = true
    }
}
