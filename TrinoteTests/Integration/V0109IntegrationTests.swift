import PDFKit
import XCTest
@testable import Trinote

/// Against a throwaway Trilium v0.109 on the Mac (`TRINOTE_IT_V0109`, skipped without one): what Trinote writes there
/// and what the server makes of it. Never point it at a server with real notes.
@MainActor
final class V0109IntegrationTests: XCTestCase {
    private static let base = ProcessInfo.processInfo.environment["TRINOTE_IT_V0109"] ?? "http://127.0.0.1:38109"
    private static let password = "probe-pass-109"
    private static var shared: AppState?

    var app: AppState!
    var client: (any TriliumClientProtocol)!

    override func setUp() async throws {
        let deadline = Date().addingTimeInterval(20)
        while !PersistenceManager.isInitialized, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        var request = URLRequest(url: try XCTUnwrap(URL(string: Self.base + "/api/health-check")))
        request.timeoutInterval = 2
        let isUp = (try? await URLSession.shared.data(for: request)) != nil
        try XCTSkipUnless(isUp, "no Trilium v0.109 at \(Self.base)")
        if Self.shared == nil {
            // Profiles of earlier runs on this simulator; Trinote keeps only so many.
            for old in (try? PersistenceManager.shared.fetchServerProfiles()) ?? [] where old.id.hasPrefix("it109-") {
                try? PersistenceManager.shared.clearCache(for: old.id)
                try? PersistenceManager.shared.deleteProfile(old)
            }
            let profile = ServerProfile(id: "it109-\(UUID().uuidString.prefix(8))", name: "Integration", baseURL: Self.base)
            OfflineCacheSettings(hasChosenFirstSync: true).save(profileId: profile.id)
            let app = AppState()
            try await app.loginWithPassword(Self.password, rememberMe: false, profile: profile)
            Self.shared = app
        }
        app = Self.shared
        client = try XCTUnwrap(app.client)
        let info = try await client.getAppInfo()
        XCTAssertTrue(TriliumServerCompatibility.usesV0109(info))
        let start = Date().addingTimeInterval(20)
        while !app.isOnline || app.serverAppInfo == nil, Date() < start { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func labels(_ noteId: String) async throws -> [String: String] {
        let note = try await client.getNote(noteId)
        return Dictionary(note.attributes.filter { $0.type == "label" }.map { ($0.name, $0.value) }) { first, _ in first }
    }

    private func makeNote(_ kind: NewNoteKind, title: String, parent: String = "root") async throws -> String {
        let profileId = try XCTUnwrap(app.activeProfile?.id)
        let (localId, _) = try PersistenceManager.shared.createOfflineChildNote(
            parentNoteId: parent, title: title, noteType: kind.triliumStorageType, mime: kind.creationMime,
            initialContent: kind.creationInitialContent, serverProfileId: profileId, initialAttributes: kind.creationInitialAttributes
        )
        await app.flushPendingLocalChangesIfPossible()
        let noteId = app.serverNoteId(for: localId)
        XCTAssertNotEqual(noteId, localId, "the note didn't reach the server")
        return noteId
    }

    /// A frontend script note run as the Run button runs it, against the server's own routes.
    func testScriptsUseLabelsRemindersAndNotifications() async throws {
        let client = try XCTUnwrap(client)
        let code = """
        const id = api.startNote.noteId;
        await api.setLabel(id, 'status', 'one');
        await api.setLabel(id, 'status', 'two');
        await api.setRelation(id, 'friend', 'root');
        api.log(api.startNote.getLabelValue('status'), api.startNote.getRelationValue('friend'));
        await api.removeRelation(id, 'friend', 'other');
        api.log(api.startNote.hasRelation('friend'));
        await api.removeRelation(id, 'friend');
        await api.removeLabel(id, 'status');
        api.log(api.startNote.hasRelation('friend'), api.startNote.hasLabel('status'));
        const made = await api.createReminder(id, { startDate: '2027-05-06', startTime: '09:00', description: 'Call' });
        api.log(made.startDate, (await api.getReminders(id)).length, (await api.searchForReminders('2027-05-06')).length);
        try { await api.createReminder(id, { startDate: 'soon' }); } catch (e) { api.log(e.message); }
        api.log(await api.removeReminder(made), await api.removeReminder(made));
        const card = await api.notifications.create({ id: 'probe-' + id, title: 'Hello', tag: 'probe' });
        api.log(card.title, card.producer === 'script:' + id, (await api.notifications.getById(card.id)).title);
        const changed = await api.notifications.update(card, { title: 'Changed' });
        api.log(changed.title, await api.notifications.update(card, { title: 'Late' }));
        await api.notifications.dismiss(card.id);
        api.log(await api.notifications.getById(card.id));
        const work = api.notifications.createTransientNotification({ title: 'Working', progress: 0.2 });
        work.setProgressLabel('half');
        await new Promise((resolve) => setTimeout(resolve, 600));
        work.dismiss();
        """
        let created = try await client.createChildNoteWithContent(
            parentNoteId: "root", title: "Script \(UUID().uuidString.prefix(4))", noteType: "code",
            mime: "application/javascript;env=frontend", body: Data(code.utf8), isProtected: false
        )
        let note = NoteItem(from: created.note)
        let session = ScriptRunSession(kind: try XCTUnwrap(ScriptRunKind.forNote(note)), note: note, environment: ScriptRunEnvironment(
            client: { client }, isOnline: { true }, source: { code }, serverNoteId: { note.noteId },
            prepareServerCopy: { nil }, isServerV0109: { true }, notePath: { "root/\(note.noteId)" }, sync: {}
        ))
        session.start()
        let deadline = Date().addingTimeInterval(30)
        while session.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(session.failure)
        XCTAssertEqual(session.pieces.map(\.text).joined(), """
        two root
        true
        false false
        2027-05-06 1 1
        invalid-date
        true false
        Hello true Hello
        Changed null
        null

        """)
        let plugins = try await client.getPlugins()
        XCTAssertEqual(plugins, [])
        try await client.deleteNote(note.noteId, eraseNotes: true)
    }

    /// Every kind of export of a small subtree, as the Export sheet asks for it.
    func testExports() async throws {
        let client = try XCTUnwrap(client)
        let parentId = try await makeNote(.text, title: "Export: É & co \(UUID().uuidString.prefix(4))")
        try await client.updateNoteContent(parentId, content: Data("<p>Hello <strong>there</strong></p>".utf8), contentType: "text/html")
        _ = try await client.createChildNoteWithContent(
            parentNoteId: parentId, title: "script.py", noteType: "code", mime: "text/x-python", body: Data("print(1)".utf8), isProtected: false
        )
        let note = NoteItem(from: try await client.getNote(parentId))
        let exporter = NoteExporter(appState: app)
        func bytes(_ format: NoteExportFormat, of item: NoteItem) async throws -> (name: String, data: Data) {
            let url = try await exporter.export(item, branchId: nil, format: format)
            return (url.lastPathComponent, try Data(contentsOf: url))
        }
        let zip = Data([0x50, 0x4B])
        for format in [NoteExportFormat.subtreeHTML, .subtreeMarkdown, .subtreeShare, .docx] {
            let file = try await bytes(format, of: note)
            XCTAssertTrue(file.data.starts(with: zip), "\(format)")
            XCTAssertTrue(file.name.contains("É & co"), file.name)
            XCTAssertTrue(file.name.hasSuffix("." + (format.fileExtension ?? "")), file.name)
        }
        let opml = try await bytes(.subtreeOPML, of: note)
        XCTAssertTrue(String(decoding: opml.data, as: UTF8.self).contains("<opml"))
        let markdown = try await bytes(.markdown, of: note)
        XCTAssertEqual(String(decoding: markdown.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "Hello **there**")
        let html = try await bytes(.html, of: note)
        XCTAssertTrue(String(decoding: html.data, as: UTF8.self).contains("<strong>there</strong>"))
        let childId = try XCTUnwrap(note.childNoteIds.first)
        let code = try await bytes(.original, of: NoteItem(from: try await client.getNote(childId)))
        XCTAssertEqual(code.name, "script.py")
        XCTAssertEqual(code.data, Data("print(1)".utf8))
        // A refusal says why.
        do {
            _ = try await client.downloadExport(path: "/api/branches/nothing/export/subtree/html/t1", to: ExportFolder.make(), fallbackName: "x")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertTrue(APIError.from(error).localizedDescription.contains("nothing"), "\(error)")
        }
        ExportFolder.removeAll()
        try await client.deleteNote(parentId, eraseNotes: true)
    }

    /// Files put into a note as the Import sheet puts them, and a subtree that goes out and comes back.
    func testImports() async throws {
        let client = try XCTUnwrap(client)
        let targetId = try await makeNote(.text, title: "Import \(UUID().uuidString.prefix(4))")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let importer = NoteImporter(appState: app)
        var steps: [NoteImporter.Progress] = []
        func run(_ name: String, _ data: Data, _ options: NoteImportOptions = .init()) async throws -> NoteItem {
            let file = folder.appendingPathComponent(UUID().uuidString)
            try data.write(to: file)
            let noteId = try await importer.importFile(file, name: name, into: targetId, options: options) { steps.append($0) }
            let note = await importer.fetchImportedNote(noteId)
            return try XCTUnwrap(note)
        }

        let markdown = try await run("Café_notes.md", Data("# Café notes\n\n**bold**".utf8))
        XCTAssertEqual(markdown.title, "Café notes")
        XCTAssertEqual(markdown.type, .text)
        XCTAssertEqual(markdown.parentNoteIds, [targetId])
        let body = String(decoding: try await client.getNoteContent(markdown.noteId), as: UTF8.self)
        XCTAssertTrue(body.contains("<strong>bold</strong>"), body)
        XCTAssertEqual(steps.first, .preparing)
        XCTAssertTrue(steps.contains(.importing(count: 0, total: nil)), "\(steps)")

        let sheet = try await run("numbers.csv", Data("a,b\n1,2".utf8))
        XCTAssertEqual(sheet.type, .spreadsheet)
        var asFile = NoteImportOptions()
        asFile.spreadsheetsAsSpreadsheets = false
        asFile.codeAsCodeNotes = false
        asFile.replacesUnderscores = false
        let plain = try await run("my_numbers.csv", Data("a,b\n1,2".utf8), asFile)
        XCTAssertEqual(plain.type, .file)

        let outline = try await run("list.opml", Data("""
        <?xml version="1.0"?><opml version="2.0"><head><title>List</title></head><body><outline text="One"><outline text="Two"/></outline></body></opml>
        """.utf8))
        let made = try await client.getNote(outline.noteId)
        XCTAssertEqual(made.childNoteIds.count, 1)

        // Out as a ZIP and back in, with its sub-note.
        let note = NoteItem(from: try await client.getNote(outline.noteId))
        let zip = try await NoteExporter(appState: app).export(note, branchId: nil, format: .subtreeHTML)
        let copy = try await run(zip.lastPathComponent, try Data(contentsOf: zip))
        XCTAssertNotEqual(copy.noteId, outline.noteId)
        XCTAssertEqual(copy.title, outline.title)
        XCTAssertEqual(copy.childNoteIds.count, 1)
        ExportFolder.removeAll()

        // A refusal says why.
        do {
            _ = try await run("broken.zip", Data("nothing".utf8))
            XCTFail("expected a refusal")
        } catch let NoteImporter.Problem.refused(reason) {
            XCTAssertFalse(reason.isEmpty)
            XCTAssertFalse(reason.contains("More details"), reason)
        }
        // The tree has them without a reload.
        let profileId = try XCTUnwrap(app.activeProfile?.id)
        XCTAssertNotNil(try PersistenceManager.shared.fetchCachedNote(id: copy.noteId, serverProfileId: profileId))
        try await client.deleteNote(targetId, eraseNotes: true)
    }

    func testArchivingWritesTheLabel() async throws {
        let noteId = try await makeNote(.text, title: "Archive \(UUID().uuidString.prefix(4))")
        try await NoteArchiving.setArchived(true, noteId: noteId, appState: app)
        var current = try await labels(noteId)
        XCTAssertEqual(current["archived"], "")
        try await NoteArchiving.setArchived(false, noteId: noteId, appState: app)
        current = try await labels(noteId)
        XCTAssertNil(current["archived"])
        try await client.deleteNote(noteId, eraseNotes: true)
    }

    /// A calendar over notes with every kind of date, some of them two levels down; the calendar's note id.
    func makeCalendar() async throws -> (id: String, ids: [String: String]) {
        let today = try XCTUnwrap(ReminderIdentity.parseExistingDate(TaskDate.today()))
        func date(_ offset: Int) -> String { ReminderIdentity.formatLocalDate(today + offset) }
        var ids: [String: String] = [:]
        func make(_ title: String, under parent: String = "root", type: String = "text", _ labels: [(String, String)]) async throws -> String {
            let made = try await client.createChildNoteWithContent(
                parentNoteId: parent, title: title, noteType: type, mime: type == "text" ? "text/html" : "", body: Data(), isProtected: false
            ).note.noteId
            for (name, value) in labels {
                try await client.createAttribute(CreateAttributeRequest(
                    noteId: made, type: "label", name: name, value: value, isInheritable: name.hasPrefix("label:"), position: nil
                ))
            }
            ids[title] = made
            return made
        }
        let calendar = try await make("Events \(UUID().uuidString.prefix(4))", type: "book", [
            ("viewType", "calendar"), ("label:place", "promoted,alias=Where,single,text"), ("calendar:weekNumbers", ""),
        ])
        _ = try await client.createAttachment(CreateAttachmentRequest(
            ownerId: calendar, role: "viewConfig", mime: "application/json", title: "calendar.json",
            content: #"{"promotedAttributes":[{"name":"place"},{"name":"gone"}]}"#, position: 0
        ))
        _ = try await make("Dentist", under: calendar, [("startDate", date(0)), ("startTime", "09:30"), ("endTime", "10:15"), ("color", "#4d99e6"), ("place", "Main Street")])
        _ = try await make("Stand-up", under: calendar, [("startDate", date(-20)), ("startTime", "09:00"), ("endTime", "09:45"), ("recurrence", "RRULE:FREQ=DAILY")])
        _ = try await make("Ski trip", under: calendar, [("startDate", date(-2)), ("endDate", date(4)), ("color", "green"), ("iconClass", "bx bx-trip")])
        _ = try await make("Ann", under: calendar, [("startDate", "1990" + date(1).dropFirst(4)), ("recurrence", "RRULE:FREQ=YEARLY"), ("calendar:titleTemplate", "${title} (${years})"), ("color", "#e64db3")])
        _ = try await make("Broken", under: calendar, [("startDate", date(0)), ("recurrence", "every now and then")])
        _ = try await make("Old", under: calendar, [("startDate", date(0)), ("archived", "")])
        _ = try await make("Template", under: calendar, [("startDate", date(0)), ("template", "")])
        let folder = try await make("Work", under: calendar, [])
        _ = try await make("Last Friday", under: folder, [("startDate", "2026-01-30"), ("startTime", "15:00"), ("recurrence", "RRULE:FREQ=MONTHLY;BYDAY=-1FR"), ("color", "orange")])
        _ = try await make("Review", under: folder, [("startDate", date(0)), ("startTime", "09:15"), ("endTime", "11:00"), ("color", "purple")])
        _ = try await make("Deadline", under: folder, [("startDate", date(2)), ("color", "red")])
        // The app follows the server while these are made, so the cache holds some of them until it is done.
        try? await Task.sleep(for: .milliseconds(300))
        await app.runIncrementalSync(maxWaitSeconds: 20)
        return (calendar, ids)
    }

    func testAnEventCalendarShowsItsNotes() async throws {
        let (calendar, ids) = try await makeCalendar()
        let viewModel = NoteDetailViewModel(noteId: calendar, appState: app)
        await viewModel.load()
        let note = try XCTUnwrap(viewModel.note)
        XCTAssertEqual(NoteTypeChange.currentView(for: note), .calendar)
        let model = EventCalendarModel(viewModel: viewModel, appState: app)
        await model.load(note)
        XCTAssertTrue(model.isLoaded)
        XCTAssertEqual(model.mode, .month)
        XCTAssertTrue(model.settings.showsWeekNumbers)
        XCTAssertEqual(model.problems.map(\.title), ["Broken"])
        XCTAssertEqual(
            model.occurrences(on: model.today).map(\.event.title), ["Ski trip", "Stand-up", "Review", "Dentist"]
        )
        XCTAssertEqual(model.occurrences(on: model.today).last?.event.attributes, [.init(name: "Where", value: "Main Street")])
        let ann = try XCTUnwrap(model.occurrences(on: model.today + 1).first { $0.event.title == "Ann" })
        let year = ReminderIdentity.civilDate(model.today + 1).0
        XCTAssertEqual(CalendarTitleTemplate.title(of: ann), "Ann (\(year - 1990))")

        await model.setOption("calendar:hideRoutineEvents", "")
        XCTAssertFalse(model.occurrences(on: model.today).contains { $0.event.title == "Stand-up" })
        model.setMode(.week)
        let deadline = Date().addingTimeInterval(5)
        while !model.occurrences(on: model.today).contains(where: { $0.event.title == "Stand-up" }), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.occurrences(on: model.today).contains { $0.event.title == "Stand-up" })
        try await Task.sleep(for: .seconds(2.5))
        let written = try await labels(calendar)
        XCTAssertEqual(written["calendar:view"], "timeGridWeek")
        XCTAssertEqual(model.source?.parents[try XCTUnwrap(ids["Review"])], ids["Work"])
    }

    func testEventsAreAddedMovedAndSplit() async throws {
        let (calendar, ids) = try await makeCalendar()
        let viewModel = NoteDetailViewModel(noteId: calendar, appState: app)
        await viewModel.load()
        let model = EventCalendarModel(viewModel: viewModel, appState: app)
        await model.load(try XCTUnwrap(viewModel.note))
        let today = model.today, midnight = today * ReminderIdentity.minutesPerDay
        func date(_ offset: Int) -> String { ReminderIdentity.formatLocalDate(today + offset) }
        func occurrence(_ title: String, _ offset: Int = 0) throws -> CalendarOccurrence {
            try XCTUnwrap(model.occurrences(on: today + offset).first { $0.event.title == title }, title)
        }
        model.setMode(.list)

        // A new event with everything the form has.
        var form = EventCalendarModel.EventForm(
            title: "Lunch", dates: .init(isAllDay: false, start: midnight + 12 * 60, hasEnd: true, end: midnight + 13 * 60), color: "red",
            notice: .lead(ReminderDuration(days: 0, minutes: 15))
        )
        var isDone = await model.add(form)
        XCTAssertTrue(isDone, model.errorMessage ?? "")
        let lunch = try occurrence("Lunch").event.noteId
        XCTAssertFalse(lunch.isOfflineLocalNoteId)
        var written = try await labels(lunch)
        XCTAssertEqual(written, ["startDate": date(0), "startTime": "12:00", "endTime": "13:00", "color": "red", "reminder": "", "reminder:notifyBeforeStart": "15m"])
        form = try XCTUnwrap(model.sourceNote(lunch).flatMap(model.form))
        XCTAssertEqual(form.notice, .lead(ReminderDuration(days: 0, minutes: 15)))

        // Changed in the form.
        var changed = form
        changed.title = "Long lunch"
        changed.dates = .init(isAllDay: true, start: midnight, hasEnd: true, end: midnight + ReminderIdentity.minutesPerDay)
        changed.rule = ReminderRepeat(frequency: .yearly)
        changed.color = nil
        changed.countsYears = true
        isDone = await model.save(lunch, from: form, to: changed)
        XCTAssertTrue(isDone, model.errorMessage ?? "")
        written = try await labels(lunch)
        XCTAssertEqual(written["endDate"], date(1))
        XCTAssertNil(written["startTime"])
        XCTAssertNil(written["color"])
        XCTAssertEqual(written["recurrence"], "RRULE:FREQ=YEARLY")
        XCTAssertEqual(CalendarTitleTemplate.title(of: try occurrence("Long lunch")), "Long lunch (0)")

        // Dragged, and back.
        let review = try occurrence("Review")
        await model.move(review, to: review.start + ReminderIdentity.minutesPerDay + 30)
        written = try await labels(review.event.noteId)
        XCTAssertEqual([written["startDate"], written["startTime"], written["endTime"]], [date(1), "09:45", "11:30"])
        await UndoNoticeCenter.shared.notice?.undo?()
        written = try await labels(review.event.noteId)
        XCTAssertEqual([written["startDate"], written["startTime"], written["endDate"], written["endTime"]], [date(0), "09:15", nil, "11:00"])

        // One date of a series dragged: a note of its own, and back.
        let standUp = try occurrence("Stand-up")
        await model.move(standUp, to: standUp.start + 60)
        XCTAssertNil(model.errorMessage)
        let parts = model.occurrences(on: today).filter { $0.event.title == "Stand-up" }
        XCTAssertEqual(parts.map(\.start), [standUp.start + 60])
        XCTAssertFalse(parts[0].event.isRecurring)
        XCTAssertNotEqual(parts[0].event.noteId, standUp.event.noteId)
        written = try await labels(standUp.event.noteId)
        XCTAssertEqual(written["recurrenceException"], date(0))
        await UndoNoticeCenter.shared.notice?.undo?()
        XCTAssertEqual(model.occurrences(on: today).filter { $0.event.title == "Stand-up" }.map(\.start), [standUp.start])

        // Skipped and restored.
        isDone = await model.skip(standUp)
        XCTAssertTrue(isDone)
        XCTAssertFalse(model.occurrences(on: today).contains { $0.event.title == "Stand-up" })
        XCTAssertEqual(model.sourceNote(standUp.event.noteId).map { CalendarEventEdits($0).skippedDays }, [today])
        isDone = await model.restore(today, noteId: standUp.event.noteId)
        XCTAssertTrue(isDone)

        // Split.
        let first = try occurrence("Stand-up", 1)
        XCTAssertTrue(model.canSplit(first))
        isDone = await model.split(first)
        XCTAssertTrue(isDone, model.errorMessage ?? "")
        XCTAssertEqual(try occurrence("Stand-up").event.noteId, standUp.event.noteId)
        XCTAssertNotEqual(try occurrence("Stand-up", 1).event.noteId, standUp.event.noteId)

        // Off the calendar, and gone.
        let deadline = try XCTUnwrap(ids["Deadline"])
        isDone = await model.removeFromCalendar(deadline)
        XCTAssertTrue(isDone)
        written = try await labels(deadline)
        XCTAssertEqual(written, ["color": "red"])
        isDone = await model.delete(review.event.noteId)
        XCTAssertTrue(isDone)
        XCTAssertFalse(model.occurrences(on: today).contains { $0.event.title == "Review" })

        // Every event reminds, unless turned off again.
        await model.setReminderDefaults(start: true, end: true)
        var own = try await client.getNote(calendar).attributes.filter { $0.name.hasPrefix("reminder") }
        XCTAssertEqual(own.map { "\($0.name)=\($0.value) \($0.isInheritable)" }.sorted(), ["reminder:notifyBeforeEnd=on true", "reminder= true"])
        XCTAssertEqual(model.sourceNote(try XCTUnwrap(ids["Dentist"])).flatMap(model.form)?.notice, .atEdge)
        await model.setReminderDefaults(start: false, end: false)
        own = try await client.getNote(calendar).attributes.filter { $0.name.hasPrefix("reminder") }
        XCTAssertEqual(own.map(\.name), [])
        XCTAssertNil(model.errorMessage)
    }

    /// A few notes that link to each other, with a note map note beside them.
    func makeNoteMap() async throws -> (home: String, map: String, ids: [String: String]) {
        var ids: [String: String] = [:]
        func make(_ title: String, under parent: String, type: String = "text", body: String = "", labels: [String: String] = [:]) async throws -> String {
            let id = try await client.createChildNoteWithContent(
                parentNoteId: parent, title: title, noteType: type, mime: type == "text" ? "text/html" : "", body: Data(body.utf8), isProtected: false
            ).note.noteId
            for (name, value) in labels {
                try await client.createAttribute(CreateAttributeRequest(noteId: id, type: "label", name: name, value: value, isInheritable: false, position: nil))
            }
            ids[title] = id
            return id
        }
        func relate(_ from: String, _ name: String, _ to: String) async throws {
            try await client.createAttribute(CreateAttributeRequest(
                noteId: try XCTUnwrap(ids[from]), type: "relation", name: name, value: try XCTUnwrap(ids[to]), isInheritable: false, position: nil
            ))
        }
        let home = try await make("Garden", under: "root")
        for (title, labels) in [("Tomatoes", ["color": "red", "iconClass": "bx bx-leaf"]), ("Soil", ["color": "brown"]), ("Watering", ["iconClass": "bx bx-droplet"]), ("Seeds to order", [:])] {
            _ = try await make(title, under: home, labels: labels)
        }
        let far = try await make("Compost", under: "root")
        _ = try await make("Worms", under: far)
        try await relate("Garden", "contains", "Tomatoes")
        try await relate("Tomatoes", "needs", "Soil")
        try await relate("Tomatoes", "needs", "Watering")
        try await relate("Seeds to order", "for", "Tomatoes")
        try await relate("Soil", "madeOf", "Compost")
        try await relate("Compost", "madeBy", "Worms")
        let map = try await make("Garden map", under: home, type: "noteMap")
        try? await Task.sleep(for: .milliseconds(300))
        await app.runIncrementalSync(maxWaitSeconds: 20)
        return (home, map, ids)
    }

    func testNoteMaps() async throws {
        let (home, map, ids) = try await makeNoteMap()
        func titles(_ model: NoteMapModel) -> Set<String> {
            Set(ids.filter { entry in model.graph?.nodes.contains { $0.id == entry.value } == true }.keys)
        }
        // Any note: what it links to, step by step.
        let viewModel = NoteDetailViewModel(noteId: home, appState: app)
        await viewModel.load()
        let model = NoteMapModel(viewModel: viewModel, appState: app)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.settings.kind, .linked)
        XCTAssertEqual(titles(model), ["Garden", "Tomatoes", "Soil", "Watering", "Seeds to order"])
        XCTAssertEqual(model.relationNames, ["contains", "for", "needs"])
        await model.change { $0.depth = 4 }
        XCTAssertEqual(titles(model), ["Garden", "Tomatoes", "Soil", "Watering", "Seeds to order", "Compost", "Worms"])
        await model.change { $0.setDraws("needs", false) }
        XCTAssertEqual(titles(model), ["Garden", "Tomatoes", "Seeds to order"])
        XCTAssertTrue(model.relationNames.contains("needs"))
        await model.change { $0.kind = .tree }
        XCTAssertEqual(titles(model), ["Garden", "Tomatoes", "Soil", "Watering", "Seeds to order", "Garden map"])
        // An ordinary note's labels stay as they are.
        var written = try await labels(home)
        XCTAssertEqual(written, [:])

        // A note map note draws its parent, and keeps what is set.
        let mapViewModel = NoteDetailViewModel(noteId: map, appState: app)
        await mapViewModel.load()
        let mapModel = NoteMapModel(viewModel: mapViewModel, appState: app)
        XCTAssertTrue(mapModel.isMapNote)
        await mapModel.load()
        XCTAssertEqual(mapModel.rootId, home)
        XCTAssertEqual(mapModel.settings.kind, .subtree)
        XCTAssertFalse(titles(mapModel).contains("Compost"))
        await mapModel.change { $0.kind = .linked }
        await mapModel.change { $0.depth = 3 }
        await mapModel.change { $0.setDraws("for", false) }
        written = try await labels(map)
        XCTAssertEqual(written, ["mapType": "rootLinks", "mapDepth": "3", "mapExcludeRelation": "for"])
        XCTAssertNil(mapModel.errorMessage)
        let reopened = NoteMapModel(viewModel: mapViewModel, appState: app)
        await reopened.load()
        XCTAssertEqual(reopened.settings, mapModel.settings)
        XCTAssertEqual(titles(reopened), ["Garden", "Tomatoes", "Soil", "Watering", "Compost"])
    }

    func testATaskListWorksAsInTrilium() async throws {
        let listId = try await makeNote(.collection(.tasks), title: "Tasks \(UUID().uuidString.prefix(4))")
        let list = try await client.getNote(listId)
        let due = try XCTUnwrap(list.attributes.first { $0.name == "due" })
        XCTAssertTrue(due.isInheritable)
        XCTAssertEqual(NoteItem(from: list).resolvedViewTypeLabelValue, "tasks")

        let viewModel = NoteDetailViewModel(noteId: listId, appState: app)
        await viewModel.load()
        await viewModel.loadChildNotes()
        let model = TaskListModel(viewModel: viewModel, appState: app)
        await model.load(try XCTUnwrap(viewModel.note))
        XCTAssertEqual(model.groups, [])
        XCTAssertTrue(model.notifiesWhenDue)

        let today = TaskDate.today()
        let isAdded = await model.addTask(TaskDraft(
            title: "Water the plants", dueDate: today, dueTime: "23:30", priority: .high, reminder: "\(today) 22:00"
        ))
        XCTAssertTrue(isAdded)
        XCTAssertEqual(model.groups?.map(\.id), [.today])
        var task = try XCTUnwrap(model.groups?.first?.tasks.first)
        XCTAssertFalse(task.noteId.isOfflineLocalNoteId)
        XCTAssertEqual(task.dueTime, "23:30")
        XCTAssertEqual(task.priority, .high)
        XCTAssertEqual(task.reminder, "\(today) 22:00")

        // A repeating task moves on instead of closing, with its reminder, and Undo brings it back.
        await model.setRecurrence(task.noteId, "RRULE:FREQ=WEEKLY;COUNT=3")
        let before = try await labels(task.noteId)
        task = try XCTUnwrap(model.rows[task.noteId]?.item)
        await model.toggle(task)
        let nextWeek = ReminderIdentity.formatLocalDate(try XCTUnwrap(ReminderIdentity.parseExistingDate(today)) + 7)
        let moved = try await labels(task.noteId)
        XCTAssertEqual(moved["dueDate"], nextWeek)
        XCTAssertEqual(moved["taskRecurrence"], "RRULE:FREQ=WEEKLY;COUNT=2")
        XCTAssertEqual(moved["reminder"], "\(nextWeek) 22:00")
        XCTAssertEqual(
            moved["taskSeries"], "\(today)T23:30 RRULE:FREQ=WEEKLY;COUNT=3 \(nextWeek)T23:30 RRULE:FREQ=WEEKLY;COUNT=2"
        )
        XCTAssertNil(moved["taskState"])
        let notice = try XCTUnwrap(UndoNoticeCenter.shared.notice)
        await notice.undo?()
        let undone = try await labels(task.noteId)
        XCTAssertEqual(undone, before)

        // Without a rule it closes.
        await model.setRecurrence(task.noteId, nil)
        await model.toggle(try XCTUnwrap(model.rows[task.noteId]?.item))
        let done = try await labels(task.noteId)
        XCTAssertEqual(done["taskState"], "done")
        XCTAssertNotNil(TaskDate.completedMoment(done["taskCompletedDate"]))
        XCTAssertNil(done["taskRecurrence"])
        XCTAssertEqual(model.groups?.map(\.id), [.completed])

        // Its options, as Trilium stores them.
        await model.setOption(TaskGrouping.labelName, "priority")
        await model.setCompletedFolded(true)
        await model.setNotifiesWhenDue(false)
        let listLabels = try await labels(listId)
        XCTAssertEqual(listLabels["tasks:groupBy"], "priority")
        XCTAssertNil(listLabels["due"])
        let config = try await client.getNoteAttachments(listId).first { $0.title == "tasks.json" }
        let configId = try XCTUnwrap(config?.attachmentId)
        let configText = String(decoding: try await client.getAttachmentContent(configId), as: UTF8.self)
        XCTAssertEqual(configText, #"{"completedCollapsed":true}"#)

        // By hand.
        await model.setOption(TaskSortOrder.labelName, "manual")
        await model.setOption(TaskGrouping.labelName, "none")
        for title in ["A", "B", "C"] { _ = await model.addTask(TaskDraft(title: title)) }
        XCTAssertEqual(model.groups?.first?.tasks.map(\.title), ["A", "B", "C"])
        XCTAssertTrue(model.canMoveByHand)
        await model.move(try XCTUnwrap(model.groups?.first?.tasks.last?.noteId), by: -1)
        XCTAssertEqual(model.groups?.first?.tasks.map(\.title), ["A", "C", "B"])
        await model.setArchived([try XCTUnwrap(model.groups?.first?.tasks.first?.noteId)], true)
        XCTAssertEqual(model.groups?.first?.tasks.map(\.title), ["C", "B"])
    }

    /// Two tasks come due on the server, and their cards take a state (`/api/reminders/mark`).
    func testATaskIsMarkedFromItsNotification() async throws {
        let listId = try await makeNote(.collection(.tasks), title: "Marked \(UUID().uuidString.prefix(4))")
        let options = NotificationOptions(values: try await client.getOptions().values)
        let zone = try XCTUnwrap(options.timeZone)
        // The next minute that leaves time to make the tasks.
        let dueAt = TaskDate.localDateTime(Date().addingTimeInterval(68), timeZone: zone)
        let day = String(dueAt.prefix(10)), time = String(dueAt.dropFirst(11))
        func makeTask(_ title: String, _ more: [(String, String)] = []) async throws -> String {
            let labels = [("dueDate", day), ("dueTime", time)] + more
            return try await client.createNote(CreateNoteRequest(
                parentNoteId: listId, title: title, type: "text", mime: "text/html", content: "", notePosition: nil, prefix: nil,
                isProtected: nil, noteId: nil, branchId: nil, templateNoteId: nil, attributes: labels.map { .label($0.0, $0.1) }
            )).note.noteId
        }
        let repeating = try await makeTask("Repeating", [("taskRecurrence", "RRULE:FREQ=DAILY;COUNT=4"), ("reminder", "\(day) 23:58")])
        let plain = try await makeTask("Plain")
        let before = try await labels(repeating)

        let store = app.notificationCenter
        var cards: [String: TriliumNotificationItem] = [:]
        let deadline = Date().addingTimeInterval(110)
        while cards.count < 2, Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            for item in try await client.getNotifications(after: nil).notifications {
                if let id = item.noteId, [repeating, plain].contains(id), ReminderMarkOffer.Card(item) != nil { cards[id] = item }
            }
        }
        let states = app.taskStates.states

        // Both wait in the list of reminders too, and in the tree.
        let list = RemindersListModel(appState: app)
        await list.load()
        let overdue = (list.pages[.overdue]?.entries ?? []).filter { [repeating, plain].contains($0.noteId) }
        XCTAssertEqual(Set(overdue.compactMap(\.markCard?.ref)), Set(cards.values.map(\.ref)))
        let statuses = try await client.reminderStatuses(noteIds: [repeating, plain])
        XCTAssertEqual(statuses.mapValues(\.status), [repeating: "due", plain: "due"])

        // Done moves the repeating task to its next date.
        let card = try XCTUnwrap(cards[repeating].flatMap(ReminderMarkOffer.Card.init), "no card came")
        XCTAssertEqual(card.occurrence, dueAt)
        let loaded = try await store.markOffer(for: card, states: states)
        let offer = try XCTUnwrap(loaded)
        XCTAssertEqual(offer.currentName, "none")
        XCTAssertEqual(offer.labels.last?.name, "due", "the list's own #due comes last")
        let done = try XCTUnwrap(offer.choices.first { $0.id == "done" })
        let nextDay = ReminderIdentity.formatLocalDate(try XCTUnwrap(ReminderIdentity.parseExistingDate(day)) + 1)
        XCTAssertEqual(done.plan.next?.date, nextDay)
        let undo = try await store.mark(offer.request(for: done))
        let moved = try await labels(repeating)
        XCTAssertEqual(moved["dueDate"], nextDay)
        XCTAssertEqual(moved["taskRecurrence"], "RRULE:FREQ=DAILY;COUNT=3")
        XCTAssertEqual(moved["reminder"], "\(nextDay) 23:58")
        XCTAssertNil(moved["taskState"])
        // The card is answered: it takes no state any more, and the old choice is out of date.
        let answered = try await store.markOffer(for: card, states: states)
        XCTAssertNil(answered)
        do {
            _ = try await store.mark(offer.request(for: done))
            XCTFail("the server took the same answer twice")
        } catch let refusal as TriliumNotificationAPIError {
            XCTAssertTrue(refusal.isStale)
        }
        try await store.undoMark(undo)
        let restored = try await labels(repeating)
        for name in TaskLabel.planned { XCTAssertEqual(restored[name], before[name], name) }

        // A state that leaves the task open only sets it, and Done closes a task that doesn't repeat.
        let plainCard = try XCTUnwrap(cards[plain].flatMap(ReminderMarkOffer.Card.init))
        let plainLoaded = try await store.markOffer(for: plainCard, states: states)
        let plainOffer = try XCTUnwrap(plainLoaded)
        _ = try await store.mark(plainOffer.request(for: try XCTUnwrap(plainOffer.choices.first { $0.id == "doing" })))
        let doing = try await labels(plain)
        XCTAssertEqual(doing["taskState"], "doing")
        XCTAssertNil(doing["taskCompletedDate"])
        await list.load()
        XCTAssertEqual(list.pages[.overdue]?.entries.contains { [repeating, plain].contains($0.noteId) }, false)
    }

    func testRemindersAreListedEditedAndDeleted() async throws {
        let mark = "rl" + UUID().uuidString.prefix(6).lowercased()
        let listId = try await makeNote(.collection(.tasks), title: "Reminders \(mark)")
        func makeTask(_ title: String, _ labels: [(String, String)]) async throws -> String {
            try await client.createNote(CreateNoteRequest(
                parentNoteId: listId, title: "\(title) \(mark)", type: "text", mime: "text/html", content: "", notePosition: nil, prefix: nil,
                isProtected: nil, noteId: nil, branchId: nil, templateNoteId: nil, attributes: labels.map { .label($0.0, $0.1) }
            )).note.noteId
        }
        let day = ReminderIdentity.parseExistingDate(TaskDate.today()) ?? 0
        let next = ReminderIdentity.formatLocalDate(day + 1)
        // The list's own inheritable #due switches the notifications of the due date on.
        let coming = try await makeTask("Coming", [("dueDate", next), ("reminder", "\(next) 10:00 -> 11:00 notifyBeforeEnd=on | Talk")])

        let model = RemindersListModel(appState: app)
        model.search = mark
        await model.load()
        XCTAssertNil(model.loadError)
        let upcoming = model.pages[.upcoming]?.entries ?? []
        XCTAssertEqual(upcoming.filter { $0.noteId == coming }.count, 3, "the due date, and the reminder's start and end")
        XCTAssertEqual(upcoming.map(\.time), upcoming.map(\.time).sorted())
        let dueEntry = try XCTUnwrap(upcoming.first { $0.noteId == coming && $0.reminder.isDueDate })
        XCTAssertEqual(model.title(of: dueEntry), "Coming \(mark)")
        XCTAssertEqual(upcoming.filter { $0.hasBothNotifications == true }.count, 2)

        // The tree's icons.
        let statuses = try await client.reminderStatuses(noteIds: [coming, "root"])
        XCTAssertEqual(statuses[coming]?.status, "scheduled")
        XCTAssertNil(statuses["root"])

        // The due date in the form: moved, and with a lead time. The list's flag stays its own.
        let host = RemoteAttributesHost(noteId: coming, appState: app)
        try await host.load()
        let attributes = NoteAttributesModel(viewModel: host, appState: app)
        XCTAssertEqual(attributes.reminderSources(isV0109: true).first, .longhand(.due))
        XCTAssertEqual(attributes.reminderSources(isV0109: true).count, 2)
        let longhand = attributes.longhand(.due)
        XCTAssertTrue(longhand.isOn)
        var wanted = try XCTUnwrap(longhand.reminder)
        wanted.startDate = ReminderIdentity.formatLocalDate(day + 4)
        wanted.notifyBeforeStart = .lead(ReminderDuration(days: 2, minutes: 0))
        let saved = await attributes.save(.batch(longhand.edits(to: wanted)))
        XCTAssertTrue(saved, attributes.errorMessage ?? "")
        let after = try await labels(coming)
        XCTAssertEqual(after["dueDate"], wanted.startDate)
        XCTAssertEqual(after["due:notifyBeforeStart"], "2d")
        await model.load()
        let moved = try XCTUnwrap(model.pages[.upcoming]?.entries.first { $0.noteId == coming && $0.reminder.isDueDate })
        XCTAssertEqual(moved.occurrence, wanted.startDate)
        XCTAssertEqual(moved.reminder.notifyBeforeStartMinutes, .minutes(2880))

        // Deleting the due date's reminder leaves the date; deleting the other one removes its label.
        await model.remove(moved)
        XCTAssertNil(model.errorMessage)
        let withoutDue = try await labels(coming)
        XCTAssertEqual(withoutDue["dueDate"], wanted.startDate)
        XCTAssertEqual(withoutDue["due"], "off")
        let talk = try XCTUnwrap(model.pages[.upcoming]?.entries.first { $0.noteId == coming })
        await model.remove(talk)
        XCTAssertNil(model.errorMessage)
        let withoutTalk = try await labels(coming)
        XCTAssertNil(withoutTalk["reminder"])
        XCTAssertEqual(model.pages[.upcoming]?.entries.contains { $0.noteId == coming }, false)
    }

    /// A canvas's library: items become attachments as Trilium keeps them, and removing or renaming one follows.
    func testACanvasLibraryIsKeptAsAttachments() async throws {
        let canvas = try await client.createNote(CreateNoteRequest(
            parentNoteId: "root", title: "Library", type: "canvas", mime: "application/json", content: "{}",
            notePosition: nil, prefix: nil, isProtected: nil, noteId: nil, branchId: nil, templateNoteId: nil
        )).note.noteId
        func item(_ id: String, _ name: String) -> CanvasLibrary.Item {
            CanvasLibrary.Item(title: id + name, json: #"{"id":"\#(id)","name":"\#(name)","status":"published","created":1,"elements":[]}"#)
        }
        func titles() async throws -> [String] {
            try await client.getNoteAttachments(canvas).filter { $0.role == "canvasLibraryItem" }.sorted { $0.position < $1.position }.map(\.title)
        }
        let store = CanvasLibraryStore()
        store.connect(noteId: canvas) { [client] in client }
        let empty = await store.load()
        XCTAssertEqual(empty, [])
        store.save([item("a", "Star")])
        store.save([item("a", "Star"), item("b", "Moon")])
        for _ in 0..<40 where try await titles().count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        let added = try await titles()
        XCTAssertEqual(added, ["aStar", "bMoon"])

        let again = CanvasLibraryStore()
        again.connect(noteId: canvas) { [client] in client }
        let loaded = await again.load()
        XCTAssertEqual(loaded, [item("a", "Star").json, item("b", "Moon").json])
        again.save([item("b", "Sun")])
        for _ in 0..<40 where try await titles() != ["bSun"] { try await Task.sleep(for: .milliseconds(100)) }
        let left = try await titles()
        XCTAssertEqual(left, ["bSun"])
        XCTAssertNil(again.problem)

        let offline = CanvasLibraryStore()
        offline.connect(noteId: canvas) { nil }
        offline.save([])
        for _ in 0..<20 where offline.problem == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotNil(offline.problem)
        let kept = try await titles()
        XCTAssertEqual(kept, ["bSun"], "nothing is removed by an editor that never read the library")
    }

    /// Issue #50: a PDF put on a handwriting note is an attachment of it, and its pages are there when it is read again.
    func testAPDFOnAHandwritingNote() async throws {
        let noteId = try await makeNote(.type(.handwriting), title: "Manual")
        let data = try XCTUnwrap(TestPDF.make(pages: 30).dataRepresentation())
        let attachmentId = try await client.uploadNoteAttachment(noteId: noteId, data: data, filename: "Manual (A5).pdf", contentType: "application/pdf")
        let model = InkEditorModel(document: InkDocument(content: String(decoding: try await client.getNoteContent(noteId), as: UTF8.self)), assets: InkAssetStore())
        model.addPDF(attachmentId: attachmentId, pageSizes: HandwritingEditorView.sheetSizes(of: try XCTUnwrap(PDFDocument(data: data))))
        try await client.updateNoteContent(noteId, content: Data(model.savedJSON(view: nil).utf8), contentType: TriliumHandwriting.mime)

        let attachments = try await client.getNoteAttachments(noteId)
        let pdf = try XCTUnwrap(attachments.first { $0.attachmentId == attachmentId })
        XCTAssertEqual(pdf.mime, "application/pdf")
        XCTAssertEqual(pdf.title, "Manual (A5).pdf")
        let saved = InkDocument(content: String(decoding: try await client.getNoteContent(noteId), as: UTF8.self))
        XCTAssertEqual(saved.sheets.compactMap(\.pdf).map(\.page), Array(0..<30))
        let assets = InkAssetStore()
        let loaded = await HandwritingAssetLoader.load(
            for: saved, into: assets, imageData: { _ in nil }, fileData: { [client] in try? await client?.getAttachmentContent($0) }
        )
        XCTAssertTrue(loaded)
        XCTAssertEqual(InkScene(document: saved, assets: assets, appearance: InkAppearance(isDark: true)).pdfPages.count, 30)
    }
}
