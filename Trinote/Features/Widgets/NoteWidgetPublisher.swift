import Foundation
import SwiftData
import WidgetKit

/// Keeps the widgets' copies in the App Group current (issue #49): the list the pickers offer, and a snapshot of each
/// note a widget shows, of each favorite and of the most recent notes (so a widget that was just set up has
/// something to show). Protected notes never leave the app: a widget showing one says only that it is protected.
/// Notes left out of the offline cache aren't offered or copied either.
///
/// Runs a few seconds after the notes change (a sync, a save), when the app goes to the background, and from the
/// background refresh; widgets are redrawn only when a copy they show actually changed.
@MainActor
final class NoteWidgetPublisher {
    static let shared = NoteWidgetPublisher()

    /// The notes the pickers offer, at most; favorites and recent notes first, then the newest.
    static let directoryLimit = 4000
    static let recentSnapshotCount = 20
    private static let hasWidgetsKey = "noteWidgets.hasConfiguredWidgets"

    let store: NoteWidgetStore
    private var scheduled: Task<Void, Never>?

    init(store: NoteWidgetStore = NoteWidgetStore()) {
        self.store = store
    }

    /// Whether a note widget was on a Home Screen or Lock Screen at the last publish; the background refresh is asked
    /// for while one is.
    static var hasConfiguredWidgets: Bool {
        UserDefaults.standard.bool(forKey: hasWidgetsKey)
    }

    // MARK: When

    /// Publishes after `delay`, once: changes arriving meanwhile wait for the same pass.
    func schedule(appState: AppState, delay: Duration = .seconds(3)) {
        scheduled?.cancel()
        scheduled = Task { [weak self, weak appState] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let appState else { return }
            await self.publish(appState: appState)
        }
    }

    func publish(appState: AppState) async {
        guard let profile = appState.activeProfile, PersistenceManager.isInitialized else { return }
        await publish(profileId: profile.id, serverName: Self.serverName(for: profile))
    }

    /// The server's name under a note's title in the pickers, when more than one server is signed in.
    static func serverName(for profile: ServerProfile) -> String? {
        ((try? PersistenceManager.shared.fetchServerProfiles())?.count ?? 0) > 1 ? profile.name : nil
    }

    /// A server signed out or removed: nothing of its notes stays outside the app.
    func forget(profileId: String) {
        store.removeAll(profileId: profileId)
        WidgetCenter.shared.reloadTimelines(ofKind: NoteWidgetKinds.note)
        ControlCenter.shared.reloadControls(ofKind: NoteWidgetKinds.openNoteControl)
    }

    // MARK: What

    func publish(profileId: String, serverName: String?, persistence: PersistenceManager = .shared) async {
        let configured = await configuredNotes()
        UserDefaults.standard.set(!configured.isEmpty, forKey: Self.hasWidgetsKey)
        let exclusion = CacheExclusionPolicy(persistence: persistence).snapshot(serverProfileId: profileId)

        let entries = directoryEntries(profileId: profileId, persistence: persistence, exclusion: exclusion)
        var directoryChanged = false
        let stored = store.readDirectory()
        // Other servers' entries stay: a widget may show one of their notes.
        let others = stored.entries.filter { $0.profileId != profileId }
        let directory = NoteWidgetDirectory(entries: entries + others, serverName: serverName)
        if directory.entries != stored.entries || directory.serverName != stored.serverName {
            try? store.writeDirectory(directory)
            directoryChanged = true
        }

        var targets: [String] = []
        var seen = Set<String>()
        func target(_ noteId: String) {
            if seen.insert(noteId).inserted { targets.append(noteId) }
        }
        configured.filter { $0.profileId == profileId }.forEach { target($0.noteId) }
        ((try? persistence.fetchFavorites(serverProfileId: profileId)) ?? []).forEach { target($0.noteId) }
        ((try? persistence.fetchRecentNotes(serverProfileId: profileId, limit: Self.recentSnapshotCount)) ?? []).forEach { target($0.noteId) }

        var snapshotsChanged = false
        for noteId in targets {
            let snapshot = snapshot(noteId: noteId, profileId: profileId, persistence: persistence, exclusion: exclusion)
            if (try? store.writeSnapshot(snapshot)) == true { snapshotsChanged = true }
        }
        // Copies no widget, favorite or recent note needs any more go.
        let keep = Set(configured.map { WidgetNoteEntity.id(profileId: $0.profileId, noteId: $0.noteId) })
        for key in store.snapshotKeys() where key.profileId == profileId && !seen.contains(key.noteId)
            && !keep.contains(WidgetNoteEntity.id(profileId: key.profileId, noteId: key.noteId)) {
            store.removeSnapshot(profileId: key.profileId, noteId: key.noteId)
        }

        if snapshotsChanged || directoryChanged {
            WidgetCenter.shared.reloadTimelines(ofKind: NoteWidgetKinds.note)
        }
        if directoryChanged {
            ControlCenter.shared.reloadControls(ofKind: NoteWidgetKinds.openNoteControl)
        }
    }

    /// Writes one note's copy again, as the device now has it (after a tick in a widget), and redraws the widgets.
    func republish(noteId: String, profileId: String, persistence: PersistenceManager = .shared) {
        let exclusion = CacheExclusionPolicy(persistence: persistence).snapshot(serverProfileId: profileId)
        _ = try? store.writeSnapshot(snapshot(noteId: noteId, profileId: profileId, persistence: persistence, exclusion: exclusion))
        WidgetCenter.shared.reloadTimelines(ofKind: NoteWidgetKinds.note)
    }

    /// The notes the Home Screen and Lock Screen widgets show.
    func configuredNotes() async -> [(profileId: String, noteId: String)] {
        guard let infos = try? await WidgetCenter.shared.currentConfigurations() else { return [] }
        return infos.compactMap { info in
            guard info.kind == NoteWidgetKinds.note,
                  let note = info.widgetConfigurationIntent(of: NoteWidgetConfigurationIntent.self)?.note
            else { return nil }
            return (note.profileId, note.noteId)
        }
    }

    // MARK: The pickers' list

    /// System notes the pickers leave out (Trilium's hidden subtree and the like).
    static func isSystemNote(_ noteId: String) -> Bool {
        noteId.hasPrefix("_") || noteId == TriliumTreeConstants.rootNoteId
    }

    func directoryEntries(
        profileId: String,
        persistence: PersistenceManager,
        exclusion: CacheExclusionSnapshot
    ) -> [NoteWidgetDirectoryEntry] {
        var ordered: [CachedNote] = []
        var seen = Set<String>()
        func add(_ note: CachedNote) {
            guard !note.isProtected, !Self.isSystemNote(note.noteId), !note.noteId.isOfflineLocalNoteId,
                  !exclusion.isNoteExcludedFromCache(noteId: note.noteId, parentNoteIds: note.parentNoteIds),
                  seen.insert(note.noteId).inserted
            else { return }
            ordered.append(note)
        }
        func addIds(_ ids: [String]) {
            let found = (try? persistence.fetchCachedNotes(ids: ids, serverProfileId: profileId)) ?? [:]
            ids.compactMap { found[$0] }.forEach(add)
        }
        addIds(((try? persistence.fetchFavorites(serverProfileId: profileId)) ?? []).map(\.noteId))
        addIds(((try? persistence.fetchRecentNotes(serverProfileId: profileId, limit: 30)) ?? []).map(\.noteId))
        ((try? persistence.fetchRecentlyModifiedUnprotectedNotes(serverProfileId: profileId, limit: Self.directoryLimit)) ?? [])
            .forEach(add)
        if ordered.count > Self.directoryLimit { ordered = Array(ordered.prefix(Self.directoryLimit)) }

        let parentIds = Set(ordered.compactMap(\.parentNoteIds.first))
        let parents = (try? persistence.fetchCachedNotes(ids: Array(parentIds), serverProfileId: profileId)) ?? [:]
        return ordered.map { note in
            let parent = note.parentNoteIds.first.flatMap { parents[$0] }
            let location = parent.flatMap { parent -> String? in
                guard !parent.isProtected, parent.noteId != TriliumTreeConstants.rootNoteId else { return nil }
                let title = parent.readableTitle
                return title.isEmpty ? nil : title
            }
            return NoteWidgetDirectoryEntry(
                noteId: note.noteId,
                profileId: profileId,
                title: Self.displayTitle(note.readableTitle),
                location: location,
                symbol: Self.symbol(noteType: note.noteType, mime: note.mime)
            )
        }
    }

    // MARK: A note's copy

    func snapshot(
        noteId: String,
        profileId: String,
        persistence: PersistenceManager,
        exclusion: CacheExclusionSnapshot
    ) -> NoteWidgetSnapshot {
        guard let note = try? persistence.fetchCachedNote(id: noteId, serverProfileId: profileId),
              !exclusion.isNoteExcludedFromCache(noteId: noteId, parentNoteIds: note.parentNoteIds)
        else {
            let previous = store.readSnapshot(profileId: profileId, noteId: noteId)
            return NoteWidgetSnapshot(
                noteId: noteId, profileId: profileId, title: previous?.title ?? "", symbol: previous?.symbol ?? "doc.text",
                typeLabel: previous?.typeLabel ?? "", state: .unavailable, lines: [], updatedAt: .now
            )
        }
        let symbol = Self.symbol(noteType: note.noteType, mime: note.mime)
        let typeLabel = Self.typeLabel(noteType: note.noteType, mime: note.mime)
        if note.isProtected {
            return NoteWidgetSnapshot(
                noteId: noteId, profileId: profileId,
                title: String(localized: "Protected Note", comment: "Widget: title shown for a protected note"),
                symbol: "lock.fill", typeLabel: typeLabel, state: .protected, lines: [], updatedAt: .now
            )
        }
        let lines: [NoteWidgetLine]?
        switch NoteType(serverType: note.noteType) {
        case .book, .collection:
            lines = childLines(of: note, profileId: profileId, persistence: persistence)
        default:
            // An edit saved here that hasn't uploaded yet is what the note says.
            let body = persistence.readablePendingNoteBody(noteId: noteId, serverProfileId: profileId) ?? note.readableContent
            lines = NoteWidgetText.lines(noteType: note.noteType, mime: note.mime, body: body)
        }
        return NoteWidgetSnapshot(
            noteId: noteId, profileId: profileId, title: Self.displayTitle(note.readableTitle), symbol: symbol,
            typeLabel: typeLabel, state: lines == nil ? .noText : .content, lines: lines ?? [], updatedAt: .now
        )
    }

    /// A collection's preview: its sub-notes' titles.
    private func childLines(of note: CachedNote, profileId: String, persistence: PersistenceManager) -> [NoteWidgetLine] {
        let ids = Array(note.childNoteIds.prefix(NoteWidgetText.maxLines * 2))
        let children = (try? persistence.fetchCachedNotes(ids: ids, serverProfileId: profileId)) ?? [:]
        return ids.compactMap { children[$0] }
            .filter { !$0.isProtected && !Self.isSystemNote($0.noteId) }
            .prefix(NoteWidgetText.maxLines)
            .map { NoteWidgetLine(kind: .bullet, text: Self.displayTitle($0.readableTitle)) }
    }

    static func displayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Untitled", comment: "Widget: a note without a title") : trimmed
    }

    static func symbol(noteType: String, mime: String) -> String {
        if TriliumHandwriting.isHandwriting(serverType: noteType, mime: mime) { return NoteType.handwriting.iconName }
        if noteType == NoteType.code.rawValue, CodeNoteLanguage.isMarkdownMime(mime) { return NoteType.markdown.iconName }
        return NoteType(serverType: noteType).iconName
    }

    static func typeLabel(noteType: String, mime: String) -> String {
        if TriliumHandwriting.isHandwriting(serverType: noteType, mime: mime) { return TriliumHandwriting.displayName }
        if noteType == NoteType.code.rawValue, CodeNoteLanguage.isMarkdownMime(mime) { return NewNoteKind.title(of: .markdown) }
        return NewNoteKind.title(of: NoteType(serverType: noteType))
    }
}

/// The background refresh's part for widgets (`NotificationBackgroundRefresh`): the notes on Home and Lock Screens
/// are read from the server again, so a widget follows a note changed elsewhere without Trinote being opened.
@MainActor
enum NoteWidgetBackgroundRefresh {
    static func refresh(client: any TriliumClientProtocol, profileId: String, serverName: String?) async {
        let publisher = NoteWidgetPublisher.shared
        let persistence = PersistenceManager.shared
        let policy = CacheExclusionPolicy(persistence: persistence)
        let noteIds = await publisher.configuredNotes().filter { $0.profileId == profileId }.map(\.noteId)
        for noteId in Set(noteIds) where !Task.isCancelled {
            // An edit made here that hasn't uploaded yet stays what the widget shows.
            guard !persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId),
                  let note = try? await client.getNote(noteId), !note.isDeleted, !note.isProtected
            else { continue }
            try? persistence.cacheNoteIfAllowed(from: note, serverProfileId: profileId, policy: policy)
            if let body = try? await client.getNoteContent(noteId) {
                try? persistence.cacheNoteContentIfAllowed(
                    noteId, content: body, parentNoteIds: note.parentNoteIds, serverProfileId: profileId,
                    utcDateModified: note.utcDateModified, policy: policy
                )
            }
        }
        try? persistence.commitBatch()
        await publisher.publish(profileId: profileId, serverName: serverName)
    }
}
