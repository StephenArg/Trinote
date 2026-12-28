import Foundation

/// Answers the calls a Trilium frontend script makes to its `api` (`script-runner.html` asks for each one by name),
/// through the server: frontend scripts only run online.
@MainActor
struct ScriptAPIBridge {
    let client: any TriliumClientProtocol
    /// The script note that was run (Trilium's `startNote`).
    let startNoteId: String
    /// Trilium runs frontend scripts in strict mode since v0.109.
    var isStrict = false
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
            "isStrict": .bool(isStrict),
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

        case "changeAttribute":
            let noteId = args["noteId"]?.stringValue ?? ""
            let type = args["type"]?.stringValue ?? "label"
            let name = args["name"]?.stringValue ?? ""
            let value = args["value"]?.stringValue
            if args["isRemoved"]?.boolValue == true {
                if let value {
                    let matching = try await client.getNote(noteId).attributes.filter {
                        $0.noteId == noteId && $0.type == type && $0.name == name && $0.value == value
                    }
                    for attribute in matching {
                        try await client.deleteAttribute(noteId: noteId, attributeId: attribute.attributeId)
                    }
                } else {
                    try await client.changeNoteAttributes(noteId: noteId, [AttributeChange(type: type, name: name, value: nil, attributeId: nil)])
                }
            } else {
                try await client.changeNoteAttributes(noteId: noteId, [AttributeChange(type: type, name: name, value: value ?? "", attributeId: nil)])
            }
            session.serverChangedNotes()
            return Self.noteJSON(NoteItem(from: try await client.getNote(noteId)))

        case "createReminder":
            let created = try await route("POST", "/api/reminders/create", .object([
                "noteId": args["noteId"] ?? .null, "reminder": args["reminder"] ?? .null,
            ]))
            session.serverChangedNotes()
            return created

        case "searchForReminders":
            return try await route("POST", "/api/reminders/search", .object([
                "range": args["range"] ?? .null, "params": args["params"] ?? .null,
            ]))

        case "getReminders":
            return try await route("GET", "/api/reminders/note/\(Self.pathSegment(args["noteId"]))")

        case "removeReminder":
            let answer = try await route("POST", "/api/reminders/remove", .object(["definition": args["definition"] ?? .null]))
            session.serverChangedNotes()
            return answer["isRemoved"] ?? .bool(false)

        case "createNotification":
            let answer = try await route("POST", "/api/notifications", args["input"] ?? .null, nilFor: ["category-off"])
            return answer["notification"] ?? .null

        case "updateNotification":
            var body: [String: JSONValue] = ["patch": args["patch"] ?? .null]
            if let revision = args["revision"]?.stringValue { body["expected"] = .string(revision) }
            let answer = try await route(
                "PATCH", "/api/notifications/\(Self.pathSegment(args["id"]))", .object(body), nilFor: ["stale-revision", "not-found"]
            )
            return answer["notification"] ?? .null

        case "dismissNotification":
            guard let id = args["id"]?.stringValue else { return .null }
            var raisedAt = args["raisedAt"]?.stringValue
            if raisedAt == nil {
                raisedAt = try await notifications { $0["id"]?.stringValue == id }.first?["raisedAt"]?.stringValue
            }
            guard let raisedAt else { return .null }
            return try await route("POST", "/api/notifications/dismiss", .object([
                "refs": .array([.object(["id": .string(id), "raisedAt": .string(raisedAt)])]), "reason": .string("handler"),
            ]))

        case "getNotifications":
            if let id = args["id"]?.stringValue {
                return .array(try await notifications { $0["id"]?.stringValue == id })
            }
            let tag = args["tag"]?.stringValue
            return .array(try await notifications { $0["tag"]?.stringValue == tag })

        case "putTransientNotification":
            var body: [String: JSONValue] = ["notification": args["notification"] ?? .null]
            if let token = args["token"]?.stringValue { body["token"] = .string(token) }
            let answer = try await route("PUT", "/api/notifications/transient/\(Self.pathSegment(args["id"]))", .object(body))
            return answer["token"] ?? .null

        case "dismissTransientNotification":
            return try await route(
                "DELETE", "/api/notifications/transient/\(Self.pathSegment(args["id"]))", .object(["token": args["token"] ?? .null])
            )

        case "sync":
            await sync()
            return .null

        default:
            throw ScriptAPIError(message: String(localized: "api.\(name) isn’t available in Trinote", comment: "Run sheet: a frontend script called an api function Trinote doesn't offer; the placeholder is its name"))
        }
    }

    /// One reminder or notification route. A refusal reaches the script as Trilium's own code (`date-passed`), which
    /// scripts compare; the codes in `nilFor` mean there is nothing to give back.
    private func route(
        _ method: String, _ path: String, _ body: JSONValue? = nil, query: [String: String]? = nil, nilFor codes: Set<String> = []
    ) async throws -> JSONValue {
        do {
            return try await client.scriptRoute(method: method, path: path, query: query, body: body, scriptNoteId: startNoteId)
        } catch let refusal as TriliumNotificationAPIError {
            if codes.contains(refusal.code) { return .null }
            throw ScriptAPIError(message: refusal.code)
        }
    }

    /// The stored notifications that match, newest first.
    private func notifications(where matches: (JSONValue) -> Bool) async throws -> [JSONValue] {
        var found: [JSONValue] = []
        var cursor: String?
        // Trilium stores at most about a thousand, 200 to a page.
        for _ in 0..<20 {
            let page = try await route("GET", "/api/notifications", query: cursor.map { ["after": $0] })
            found += (page["notifications"]?.arrayValue ?? []).filter(matches)
            cursor = page["next"]?.stringValue
            if cursor == nil { break }
        }
        return found
    }

    nonisolated private static func pathSegment(_ value: JSONValue?) -> String {
        (value?.stringValue ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? ""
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
