import Foundation

/// Answers the calls a Trilium frontend script makes to its `api` (`script-runner.html` asks for each one by name),
/// through the server: frontend scripts only run online.
@MainActor
struct ScriptAPIBridge {
    let client: any TriliumClientProtocol
    /// The script note that was run (Trilium's `startNote`).
    let startNoteId: String
    /// A pull, so what a script changed on the server shows here.
    var sync: () async -> Void

    /// The worker's context: the bundle's notes (for `require` and each module's `api.currentNote`) and the server's
    /// script switches.
    func context(for bundle: ScriptBundle, startNote: NoteItem, options: TriliumOptionsResponse?, notePath: String?) async -> JSONValue {
        var notes: [String: JSONValue] = [startNote.noteId: Self.noteJSON(startNote)]
        for noteId in bundle.allNoteIds where notes[noteId] == nil {
            if let note = try? await client.getNote(noteId) {
                notes[noteId] = Self.noteJSON(NoteItem(from: note))
            }
        }
        var switches: [String: JSONValue] = [:]
        if let value = options?.values["backendScriptingEnabled"] { switches["backendScriptingEnabled"] = .bool(value != "false") }
        if let value = options?.values["sqlConsoleEnabled"] { switches["sqlConsoleEnabled"] = .bool(value != "false") }
        var context: [String: JSONValue] = [
            "notes": .object(notes),
            "startNote": Self.noteJSON(startNote),
            "options": .object(switches),
        ]
        if let notePath { context["notePath"] = .string(notePath) }
        return .object(context)
    }

    /// One `api` call; a thrown error reaches the script as an `Error` with the same message.
    func handle(name: String, args: JSONValue, session: ScriptRunSession) async -> Result<JSONValue, Error> {
        do {
            return .success(try await perform(name: name, args: args, session: session))
        } catch {
            return .failure(ScriptAPIError(message: ScriptRunSession.message(for: error)))
        }
    }

    private func perform(name: String, args: JSONValue, session: ScriptRunSession) async throws -> JSONValue {
        switch name {
        case "getNotes":
            let ids = (args["noteIds"]?.arrayValue ?? []).compactMap(\.stringValue)
            var found: [JSONValue] = []
            for noteId in ids {
                if let note = try? await client.getNote(noteId), !note.isDeleted {
                    found.append(Self.noteJSON(NoteItem(from: note)))
                } else {
                    found.append(.null)
                }
            }
            return .array(found)

        case "getNoteContent":
            guard let noteId = args["noteId"]?.stringValue else { return .null }
            let data = try await client.getNoteContent(noteId)
            return .string(String(decoding: data, as: UTF8.self))

        case "search":
            let query = args["query"]?.stringValue ?? ""
            let response = try await client.searchNotes(
                query: query, fastSearch: false, includeArchived: false, ancestorNoteId: nil,
                orderBy: nil, orderDirection: nil, limit: 200
            )
            return .array(response.results.map { Self.noteJSON(NoteItem(from: $0)) })

        case "runOnBackend":
            let request = ScriptExecRequest(
                script: args["script"]?.stringValue ?? "",
                params: args["params"]?.arrayValue ?? [],
                startNoteId: startNoteId,
                currentNoteId: args["currentNoteId"]?.stringValue ?? startNoteId,
                originEntityName: nil,
                originEntityId: nil,
                transactional: args["transactional"]?.boolValue ?? true
            )
            let result = try await client.executeScript(request)
            session.serverChangedNotes()
            return result ?? .null

        case "alert":
            await session.ask(.alert(message: args["message"]?.stringValue ?? ""))
            return .null

        case "confirm":
            let confirmed = await session.ask(.confirm(message: args["message"]?.stringValue ?? ""))
            return .bool(confirmed != nil)

        case "prompt":
            let answer = await session.ask(.prompt(
                title: args["title"]?.stringValue,
                message: args["message"]?.stringValue ?? "",
                defaultValue: args["defaultValue"]?.stringValue ?? ""
            ))
            return answer.map(JSONValue.string) ?? .null

        case "openNote":
            guard let noteId = Self.noteId(fromPath: args["notePath"]?.stringValue ?? "") else {
                throw ScriptAPIError(message: String(localized: "No note to open.", comment: "Run sheet: api.activateNote got an empty note path"))
            }
            let title = (try? await client.getNote(noteId))?.title
            session.openWhenFinished(noteId: noteId, title: title)
            return .null

        case "createNote":
            guard let parentId = Self.noteId(fromPath: args["parentNotePath"]?.stringValue ?? "") else {
                throw ScriptAPIError(message: String(localized: "api.createNote needs a parent note.", comment: "Run sheet: api.createNote got no parent"))
            }
            let type = args["type"]?.stringValue ?? "text"
            let mime = args["mime"]?.stringValue ?? Self.defaultMime(forType: type)
            let created = try await client.createChildNoteWithContent(
                parentNoteId: parentId,
                title: args["title"]?.stringValue ?? String(localized: "new note", comment: "Title of a note a script made without one, as in Trilium"),
                noteType: type,
                mime: mime,
                body: Data((args["content"]?.stringValue ?? "").utf8),
                isProtected: false
            )
            session.serverChangedNotes()
            if args["activate"]?.boolValue == true {
                session.openWhenFinished(noteId: created.note.noteId, title: created.note.title)
            }
            return Self.noteJSON(NoteItem(from: created.note))

        case "dateNote":
            let date = args["date"]?.stringValue ?? ""
            let found: NoteIdTitle
            switch args["kind"]?.stringValue {
            case "day": found = try await client.getOrCreateDayNote(onISODay: date)
            case "weekFirstDay": found = try await client.getCalendarNote(kind: .weekFirstDay, value: date)
            case "week": found = try await client.getCalendarNote(kind: .week, value: date)
            case "month": found = try await client.getCalendarNote(kind: .month, value: date)
            case "quarter": found = try await client.getCalendarNote(kind: .quarter, value: date)
            case "year": found = try await client.getCalendarNote(kind: .year, value: date)
            default: return .null
            }
            session.serverChangedNotes()
            let note = try await client.getNote(found.noteId)
            return Self.noteJSON(NoteItem(from: note))

        case "sync":
            await sync()
            return .null

        default:
            throw ScriptAPIError(message: String(localized: "api.\(name) isn’t available in Trinote", comment: "Run sheet: a frontend script called an api function Trinote doesn't offer; the placeholder is its name"))
        }
    }

    /// A note as the worker's note objects read it: Trilium's field names, with inherited attributes included (as
    /// Trilium's `getLabelValue` finds them).
    nonisolated static func noteJSON(_ note: NoteItem) -> JSONValue {
        let attributes = (note.attributes + note.inheritedAttributes).map { attribute in
            JSONValue.object([
                "type": .string(attribute.type.rawValue),
                "name": .string(attribute.name),
                "value": .string(attribute.value),
                "isInheritable": .bool(attribute.isInheritable),
                "noteId": .string(attribute.noteId),
            ])
        }
        return .object([
            "noteId": .string(note.noteId),
            "title": .string(note.title),
            "type": .string(note.serverTypeName ?? note.type.triliumStorageType),
            "mime": .string(note.mime),
            "isProtected": .bool(note.isProtected),
            "dateCreated": .string(note.dateCreated),
            "dateModified": .string(note.dateModified),
            "attributes": .array(attributes),
            "childNoteIds": .array(note.childNoteIds.map(JSONValue.string)),
            "parentNoteIds": .array(note.parentNoteIds.map(JSONValue.string)),
        ])
    }

    /// The note a Trilium note path (`root/abc/def`, `#root/abc?ntxId=…`) ends at.
    nonisolated static func noteId(fromPath path: String) -> String? {
        var text = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if let query = text.firstIndex(where: { $0 == "?" || $0 == "&" }) { text = String(text[..<query]) }
        let last = text.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty ? nil : last
    }

    nonisolated private static func defaultMime(forType type: String) -> String {
        switch type {
        case "text": "text/html"
        case "code": "text/plain"
        case "canvas", "mindMap", "spreadsheet", "relationMap", "geoMap": "application/json"
        default: ""
        }
    }
}

/// An `api` call that failed; its message is what the script's `Error` says.
struct ScriptAPIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
