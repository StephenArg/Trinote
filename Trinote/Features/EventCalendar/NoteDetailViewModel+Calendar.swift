import Foundation

/// The notes an event calendar (`#viewType=calendar`) reads its events from.
struct CalendarSource: Sendable {
    /// The calendar itself, with every attribute that reaches it.
    var calendar: CalendarSourceNote
    /// Every note below it, down to `#maxNestingDepth`, whether it is an event or not.
    var notes: [CalendarSourceNote]
    /// The notes that titles and shown attributes point at.
    var targets: [String: CalendarSourceNote]
    var displayedAttributes: [String]
    /// The parent each note was found under, for a split series.
    var parents: [String: String]
}

extension NoteDetailViewModel {
    /// The `viewConfig` attachment of a calendar: Trilium keeps the attributes that events show there.
    static let calendarConfigTitle = "calendar.json"
    /// So that a calendar over the whole tree still opens.
    private static let calendarNoteLimit = 10_000

    /// Reads the notes below the calendar level by level, from the cache where it has them.
    func loadCalendarSource(for requestedNote: NoteItem, config: Data?) async -> CalendarSource? {
        guard let profileId = serverProfileId else { return nil }
        let calendar = note?.noteId == requestedNote.noteId ? (note ?? requestedNote) : requestedNote
        var known: [String: NoteItem] = [calendar.noteId: calendar]
        var contexts = [calendar.noteId: TriliumLabelResolver.NoteContext(attributes: calendar.attributes, parentNoteIds: calendar.parentNoteIds)]
        var resolver = labelResolver(contexts: contexts)
        let includesArchived = CollectionNoteModels.isTruthyLabel(resolver.value(of: "includeArchived", noteId: calendar.noteId))
        let maxDepth = CollectionNoteModels.maxNestingDepth(label: resolver.value(of: "maxNestingDepth", noteId: calendar.noteId))
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)

        var order: [String] = [], parents: [String: String] = [:]
        var visited: Set<String> = [calendar.noteId]
        var directIds = childNotes.map(\.noteId)
        if directIds.isEmpty { directIds = resolvedChildNoteIdsForDetail() }
        var level = directIds.map { (id: $0, parent: calendar.noteId) }
        var depth = 0
        while !level.isEmpty, order.count < Self.calendarNoteLimit {
            level = level.filter { !ghosts.contains($0.id) && !TriliumSharing.hiddenSystemChildNoteIds.contains($0.id) && visited.insert($0.id).inserted }
            let loaded = await collectionNoteItems(ids: level.map(\.id), profileId: profileId)
            if Task.isCancelled { return nil }
            for (id, parent) in level {
                guard let item = loaded.items[id] else { continue }
                known[id] = item
                // The way it was found counts for what it inherits, also where the cache doesn't list that parent.
                contexts[id] = TriliumLabelResolver.NoteContext(
                    attributes: item.attributes, parentNoteIds: item.parentNoteIds.contains(parent) ? item.parentNoteIds : item.parentNoteIds + [parent]
                )
            }
            resolver = labelResolver(contexts: contexts)
            let shown = level.filter { known[$0.id] != nil && (includesArchived || resolver.value(of: "archived", noteId: $0.id) == nil) }
            for (id, parent) in shown {
                order.append(id)
                parents[id] = parent
            }
            guard maxDepth < 0 || depth < maxDepth else { break }
            let open = shown.map(\.id).filter { known[$0]?.type != .search }
            let branches = (try? persistence.fetchCachedChildBranchesByParent(parentNoteIds: open, serverProfileId: profileId)) ?? [:]
            level = []
            for id in open {
                var children = (branches[id] ?? []).map(\.noteId)
                // A note the device has only just met: with its branches cached, the next sync keeps its children.
                if children.isEmpty, let item = known[id], !item.childNoteIds.isEmpty {
                    children = await collectionNestedChildIds(of: item, includeArchived: true, profileId: profileId).ids
                    if children.isEmpty { children = item.childNoteIds }
                }
                level += children.map { (id: $0, parent: id) }
            }
            depth += 1
        }

        func source(_ id: String) -> CalendarSourceNote? {
            guard let item = known[id] else { return nil }
            return CalendarSourceNote(
                noteId: id, title: NoteItem.maskedStoredTitle(item.title, isProtected: item.isProtected, protectedSessionActive: appState.protectedSessionActive),
                attributes: resolver.attributes(noteId: id)
            )
        }
        guard let calendarSource = source(calendar.noteId) else { return nil }
        let notes = order.compactMap(source)
        let displayed = CalendarEventBuilder.displayedAttributes(config: config, calendar: calendarSource, notes: notes)

        let builder = CalendarEventBuilder(displayedAttributes: displayed)
        let targetIds = Set(notes.filter { $0.eventLabel(.startDate) != nil }.flatMap(builder.targetIds))
        let missing = targetIds.filter { known[$0] == nil }
        if !missing.isEmpty {
            let loaded = await collectionNoteItems(ids: Array(missing), profileId: profileId)
            if Task.isCancelled { return nil }
            for (id, item) in loaded.items {
                known[id] = item
                contexts[id] = TriliumLabelResolver.NoteContext(attributes: item.attributes, parentNoteIds: item.parentNoteIds)
            }
            resolver = labelResolver(contexts: contexts)
        }
        return CalendarSource(
            calendar: calendarSource, notes: notes,
            targets: Dictionary(uniqueKeysWithValues: targetIds.compactMap { id in source(id).map { (id, $0) } }),
            displayedAttributes: displayed, parents: parents
        )
    }
}
