import Foundation

/// "Append to Note": text added to the end of a chosen text note.
enum NoteAppend {
    /// Writes `entry` at the end of its target note and returns that note. A protected note is only written while
    /// protected notes are unlocked.
    static func append(
        _ entry: JournalCapture.Entry,
        client: any TriliumClientProtocol,
        protectedSessionActive: Bool
    ) async throws -> NoteIdTitle {
        guard let noteId = entry.targetNoteId else { throw ShortcutError.noteNotFound }
        let note: NoteResponse
        do {
            note = try await client.getNote(noteId)
        } catch {
            if case .notFound = APIError.from(error) { throw ShortcutError.noteNotFound }
            throw error
        }
        if note.isDeleted { throw ShortcutError.noteNotFound }
        if note.type != "text" { throw ShortcutError.noteNotText }
        if note.isProtected, !protectedSessionActive { throw ShortcutError.noteProtected }
        let data = try await client.getNoteContent(noteId)
        let existing = String(data: data, encoding: .utf8) ?? ""
        let html = JournalCapture.appendedHTML(existing: existing, entry: entry)
        try await client.updateNoteContent(noteId, content: Data(html.utf8), contentType: "text/html")
        return NoteIdTitle(noteId: noteId, title: note.title, isProtected: note.isProtected, type: note.type)
    }
}
