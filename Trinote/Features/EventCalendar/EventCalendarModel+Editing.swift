import Foundation

/// Changing events. An event is a note, so each change is a change of its labels, worked out from what the server has
/// now: another device may have moved it meanwhile.
extension EventCalendarModel {
    typealias Dates = ReminderForm.DateFields

    /// The fields of the event form.
    struct EventForm: Equatable {
        var title: String
        var dates: Dates
        var rule: ReminderRepeat?
        var color: String?
        /// When the notification about the start comes.
        var notice = ReminderShorthand.Notice.off
        /// The title says how many years have passed.
        var countsYears = false
    }

    // MARK: - Reading

    func sourceNote(_ noteId: String) -> CalendarSourceNote? { source?.notes.first { $0.noteId == noteId } }

    func form(_ note: CalendarSourceNote) -> EventForm? {
        let edits = CalendarEventEdits(note)
        guard let reminder = edits.longhand.reminder, let dates = Dates(reading: reminder) else { return nil }
        return EventForm(
            title: note.title, dates: dates, rule: reminder.recurrence.flatMap(ReminderRepeat.parse), color: note.label("color")?.nilIfEmpty,
            notice: reminder.notifyBeforeStart, countsYears: note.label(CalendarEventEdits.titleTemplateLabel) == CalendarEventEdits.yearCountTemplate
        )
    }

    /// The dates of one occurrence, with the length and shape of its event.
    func dates(of occurrence: CalendarOccurrence, startingAt start: Int? = nil) -> Dates {
        let event = occurrence.event, start = start ?? occurrence.start, perDay = ReminderIdentity.minutesPerDay
        let length = event.end.map { $0 - event.start }
        if event.isAllDay {
            let days = max(perDay, length ?? perDay)
            return Dates(isAllDay: true, start: start, hasEnd: days > perDay, end: start + days - perDay)
        }
        return Dates(isAllDay: false, start: start, hasEnd: length != nil, end: start + (length ?? 60))
    }

    /// A new event where nothing says when: the whole selected day, or on a view with hours its next full hour.
    var newDates: Dates {
        let midnight = focusDay * ReminderIdentity.minutesPerDay
        guard mode.isTimeGrid else { return Dates(isAllDay: true, start: midnight, hasEnd: false, end: midnight) }
        let hour = focusDay == today ? min(23, Calendar.current.component(.hour, from: Date()) + 1) : 9
        return Dates(isAllDay: false, start: midnight + hour * 60, hasEnd: true, end: midnight + hour * 60 + 60)
    }

    // MARK: - Adding

    /// Makes the note on the device first, so this works offline too.
    func add(_ form: EventForm) async -> Bool {
        guard let profileId = viewModel.serverProfileId, let calendar = source?.calendar else { return false }
        var wanted = ReminderShorthand(startDate: "")
        form.dates.apply(to: &wanted)
        wanted.recurrence = form.rule?.ruleText
        wanted.notifyBeforeStart = form.notice
        var drafts = CalendarEventEdits.newEvent(wanted, color: form.color, in: calendar)
        if form.countsYears {
            drafts.append(AttributeDraft(type: .label, name: CalendarEventEdits.titleTemplateLabel, value: CalendarEventEdits.yearCountTemplate))
        }
        let title = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return await perform {
            _ = try self.viewModel.persistence.createOfflineChildNote(
                parentNoteId: calendar.noteId, title: title.isEmpty ? String(localized: "New Event", comment: "Calendar: a new event, and its title when none is typed") : title,
                noteType: "text", mime: "text/html", initialContent: "", serverProfileId: profileId,
                initialAttributes: drafts.map {
                    NoteCreationAttribute(type: $0.type.rawValue, name: $0.name, value: $0.value, isInheritable: $0.isInheritable, applyAfterTemplate: true)
                },
                useParentTitleTemplate: title.isEmpty
            )
            await self.viewModel.loadChildNotes()
            if self.viewModel.isOnline {
                await self.appState.flushPendingLocalChangesIfPossible()
                await self.viewModel.loadChildNotes()
                self.remindersChanged()
            } else {
                self.appState.backgroundSyncPendingChanges()
            }
        }
    }

    // MARK: - Changing

    /// Writes what differs between the form's two states.
    func save(_ noteId: String, from old: EventForm, to new: EventForm) async -> Bool {
        await perform {
            let title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if title != old.title, !title.isEmpty, let client = self.viewModel.client {
                _ = try await client.updateNote(noteId, request: UpdateNoteRequest(title: title, type: nil, mime: nil))
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": noteId])
            }
            try await self.change(noteId) { edits in
                var result: [OwnedAttributeEdit] = []
                if old.dates != new.dates || old.rule != new.rule || old.notice != new.notice {
                    var wanted = edits.longhand.reminder ?? ReminderShorthand(startDate: "")
                    if old.dates != new.dates || wanted.startDate.isEmpty { new.dates.apply(to: &wanted) }
                    if old.rule != new.rule { wanted.recurrence = new.rule?.ruleText }
                    if old.notice != new.notice { wanted.notifyBeforeStart = new.notice }
                    result += edits.longhand.edits(to: wanted)
                }
                if old.color != new.color { result += edits.label("color", new.color) }
                if old.countsYears != new.countsYears {
                    result += edits.label(CalendarEventEdits.titleTemplateLabel, new.countsYears ? CalendarEventEdits.yearCountTemplate : nil)
                }
                return result
            }
        }
    }

    /// Takes away a rule the form can't show.
    func removeRule(_ noteId: String) async -> Bool {
        await perform { try await self.change(noteId) { $0.longhand.ruleEdits(nil) } }
    }

    /// A drag on the calendar. One date of a series leaves it, as in Trilium.
    func move(_ occurrence: CalendarOccurrence, to start: Int) async {
        guard start != occurrence.start else { return }
        moves[occurrence.id] = start
        defer { moves[occurrence.id] = nil }
        let old = dates(of: occurrence), new = dates(of: occurrence, startingAt: start), noteId = occurrence.event.noteId
        if occurrence.event.isRecurring {
            _ = await moveOccurrence(occurrence, to: new)
        } else if await perform({ try await self.change(noteId) { $0.moving(to: new) } }) {
            notice(occurrence, movedTo: new) { _ = await self.perform { try await self.change(noteId) { $0.moving(to: old) } } }
        }
    }

    /// The occurrence becomes a note of its own under the series, which skips its date. The note goes again if that fails.
    func moveOccurrence(_ occurrence: CalendarOccurrence, to dates: Dates) async -> Bool {
        guard let date = occurrence.occurrenceDate else { return false }
        let seriesId = occurrence.event.noteId
        var partId: String?
        let isMoved = await perform {
            let client = try self.onlineClient()
            let series = try await client.getNote(seriesId)
            let edits = CalendarEventEdits(own: series.attributes.map(AttributeItem.init), inherited: series.inheritedAttributes.map(AttributeItem.init))
            let attributes = edits.part(at: dates).map(\.update)
            let part = try await client.createNote(CreateNoteRequest(
                parentNoteId: seriesId, title: series.title, type: "text", mime: "text/html", content: "", notePosition: nil, prefix: nil,
                isProtected: series.isProtected ? true : nil, noteId: nil, branchId: nil, templateNoteId: nil, attributes: attributes
            )).note
            do {
                // Older servers make the note without them.
                if !Set(attributes.map(\.name)).isSubset(of: part.attributes.map(\.name)) {
                    try await client.replaceOwnedAttributes(noteId: part.noteId, attributes)
                }
                try await self.change(seriesId, reloads: false) { $0.skipping(date) }
            } catch {
                try? await client.deleteNote(part.noteId, eraseNotes: false)
                throw error
            }
            partId = part.noteId
            await self.readChildren(of: seriesId)
        }
        if isMoved, let partId {
            notice(occurrence, movedTo: dates) {
                _ = await self.perform {
                    try await self.change(seriesId, reloads: false) { $0.restoring(date) }
                    guard await self.viewModel.deleteKanbanCard(noteId: partId, branchId: "", alsoRemoveClones: false, under: seriesId) else {
                        self.viewModel.showSaveError = false
                        throw APIError.rejected(self.viewModel.saveError ?? "")
                    }
                }
            }
        }
        return isMoved
    }

    func skip(_ occurrence: CalendarOccurrence) async -> Bool {
        guard let date = occurrence.occurrenceDate else { return false }
        let noteId = occurrence.event.noteId
        guard await perform({ try await self.change(noteId) { $0.skipping(date) } }) else { return false }
        UndoNoticeCenter.shared.show(
            title: occurrence.event.title,
            message: String(localized: "Skipped on \(CalendarText.day(occurrence.firstDay, "EEEMMMd"))", comment: "Calendar: one date of a repeating event was left out; the date")
        ) { _ = await self.restore(occurrence.firstDay, noteId: noteId) }
        return true
    }

    func restore(_ day: Int, noteId: String) async -> Bool {
        await perform { try await self.change(noteId) { $0.restoring(ReminderIdentity.formatLocalDate(day)) } }
    }

    func canSplit(_ occurrence: CalendarOccurrence) -> Bool {
        appState.serverIsV0109 && sourceNote(occurrence.event.noteId).map { CalendarEventEdits($0).canSplit(at: occurrence.firstDay) } == true
    }

    /// From this date on the series is a note of its own, which can then change without the dates before it.
    func split(_ occurrence: CalendarOccurrence) async -> Bool {
        guard let date = occurrence.occurrenceDate, let calendar = source?.calendar else { return false }
        let noteId = occurrence.event.noteId, parent = source?.parents[noteId] ?? calendar.noteId
        return await perform {
            _ = try await self.onlineClient().splitCalendarSeries(noteId: noteId, occurrence: date, parentNoteId: parent)
            try await self.change(noteId, reloads: false) { _ in [] }
            await self.readChildren(of: parent)
        }
    }

    func removeFromCalendar(_ noteId: String) async -> Bool {
        await perform { try await self.change(noteId) { $0.removal } }
    }

    /// Deletes the note from the place the calendar shows it at.
    func delete(_ noteId: String) async -> Bool {
        await perform {
            _ = try self.onlineClient()
            let parent = self.source?.parents[noteId] ?? self.viewModel.noteId
            guard await self.viewModel.deleteKanbanCard(noteId: noteId, branchId: "", alsoRemoveClones: false, under: parent) else {
                // The event's sheet shows it, the note behind it can't.
                let reason = self.viewModel.saveError ?? ""
                self.viewModel.showSaveError = false
                throw APIError.rejected(reason)
            }
            await self.viewModel.loadChildNotes()
            self.remindersChanged()
        }
    }

    // MARK: - Reminders of every event

    var reminderDefaults: LonghandReminder? {
        guard appState.supportsNotifications, let calendar = source?.calendar else { return nil }
        return .defaults(
            .reminder, own: calendar.attributes.filter { $0.noteId == calendar.noteId }, inherited: calendar.attributes.filter { $0.noteId != calendar.noteId }
        )
    }

    func setReminderDefaults(start: Bool, end: Bool) async {
        guard let calendarId = source?.calendar.noteId else { return }
        _ = await perform {
            try await self.change(calendarId) {
                LonghandReminder.defaults(.reminder, own: $0.own, inherited: $0.inherited).defaultsEdits(start: start, end: end)
            }
        }
    }

    // MARK: - Writing

    private func onlineClient() throws -> any TriliumClientProtocol {
        guard canEdit, let client = viewModel.client else { throw APIError.networkUnavailable }
        return client
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        do {
            try await work()
            await reload()
            return true
        } catch {
            errorMessage = APIError.from(error).localizedDescription
            await reload()
            return false
        }
    }

    private func change(_ noteId: String, reloads: Bool = true, _ plan: (CalendarEventEdits) -> [OwnedAttributeEdit]) async throws {
        let client = try onlineClient()
        let fresh = try await client.getNote(noteId)
        let own = fresh.attributes.map(AttributeItem.init)
        let edits = plan(CalendarEventEdits(own: own, inherited: fresh.inheritedAttributes.map(AttributeItem.init)))
        if !edits.isEmpty {
            try await client.replaceOwnedAttributes(noteId: noteId, try OwnedAttributeEdits.apply(.batch(edits), to: own))
        }
        await viewModel.applyNoteAfterLabelWrite(try await client.getNote(noteId))
        remindersChanged()
    }

    /// The alarms on this device follow the dates.
    private func remindersChanged() {
        guard let profileId = viewModel.serverProfileId, appState.supportsNotifications else { return }
        NotificationCenter.default.post(name: .trinoteRemindersChanged, object: nil, userInfo: ["profileId": profileId])
    }

    /// Reads a note's children from the server: the calendar only knows of a new one through them.
    private func readChildren(of noteId: String) async {
        guard let profileId = viewModel.serverProfileId else { return }
        if noteId == viewModel.noteId {
            await viewModel.fetchDirectChildrenFromServer()
        } else if let item = await viewModel.collectionNoteItems(ids: [noteId], profileId: profileId).items[noteId] {
            await viewModel.collectionNestedChildIds(of: item, includeArchived: true, profileId: profileId)
        }
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": noteId])
    }

    private func notice(_ occurrence: CalendarOccurrence, movedTo dates: Dates, undo: @escaping @MainActor () async -> Void) {
        let text = TaskDateText.format(dates.start, dates.isAllDay ? "EEEMMMd" : "EEEMMMdjjmm")
        UndoNoticeCenter.shared.show(
            title: occurrence.event.title, message: String(localized: "Moved to \(text)", comment: "Calendar: an event was dragged; its new date and time"), undo: undo
        )
    }
}
