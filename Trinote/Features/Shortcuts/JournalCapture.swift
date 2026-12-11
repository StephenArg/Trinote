import Foundation

/// "Add to Today's Journal": text added to the end of a journal day note.
enum JournalCapture {
    /// One capture. It is written to the day note of the day it was captured on, even when that happens later
    /// (`JournalCaptureQueue`).
    struct Entry: Codable, Sendable, Identifiable, Equatable {
        let id: UUID
        /// The text to add; empty while `sealedText` holds it.
        var text: String
        /// Starts the text with the time it was captured.
        let addTime: Bool
        let capturedAt: Date
        /// The journal day, `yyyy-MM-dd` in the device's time zone when captured.
        let isoDay: String
        let timeZoneIdentifier: String
        /// The server the capture belongs to (`ServerProfile.id`).
        let profileId: String
        /// Why the last attempt to add it failed for good (a non-text day note, a server refusal); nil while it is
        /// only waiting.
        var lastError: String?
        /// Add to Today's Journal with a Workspace: that workspace's own journal (`#workspaceCalendarRoot`, else
        /// `#calendarRoot` inside it), or the main journal when it has none. Nil: the hoisted note's, as before.
        let workspaceNoteId: String?
        /// Append to Note: the note the text goes to the end of, instead of a journal day.
        let targetNoteId: String?
        /// That note's title when it was picked, for Settings' waiting list (a placeholder for a protected note).
        let targetTitle: String?
        /// The text sealed with `CaptureSeal` while it waits for a protected note: only protected notes unlocked on
        /// this device open it again. Nil for text stored as typed.
        var sealedText: String?

        init(
            id: UUID = UUID(),
            text: String,
            addTime: Bool,
            capturedAt: Date = Date(),
            timeZone: TimeZone = .current,
            profileId: String,
            workspaceNoteId: String? = nil,
            targetNoteId: String? = nil,
            targetTitle: String? = nil
        ) {
            self.id = id
            self.text = text
            self.addTime = addTime
            self.capturedAt = capturedAt
            self.isoDay = TodaysJournalNote.localISODay(capturedAt, timeZone: timeZone)
            self.timeZoneIdentifier = timeZone.identifier
            self.profileId = profileId
            self.lastError = nil
            self.workspaceNoteId = workspaceNoteId
            self.targetNoteId = targetNoteId
            self.targetTitle = targetTitle
            self.sealedText = nil
        }

        var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }

        var isSealed: Bool { sealedText != nil }

        /// Captures for the same note (or the same journal) keep their order: while one waits for protected notes to
        /// be unlocked, the later ones for that destination wait behind it, and others go ahead.
        var destinationKey: String {
            if let targetNoteId { return "note:\(targetNoteId)" }
            return "journal:\(workspaceNoteId ?? "")"
        }
    }

    /// Writes `entry` at the end of its day's journal note (made by the server when it doesn't exist yet) and returns
    /// that note. A protected note is only written while protected notes are unlocked.
    static func append(
        _ entry: Entry,
        client: any TriliumClientProtocol,
        protectedSessionActive: Bool
    ) async throws -> NoteIdTitle {
        let calendarRootId: String?
        if let workspaceNoteId = entry.workspaceNoteId {
            // The chosen workspace's own journal, else the main one.
            calendarRootId = await JournalScope.scopedRootId(hoistedNoteId: workspaceNoteId, profileId: entry.profileId, client: client)
        } else {
            // A hoisted note with its own journal keeps captures there, as the Today tab shows them.
            calendarRootId = await JournalScope.scopedRootId(profileId: entry.profileId, client: client)
        }
        if !protectedSessionActive,
           try await dayNoteWouldBeMadeInProtectedJournal(day: entry.isoDay, calendarRootId: calendarRootId, client: client) {
            throw ShortcutError.journalNoteProtected
        }
        let note = try await client.getOrCreateDayNote(onISODay: entry.isoDay, calendarRootId: calendarRootId)
        if let type = note.type, type != "text" {
            throw ShortcutError.journalNoteNotText
        }
        if note.isProtected, !protectedSessionActive {
            throw ShortcutError.journalNoteProtected
        }
        let data = try await client.getNoteContent(note.noteId)
        let existing = String(data: data, encoding: .utf8) ?? ""
        let html = appendedHTML(existing: existing, entry: entry)
        try await client.updateNoteContent(note.noteId, content: Data(html.utf8), contentType: "text/html")
        return note
    }

    /// Whether asking the server for `day`'s note now would put the text in a readable note inside a protected
    /// journal. Outside a protected session Trilium makes a missing day note (and its month and year notes)
    /// unprotected even under protected ones (`isProtected: parent.isProtected && isProtectedSessionAvailable()`),
    /// so a capture would land in a new readable note. True when the day note doesn't exist yet and the month or year
    /// note it would go under, or the journal itself, is protected. The capture then waits for the unlock, when the
    /// server makes the day note protected, with the journal's template. An existing day note is left to the caller,
    /// which checks its own `isProtected`. Only a lookup: nothing is made here.
    ///
    /// With no journal given, the server picks the first `#calendarRoot` it finds, so every one is looked at: a
    /// doubtful case waits for the unlock rather than risk a readable note.
    static func dayNoteWouldBeMadeInProtectedJournal(
        day: String,
        calendarRootId: String?,
        client: any TriliumClientProtocol
    ) async throws -> Bool {
        do {
            let roots: [String]
            if let calendarRootId {
                roots = [calendarRootId]
            } else {
                let found = try await client.searchNoteIds(query: "#calendarRoot", ancestorNoteId: nil)
                roots = Array(found.filter { !$0.hasPrefix("_") }.prefix(5))
            }
            for rootId in roots {
                let dayNotes = try await client.searchNoteIds(query: "#dateNote=\"\(day)\"", ancestorNoteId: rootId)
                if !dayNotes.isEmpty { continue }
                // Week and quarter notes sit between these; the month and year decide for them.
                let month = try await client.searchNoteIds(query: "#monthNote=\"\(day.prefix(7))\"", ancestorNoteId: rootId)
                let year = try await client.searchNoteIds(query: "#yearNote=\"\(day.prefix(4))\"", ancestorNoteId: rootId)
                for noteId in Array(month.prefix(1)) + Array(year.prefix(1)) + [rootId] {
                    if try await isProtectedNote(noteId, client: client) { return true }
                }
            }
            return false
        } catch {
            // Offline or signed out: the capture waits anyway and the check runs again with the next try.
            if ShortcutError.from(error).keepsJournalCapture { throw error }
            // Any other refusal leaves it to the server, as before this check.
            Log.sync.error("Couldn't check whether today's journal note would be protected: \(error)")
            return false
        }
    }

    private static func isProtectedNote(_ noteId: String, client: any TriliumClientProtocol) async throws -> Bool {
        do {
            let note = try await client.getNote(noteId)
            return note.isProtected && !note.isDeleted
        } catch {
            if case .notFound = APIError.from(error) { return false }
            throw error
        }
    }

    /// The note's HTML with `entry` added as new paragraphs at the end. An empty body (as a new day note has) is
    /// replaced rather than kept as a blank first line.
    static func appendedHTML(existing: String, entry: Entry, locale: Locale = .current) -> String {
        let addition = paragraphsHTML(for: entry, locale: locale)
        let body = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEmptyBody(body) { return addition }
        return body + addition
    }

    /// `entry` as text-note paragraphs: blank lines start a new paragraph, single line breaks stay line breaks.
    static func paragraphsHTML(for entry: Entry, locale: Locale = .current) -> String {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entry.addTime else { return PlainTextToNoteHTML.convert(text) }
        return PlainTextToNoteHTML.convert("\(timePrefix(entry.capturedAt, timeZone: entry.timeZone, locale: locale)) – \(text)")
    }

    /// The capture time as the locale writes hours and minutes (`14:05`, `2:05 PM`).
    static func timePrefix(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }

    /// Bodies the editor and Trilium leave in an empty text note.
    static func isEmptyBody(_ html: String) -> Bool {
        let compact = html.replacingOccurrences(of: " ", with: "").lowercased()
        return ["", "<p></p>", "<p><br></p>", "<p><br/></p>", "<p>&nbsp;</p>"].contains(compact)
    }
}
