import SwiftUI
import SwiftData

private enum FavoritesSortOrder: String, CaseIterable {
    case titleAscending = "A–Z"
    case titleDescending = "Z–A"
}

/// One top-level notebook (child of `root`) and its favorited descendants.
private struct FavoriteNotebookSection: Identifiable {
    let id: String
    let title: String
    let items: [FavoriteNoteItem]
}

struct FavoritesView: View {
    var onNoteDeleted: (() -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    /// Set in the iPad split layout: notes open in the note pane instead of being pushed here.
    @Environment(\.noteWorkspace) private var noteWorkspace
    @AppStorage("useTriliumNoteColors") private var useTriliumNoteColors: Bool = true
    @AppStorage("useCustomTreeColors") private var useCustomTreeColors: Bool = false
    @AppStorage("treeLightBgColor") private var treeLightBgColor: String = "#F2F2F7"
    @AppStorage("treeDarkBgColor") private var treeDarkBgColor: String = "#1c1c1e"
    @State private var favorites: [FavoriteNoteItem] = []
    /// Same row chrome as Recents: path from cache, tree “notebook” icon, last-open time when known.
    @State private var pathByNoteId: [String: String] = [:]
    @State private var displayTitleByNoteId: [String: String] = [:]
    @State private var iconContextByNoteId: [String: NoteRowIconContext] = [:]
    @State private var lastAccessByNoteId: [String: Date] = [:]
    /// Raw value of the leaf note's `#color` label (Trilium tree color), per note id.
    @State private var colorLabelByNoteId: [String: String] = [:]
    @State private var navigateToNote: (String, String)?
    @State private var isEditMode = false
    @State private var selectedIds: Set<String> = []
    @State private var sortOrder: FavoritesSortOrder = .titleAscending
    @State private var deleteError: String?

    @State private var confirmRemoveFromFavorites = false
    @State private var confirmBulkDelete = false
    @State private var eraseNotesOnBulkDelete = false
    /// A delete waiting for protected notes to be unlocked (issue #44).
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?
    @State private var confirmOpenDuplicatePicker = false
    @State private var confirmRunDuplicate = false
    @State private var showDuplicateParentPicker = false
    @State private var duplicateTargetParent: DuplicateParent?
    @State private var isBulkWorking = false

    private struct DuplicateParent: Equatable {
        let id: String
        let title: String
    }

    private var selectedCount: Int { selectedIds.count }

    private var bulkDuplicateConfirmMessage: String {
        guard let p = duplicateTargetParent else { return "" }
        return String(localized: "Create \(selectedCount) duplicate(s) under “\(p.title)”?", comment: "Favorites bulk duplicate confirm")
    }

    private var treeBgColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark ? Color(hex: treeDarkBgColor) : Color(hex: treeLightBgColor)
    }

    private var treeChromeBackground: Color {
        treeBgColor ?? Color(.systemGroupedBackground)
    }

    private var groupedFavoriteSections: [FavoriteNotebookSection] {
        guard let profileId = appState.activeProfile?.id, !favorites.isEmpty else { return [] }
        let pm = PersistenceManager.shared
        var buckets: [String: [FavoriteNoteItem]] = [:]
        var titles: [String: String] = [:]

        for fav in favorites {
            let key: String
            if let topId = pm.topLevelNotebookId(noteId: fav.noteId, serverProfileId: profileId) {
                key = topId
                if titles[key] == nil {
                    if let cached = try? pm.fetchCachedNote(id: topId, serverProfileId: profileId) {
                        let t = cached.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let raw = t.isEmpty ? String(localized: "Notebook", comment: "Default notebook title") : t
                        titles[key] = NoteItem.maskedStoredTitle(
                            raw,
                            isProtected: cached.isProtected,
                            protectedSessionActive: appState.protectedSessionActive
                        )
                    } else {
                        titles[key] = String(localized: "Notebook", comment: "Default notebook title")
                    }
                }
            } else {
                key = "__other__"
                titles[key] = String(localized: "Other", comment: "Favorites grouping")
            }
            buckets[key, default: []].append(fav)
        }

        let sortKey: (FavoriteNoteItem) -> String = { fav in
            pm.displayTitle(storedTitle: fav.title, noteId: fav.noteId, serverProfileId: profileId)
        }
        let sortedItems: ([FavoriteNoteItem]) -> [FavoriteNoteItem] = { notes in
            switch sortOrder {
            case .titleAscending:
                notes.sorted { sortKey($0).localizedCaseInsensitiveCompare(sortKey($1)) == .orderedAscending }
            case .titleDescending:
                notes.sorted { sortKey($0).localizedCaseInsensitiveCompare(sortKey($1)) == .orderedDescending }
            }
        }

        let keys = buckets.keys.sorted { a, b in
            if a == "__other__" { return false }
            if b == "__other__" { return true }
            return (titles[a] ?? "").localizedCaseInsensitiveCompare(titles[b] ?? "") == .orderedAscending
        }

        return keys.map { k in
            FavoriteNotebookSection(id: k, title: titles[k] ?? k, items: sortedItems(buckets[k] ?? []))
        }
    }

    var body: some View {
        mainContent
            .screenLargeTitle(String(localized: "Favorites", comment: "Favorites tab title"), background: treeChromeBackground)
            .toolbar { toolbarContent }
            .onAppear { loadFavorites() }
            .onReceive(NotificationCenter.default.publisher(for: .favoritesChanged)) { _ in loadFavorites() }
            .refreshable { loadFavorites() }
            .onChange(of: appState.protectedSessionActive) { _, _ in loadFavorites() }
            .onChange(of: appState.activeProfile?.id) { _, _ in loadFavorites() }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in
                navigateToNote = nil
            }
            .alert(String(localized: "Delete Failed", comment: "Favorites error"), isPresented: deleteErrorBinding) {
                Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) { deleteError = nil }
            } message: {
                Text(deleteError ?? "")
            }
            .alert(String(localized: "Remove from Favorites?", comment: "Favorites bulk confirm"), isPresented: $confirmRemoveFromFavorites) {
                Button(String(localized: "Cancel", comment: "Favorites alert"), role: .cancel) {}
                Button(String(localized: "Remove", comment: "Favorites alert"), role: .destructive) {
                    performBulkRemoveFromFavorites()
                }
            } message: {
                Text(String(localized: "Remove \(selectedCount) note(s) from Favorites? They will not be deleted from the server.", comment: "Favorites bulk remove"))
            }
            .noteDeleteConfirmationAlert(
                isPresented: $confirmBulkDelete,
                title: String(localized: "Delete Notes?", comment: "Favorites bulk delete"),
                message: NoteDeleteConfirmationCopy.bulkMessage(count: selectedCount),
                erasePermanently: $eraseNotesOnBulkDelete,
                onConfirm: {
                    let erase = eraseNotesOnBulkDelete
                    Task { await performBulkDeleteNotes(eraseNotes: erase) }
                },
                onCancel: { eraseNotesOnBulkDelete = false }
            )
            .protectedDeleteUnlockPrompt($protectedDeleteRequest)
            .alert(String(localized: "Duplicate Notes", comment: "Favorites duplicate flow"), isPresented: $confirmOpenDuplicatePicker) {
                Button(String(localized: "Cancel", comment: "Favorites alert"), role: .cancel) {}
                Button(String(localized: "Continue", comment: "Favorites duplicate")) {
                    showDuplicateParentPicker = true
                }
            } message: {
                Text(String(localized: "Next, choose a parent in the tree. \(selectedCount) duplicate(s) will be created as children of that note, or you can place them at the top level under Notes.", comment: "Favorites duplicate hint"))
            }
            .alert(String(localized: "Create Duplicates?", comment: "Favorites duplicate confirm"), isPresented: $confirmRunDuplicate) {
                Button(String(localized: "Cancel", comment: "Favorites alert"), role: .cancel) {
                    duplicateTargetParent = nil
                }
                Button(String(localized: "Create", comment: "Favorites duplicate")) {
                    Task { await performBulkDuplicate() }
                }
            } message: {
                Text(bulkDuplicateConfirmMessage)
            }
            .navigationDestination(item: navigateToNoteBinding) { item in
                NoteDetailView(noteId: item.noteId, title: item.title)
            }
            .sheet(isPresented: $showDuplicateParentPicker) {
                ParentPickerSheet(
                    navigationTitle: String(localized: "Choose Parent"),
                    instruction: String(localized: "Choose where to place the duplicates. Use the tree to open folders, then tap a note to select it as the parent."),
                    topLevelButtonTitle: String(localized: "Top level (under Notes)"),
                    onPick: { parentId, title, _ in
                        duplicateTargetParent = DuplicateParent(id: parentId, title: title)
                        showDuplicateParentPicker = false
                        confirmRunDuplicate = true
                    }
                )
                .environment(appState)
            }
    }

    private var deleteErrorBinding: Binding<Bool> {
        Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )
    }

    private var navigateToNoteBinding: Binding<NoteNavItem?> {
        Binding(
            get: { navigateToNote.map { NoteNavItem(noteId: $0.0, title: $0.1) } },
            set: { navigateToNote = $0.map { ($0.noteId, $0.title) } }
        )
    }

    @ViewBuilder
    private var mainContent: some View {
        if favorites.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "No Favorites", comment: "Favorites empty"), systemImage: "star")
            } description: {
                Text(String(localized: "Long-press a note in the tree and choose “Add to Favorites” to add it here.", comment: "Favorites empty hint"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(treeChromeBackground)
        } else {
            favoritesList
        }
    }

    private var favoritesList: some View {
        let sections = groupedFavoriteSections
        return List {
            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                Section {
                    favoriteSectionBanner(section)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(Array(section.items.enumerated()), id: \.element.id) { itemIndex, fav in
                        let isLastInSection = itemIndex == section.items.count - 1
                        let hasHeaderBelow = isLastInSection && sectionIndex < sections.count - 1
                        favoriteListItem(fav)
                            .listRowBackground(treeBgColor ?? Color(.systemBackground))
                            .listRowSeparator(hasHeaderBelow ? .hidden : .automatic, edges: .bottom)
                    }
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .background(treeChromeBackground)
        .disabled(isBulkWorking)
    }

    private func favoriteSectionBanner(_ section: FavoriteNotebookSection) -> some View {
        let headerIcon = sectionHeaderIconContext(for: section)
        return HStack(spacing: 8) {
            NoteIconView(
                iconClass: headerIcon.iconClass,
                fallbackNoteType: headerIcon.fallbackNoteType,
                size: .regular,
                foregroundStyle: .secondary
            )
            .frame(width: 22, alignment: .center)
            .accessibilityHidden(true)
            Text(section.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                (treeBgColor ?? Color(.systemBackground))
                Color.accentColor.opacity(0.10)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .frame(maxWidth: .infinity)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func sectionHeaderIconContext(for section: FavoriteNotebookSection) -> NoteRowIconContext {
        guard let profileId = appState.activeProfile?.id else {
            return NoteRowIconContext(iconClass: nil, fallbackNoteType: .text)
        }
        if section.id == "__other__" {
            return NoteRowIconContext(iconClass: nil, fallbackNoteType: .collection)
        }
        return PersistenceManager.shared.recentsRowIconContext(
            noteId: section.id,
            fallbackNoteType: NoteType.text.rawValue,
            serverProfileId: profileId
        )
    }

    @ViewBuilder
    private func favoriteListItem(_ fav: FavoriteNoteItem) -> some View {
        Group {
            if isEditMode {
                Button { toggleSelection(fav.noteId) } label: { favoriteRow(fav) }
                    .buttonStyle(.plain)
            } else {
                Button {
                    let navTitle = displayTitleByNoteId[fav.noteId] ?? fav.title
                    if let noteWorkspace {
                        noteWorkspace.open(NoteRoute(noteId: fav.noteId, title: navTitle))
                    } else {
                        navigateToNote = (fav.noteId, navTitle)
                    }
                } label: { favoriteRow(fav) }
                    .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .contextMenu { contextMenuContent(for: fav) }
    }

    @ViewBuilder
    private func contextMenuContent(for fav: FavoriteNoteItem) -> some View {
        Button { sortOrder = .titleAscending } label: {
            Label(String(localized: "Sort by Title (A–Z)", comment: "Favorites context menu"), systemImage: "arrow.up")
        }
        Button { sortOrder = .titleDescending } label: {
            Label(String(localized: "Sort by Title (Z–A)", comment: "Favorites context menu"), systemImage: "arrow.down")
        }
        Divider()
        Button(role: .destructive) {
            ProtectedDeleteGuard.requestDelete(
                noteIds: [fav.noteId],
                appState: appState,
                request: $protectedDeleteRequest
            ) {
                Task { await deleteNote(fav) }
            }
        } label: {
            Label(String(localized: "Delete Note", comment: "Favorites context menu"), systemImage: "trash")
        }
        Button { removeFavorite(fav) } label: {
            Label(String(localized: "Remove from Favorites", comment: "Favorites context menu"), systemImage: "star.slash")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 16) {
                if isEditMode, !selectedIds.isEmpty {
                    Menu {
                        Button {
                            confirmRemoveFromFavorites = true
                        } label: {
                            Label(String(localized: "Remove from Favorites", comment: "Favorites bulk menu"), systemImage: "star.slash")
                        }
                        .disabled(isBulkWorking)

                        Button(role: .destructive) {
                            ProtectedDeleteGuard.requestDelete(
                                noteIds: selectedIds,
                                appState: appState,
                                request: $protectedDeleteRequest
                            ) {
                                eraseNotesOnBulkDelete = false
                                confirmBulkDelete = true
                            }
                        } label: {
                            Label(String(localized: "Delete Notes", comment: "Favorites bulk menu"), systemImage: "trash")
                        }
                        .disabled(isBulkWorking)

                        Button {
                            confirmOpenDuplicatePicker = true
                        } label: {
                            Label(String(localized: "Duplicate under Parent…", comment: "Favorites bulk menu"), systemImage: "doc.on.doc")
                        }
                        .disabled(isBulkWorking)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(String(localized: "Bulk actions", comment: "Favorites toolbar"))
                }
                if !favorites.isEmpty {
                    Button(isEditMode ? String(localized: "Done", comment: "Favorites edit mode") : String(localized: "Edit", comment: "Favorites edit mode")) {
                        isEditMode.toggle()
                        if !isEditMode { selectedIds.removeAll() }
                    }
                    .disabled(isBulkWorking)
                }
            }
        }
    }

    private func favoriteRow(_ fav: FavoriteNoteItem) -> some View {
        HStack(spacing: 12) {
            if isEditMode {
                Image(systemName: selectedIds.contains(fav.noteId) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedIds.contains(fav.noteId) ? Color.accentColor : Color.secondary)
            }
            let rowIcon = favoritesRowIcon(for: fav)
            NoteIconView(
                iconClass: rowIcon.iconClass,
                fallbackNoteType: rowIcon.fallbackNoteType,
                size: .regular,
                foregroundStyle: resolvedIconColor(for: fav)
            )
            .frame(width: 24)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitleByNoteId[fav.noteId] ?? fav.title)
                    .font(.body)
                    .lineLimit(2)
                    .foregroundStyle(resolvedTitleColor(for: fav))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let accessLabel = favoritesAccessLabel(for: fav) {
                        Text(accessLabel)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let path = pathByNoteId[fav.noteId], !path.isEmpty {
                        Text(path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isEditMode {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.quaternary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func favoritesRowIcon(for fav: FavoriteNoteItem) -> NoteRowIconContext {
        if let ctx = iconContextByNoteId[fav.noteId] { return ctx }
        return NoteRowIconContext(
            iconClass: nil,
            fallbackNoteType: NoteType(serverType: fav.noteType)
        )
    }

    private func favoritesAccessLabel(for fav: FavoriteNoteItem) -> String? {
        guard let d = lastAccessByNoteId[fav.noteId] else { return nil }
        return d.relativeDisplay
    }

    private func triliumColor(for fav: FavoriteNoteItem) -> Color? {
        guard useTriliumNoteColors else { return nil }
        if let profileId = appState.activeProfile?.id,
           let cached = try? PersistenceManager.shared.fetchCachedNote(id: fav.noteId, serverProfileId: profileId),
           cached.isProtected,
           !appState.protectedSessionActive {
            return nil
        }
        return TriliumNoteColorMapper.swiftUIColor(for: colorLabelByNoteId[fav.noteId])
    }

    private func resolvedTitleColor(for fav: FavoriteNoteItem) -> Color {
        triliumColor(for: fav) ?? .primary
    }

    private func resolvedIconColor(for fav: FavoriteNoteItem) -> Color {
        triliumColor(for: fav) ?? .secondary
    }

    private func toggleSelection(_ noteId: String) {
        if selectedIds.contains(noteId) {
            selectedIds.remove(noteId)
        } else {
            selectedIds.insert(noteId)
        }
    }

    private func loadFavorites() {
        guard let profileId = appState.activeProfile?.id else {
            favorites = []
            pathByNoteId = [:]
            displayTitleByNoteId = [:]
            iconContextByNoteId = [:]
            lastAccessByNoteId = [:]
            colorLabelByNoteId = [:]
            return
        }
        let pm = PersistenceManager.shared
        do {
            let raw = try pm.fetchFavorites(serverProfileId: profileId)
            var paths: [String: String] = [:]
            var titlesOut: [String: String] = [:]
            var icons: [String: NoteRowIconContext] = [:]
            var access: [String: Date] = [:]
            var colors: [String: String] = [:]
            var visible: [FavoriteNoteItem] = []
            visible.reserveCapacity(raw.count)

            for fav in raw {
                if GhostNoteTracker.shared.contains(fav.noteId, serverProfileId: profileId) {
                    continue
                }

                let leafProtected = (try? pm.fetchCachedNote(id: fav.noteId, serverProfileId: profileId))?.isProtected ?? false
                let rowTitle = pm.displayTitle(storedTitle: fav.title, noteId: fav.noteId, serverProfileId: profileId)

                let pathFull = pm.cachedNotePathDisplay(
                    noteId: fav.noteId,
                    leafTitle: rowTitle,
                    leafIsProtected: leafProtected,
                    serverProfileId: profileId,
                    protectedSessionActive: appState.protectedSessionActive
                )
                let pathUI = (pathFull == rowTitle) ? "" : pathFull

                let hasCachedLeaf = (try? pm.fetchCachedNote(id: fav.noteId, serverProfileId: profileId)) != nil
                if !hasCachedLeaf && pathUI.isEmpty {
                    continue
                }

                visible.append(fav)
                paths[fav.noteId] = pathUI
                titlesOut[fav.noteId] = rowTitle

                icons[fav.noteId] = pm.recentsRowIconContext(
                    noteId: fav.noteId,
                    fallbackNoteType: fav.noteType,
                    serverProfileId: profileId
                )
                if let recent = try? pm.fetchRecentNote(noteId: fav.noteId, serverProfileId: profileId) {
                    access[fav.noteId] = recent.accessedAt
                }
                if let colorRaw = pm.cachedNoteColorLabel(noteId: fav.noteId, serverProfileId: profileId) {
                    colors[fav.noteId] = colorRaw
                }
            }

            favorites = visible
            pathByNoteId = paths
            displayTitleByNoteId = titlesOut
            iconContextByNoteId = icons
            lastAccessByNoteId = access
            colorLabelByNoteId = colors
        } catch {
            Log.persistence.error("Failed to load favorites: \(error)")
            favorites = []
            pathByNoteId = [:]
            displayTitleByNoteId = [:]
            iconContextByNoteId = [:]
            lastAccessByNoteId = [:]
            colorLabelByNoteId = [:]
        }
    }

    private func performBulkRemoveFromFavorites() {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            try PersistenceManager.shared.removeFavorites(noteIds: selectedIds, serverProfileId: profileId)
            loadFavorites()
            selectedIds.removeAll()
            isEditMode = false
        } catch {
            Log.persistence.error("Failed to remove favorites: \(error)")
        }
    }

    private func performBulkDeleteNotes(eraseNotes: Bool) async {
        guard appState.client != nil, appState.activeProfile?.id != nil else {
            deleteError = String(localized: "Cannot delete while offline.", comment: "Deleting notes without a connection")
            return
        }
        let ids = Array(selectedIds)
        // Protected notes locked again since the unlock prompt (issue #44).
        if ProtectedDeleteGuard.needsUnlock(noteIds: ids, appState: appState) {
            confirmBulkDelete = false
            deleteError = ProtectedDeleteGuard.Failure.locked.errorDescription
            return
        }
        isBulkWorking = true
        defer { isBulkWorking = false }
        for noteId in ids where noteId != "root" {
            if let fav = favorites.first(where: { $0.noteId == noteId }) {
                await deleteFavoriteNoteOnServer(fav, postSync: false, eraseNotes: eraseNotes)
            }
        }
        confirmBulkDelete = false
        selectedIds.removeAll()
        isEditMode = false
        loadFavorites()
        onNoteDeleted?()
    }

    private func performBulkDuplicate() async {
        guard let client = appState.client, let parent = duplicateTargetParent, let profileId = appState.activeProfile?.id else {
            duplicateTargetParent = nil
            return
        }
        isBulkWorking = true
        defer {
            isBulkWorking = false
            duplicateTargetParent = nil
            confirmRunDuplicate = false
        }
        let ids = Array(selectedIds)
        var failures = 0
        for noteId in ids {
            do {
                let response = try await client.duplicateNoteAsChild(sourceNoteId: noteId, parentNoteId: parent.id, withChildren: true)
                try? PersistenceManager.shared.cacheNote(from: response.note, serverProfileId: profileId)
                try? PersistenceManager.shared.cacheBranch(from: response.branch, serverProfileId: profileId)
                try? PersistenceManager.shared.commitBatch()
            } catch {
                failures += 1
                Log.api.error("Bulk duplicate failed for \(noteId): \(error)")
            }
        }
        if failures > 0 {
            deleteError = failures == ids.count
                ? String(localized: "Could not duplicate the selected notes.", comment: "Favorites: duplicating several notes")
                : String(localized: "\(failures) of \(ids.count) notes could not be duplicated (e.g. protected notes).", comment: "Favorites: duplicating several notes")
        }
        selectedIds.removeAll()
        isEditMode = false
        loadFavorites()
        onNoteDeleted?()
    }

    private func removeFavorite(_ fav: FavoriteNoteItem) {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            try PersistenceManager.shared.removeFavorite(noteId: fav.noteId, serverProfileId: profileId)
            loadFavorites()
        } catch {
            Log.persistence.error("Failed to remove favorite: \(error)")
        }
    }

    private func deleteNote(_ fav: FavoriteNoteItem) async {
        await deleteFavoriteNoteOnServer(fav, postSync: true, eraseNotes: false)
    }

    private func deleteFavoriteNoteOnServer(_ fav: FavoriteNoteItem, postSync: Bool, eraseNotes: Bool) async {
        guard let client = appState.client, let profileId = appState.activeProfile?.id else {
            if postSync { deleteError = String(localized: "Cannot delete while offline.", comment: "Deleting notes without a connection") }
            return
        }
        guard fav.noteId != "root" else { return }
        do {
            try ProtectedDeleteGuard.check(noteIds: [fav.noteId], appState: appState)
            try await client.deleteNote(fav.noteId, eraseNotes: eraseNotes)
            GhostNoteTracker.shared.add(fav.noteId, serverProfileId: profileId)
            PersistenceManager.shared.removeFavoritesForCachedSubtree(rootNoteId: fav.noteId, serverProfileId: profileId)
            PersistenceManager.shared.closeOpenNoteTabs(forDeletedNoteId: fav.noteId, serverProfileId: profileId)
            try? PersistenceManager.shared.deleteCachedNotes(noteIds: [fav.noteId], serverProfileId: profileId)
            loadFavorites()
            if postSync { onNoteDeleted?() }
        } catch {
            if postSync {
                deleteError = (error as? ProtectedDeleteGuard.Failure)?.errorDescription
                    ?? APIError.from(error).localizedDescription
            }
            Log.api.error("Failed to delete note: \(error)")
        }
    }
}

#Preview {
    NavigationStack {
        FavoritesView()
    }
    .environment(AppState())
    .modelContainer(PersistenceManager.shared.container)
}
