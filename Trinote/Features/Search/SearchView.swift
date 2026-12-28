import SwiftUI
import UIKit

/// Navigation from search, optionally deep-linking into find-on-page at a specific match.
private struct SearchNoteDestination: Hashable {
    let noteId: String
    let title: String
    var findQuery: String?
    var findMatchIndex1Based: Int?
}

/// While a note is hoisted: search inside it (the default) or every note. Re-runs a search that has a query.
struct HoistSearchScopePicker: View {
    @Environment(AppState.self) private var appState
    let viewModel: SearchViewModel
    /// A picker sheet passes its tree's All Notes choice, so its tree and search agree.
    var showsAllNotes: Binding<Bool>? = nil

    var body: some View {
        if let hoisted = appState.hoistedNote {
            Picker(
                String(localized: "Search In", comment: "Search scope while a note is hoisted"),
                selection: Binding(
                    get: { showsAllNotes?.wrappedValue ?? viewModel.searchesAllNotes },
                    set: { allNotes in
                        showsAllNotes?.wrappedValue = allNotes
                        viewModel.searchesAllNotes = allNotes
                        if !viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty { viewModel.searchNow() }
                    }
                )
            ) {
                Text(hoisted.title.isEmpty
                    ? String(localized: "Hoisted Note", comment: "Search scope: the hoisted note when its title isn't known")
                    : hoisted.title)
                    .tag(false)
                Text(String(localized: "All Notes", comment: "Tree header: leave the hoisted note and show every note"))
                    .tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .onAppear {
                if let showsAllNotes { viewModel.searchesAllNotes = showsAllNotes.wrappedValue }
            }
            .onChange(of: appState.hoistedNoteId) { _, _ in
                // A new hoist starts inside the new note.
                showsAllNotes?.wrappedValue = false
                viewModel.searchesAllNotes = false
                if !viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty { viewModel.searchNow() }
            }
        }
    }
}

struct SearchView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    /// Set in the iPad split layout: notes open in the note pane instead of being pushed here.
    @Environment(\.noteWorkspace) private var noteWorkspace
    @AppStorage("useCustomTreeColors") private var useCustomTreeColors: Bool = false
    @AppStorage("treeLightBgColor") private var treeLightBgColor: String = "#F2F2F7"
    @AppStorage("treeDarkBgColor") private var treeDarkBgColor: String = "#1c1c1e"
    @State private var viewModel: SearchViewModel?
    @State private var navigateTo: SearchNoteDestination?
    @FocusState private var isSearchFieldFocused: Bool

    private var treeBgColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark ? Color(hex: treeDarkBgColor) : Color(hex: treeLightBgColor)
    }

    private var treeChromeBackground: Color {
        treeBgColor ?? Color(.systemGroupedBackground)
    }

    private var listRowBackgroundColor: Color {
        treeBgColor ?? Color(.systemBackground)
    }

    var body: some View {
        Group {
            if let viewModel {
                searchContent(viewModel)
            } else {
                ProgressView()
            }
        }
        .background(treeChromeBackground)
        .screenLargeTitle(String(localized: "Search", comment: "Search tab title"), background: treeChromeBackground)
        .task {
            if viewModel == nil {
                let vm = SearchViewModel(appState: appState)
                viewModel = vm
                vm.loadRecentSearches()
            }
            takePendingSearchQuery()
        }
        .onChange(of: appState.pendingSearchQuery) { _, _ in takePendingSearchQuery() }
        .navigationDestination(item: $navigateTo) { dest in
            NoteDetailView(
                noteId: dest.noteId,
                title: dest.title,
                pendingFindQuery: dest.findQuery,
                pendingFindMatchIndex: dest.findMatchIndex1Based
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in
            navigateTo = nil
        }
        // iPad ⌘⇧F. The first press also mounts this view, so check once on appear too.
        .onChange(of: noteWorkspace?.commandRequest) { _, request in
            if request?.command == .focusSearch { isSearchFieldFocused = true }
        }
        .onAppear {
            guard noteWorkspace?.commandRequest?.command == .focusSearch else { return }
            DispatchQueue.main.async { isSearchFieldFocused = true }
        }
    }

    /// The query of a `trilium://search` link.
    private func takePendingSearchQuery() {
        guard let viewModel, let query = appState.pendingSearchQuery else { return }
        appState.pendingSearchQuery = nil
        viewModel.query = query
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isSearchFieldFocused = true
        } else {
            viewModel.searchNow()
        }
    }

    @ViewBuilder
    private func searchContent(_ vm: SearchViewModel) -> some View {
        VStack(spacing: 0) {
            searchBar(vm)
            HoistSearchScopePicker(viewModel: vm)
            if let problem = vm.queryProblem, !vm.query.isEmpty {
                Label {
                    Text(problem)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 6)
                .accessibilityLabel(String(format: String(localized: "Search query problem: %@", comment: "VoiceOver: search lint message"), problem))
            }

            if vm.isSearching {
                Spacer()
                ProgressView(String(localized: "Searching…", comment: "Search in progress"))
                Spacer()
            } else if let error = vm.error, vm.results.isEmpty {
                Spacer()
                ContentUnavailableView {
                    Label(String(localized: "Search Error", comment: "Search failure title"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(String(localized: "Retry", comment: "Retry search")) { vm.searchNow(forceServer: true) }
                        .buttonStyle(.bordered)
                }
                Spacer()
            } else if vm.hasSearched && vm.results.isEmpty && vm.isOfflineResults {
                Spacer()
                ContentUnavailableView {
                    Label(String(localized: "No Results on This Device", comment: "Offline search: nothing found locally"), systemImage: "iphone.slash")
                } description: {
                    Text(vm.localResultsDetails.joined(separator: "\n"))
                } actions: {
                    if vm.localResultsCanRetryServer {
                        Button(String(localized: "Retry", comment: "Retry search")) { vm.searchNow(forceServer: true) }
                            .buttonStyle(.bordered)
                    }
                }
                Spacer()
            } else if vm.hasSearched && vm.results.isEmpty {
                Spacer()
                ContentUnavailableView.search(text: vm.query)
                Spacer()
            } else if vm.hasSearched {
                resultsList(vm)
            } else {
                recentSearchesList(vm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(treeChromeBackground)
    }

    private var searchFieldBackground: Color {
        colorScheme == .dark
            ? Color(.tertiarySystemFill)
            : Color.accentColor.opacity(0.12)
    }

    private var searchFieldBorder: Color {
        colorScheme == .dark
            ? Color(.separator)
            : Color.accentColor.opacity(0.35)
    }

    private func searchBar(_ vm: SearchViewModel) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(String(localized: "Search notes…", comment: "Search field placeholder"), text: Binding(
                    get: { vm.query },
                    set: { newValue in
                        let wasEmpty = vm.query.isEmpty
                        vm.query = newValue
                        vm.onQueryChanged()
                        if !wasEmpty, newValue.isEmpty {
                            isSearchFieldFocused = false
                        }
                    }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isSearchFieldFocused)
                .onSubmit { vm.searchNow() }
                .accessibilityLabel(String(localized: "Search notes", comment: "VoiceOver search field"))

                if !vm.query.isEmpty {
                    Button {
                        vm.clearSearch()
                        isSearchFieldFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(String(localized: "Clear search", comment: "VoiceOver"))
                }
            }
            .padding(10)
            .background(searchFieldBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(searchFieldBorder, lineWidth: 1)
            }
        }
        .padding(.horizontal)
        .padding(.top)
        .padding(.bottom, 4)
        .background(treeChromeBackground)
    }

    private func openNote(_ note: NoteItem, findQuery: String?, matchIndex1Based: Int?) {
        let title = note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
        if let noteWorkspace {
            noteWorkspace.open(NoteRoute(
                noteId: note.noteId,
                title: title,
                pendingFindQuery: findQuery,
                pendingFindMatchIndex: matchIndex1Based
            ))
            return
        }
        navigateTo = SearchNoteDestination(
            noteId: note.noteId,
            title: title,
            findQuery: findQuery,
            findMatchIndex1Based: matchIndex1Based
        )
    }

    private func resultsList(_ vm: SearchViewModel) -> some View {
        List {
            if vm.isOfflineResults {
                Section {
                    localResultsBanner(vm)
                        .listRowBackground(Color.orange.opacity(0.08))
                }
            }

            Section {
                ForEach(vm.results) { note in
                    searchResultSection(note: note, vm: vm)
                        .listRowBackground(listRowBackgroundColor)
                }
            } header: {
                Text(
                    vm.results.count == 1
                        ? String(localized: "1 result", comment: "Search results count")
                        : String(localized: "\(vm.results.count) results", comment: "Search results count")
                )
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(treeChromeBackground)
    }

    /// Why these results come from this device, and what they may be missing; Retry asks the server again.
    private func localResultsBanner(_ vm: SearchViewModel) -> some View {
        let lines = vm.localResultsDetails
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "icloud.slash")
                .font(.caption)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let first = lines.first {
                    Text(first)
                        .font(.caption)
                }
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if vm.localResultsCanRetryServer {
                Button(String(localized: "Retry", comment: "Retry search")) { vm.searchNow(forceServer: true) }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .foregroundStyle(.orange)
    }

    private static let maxVisibleMatches = 20

    @ViewBuilder
    private func searchResultSection(note: NoteItem, vm: SearchViewModel) -> some View {
        let canExpand = note.type.supportsReadOnlyOnPageFind
        let expanded = vm.expandedMatchNoteIds.contains(note.noteId)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if canExpand {
                    Button {
                        vm.toggleMatchExpansion(for: note)
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        expanded
                            ? String(localized: "Hide matches", comment: "Search result expand")
                            : String(localized: "Show matches", comment: "Search result expand")
                    )
                }

                Button {
                    openNote(note, findQuery: nil, matchIndex1Based: nil)
                } label: {
                    SearchResultRow(
                        note: note,
                        searchQuery: vm.query,
                        showTrailingChevron: true,
                        snippet: vm.snippetsByNoteId[note.noteId]
                    )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if expanded && canExpand {
                matchExpansionContent(note: note, vm: vm)
            }
        }
        .environment(appState)
    }

    @ViewBuilder
    private func matchExpansionContent(note: NoteItem, vm: SearchViewModel) -> some View {
        let allMatches = vm.matchLines(for: note.noteId)
        let visibleMatches = Array(allMatches.prefix(Self.maxVisibleMatches))
        let hasMore = allMatches.count > Self.maxVisibleMatches

        if vm.loadingMatchNoteIds.contains(note.noteId) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(String(localized: "Loading matches…", comment: "Search expansion"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 30)
            .padding(.bottom, 8)
        } else if let err = vm.matchLoadErrorByNoteId[note.noteId],
                  allMatches.isEmpty {
            Text(err)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 30)
                .padding(.bottom, 8)
        }

        ForEach(visibleMatches) { match in
            Button {
                let q = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
                openNote(note, findQuery: q, matchIndex1Based: match.matchIndex1Based)
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    Text("–")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    SearchMatchPreviewLine(text: match.previewLine, query: vm.query)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
                .padding(.leading, 30)
            }
            .buttonStyle(.plain)
        }

        if hasMore {
            HStack(spacing: 6) {
                Text("–")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(String(localized: "more references in note", comment: "Search match truncation"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .italic()
            }
            .padding(.vertical, 4)
            .padding(.leading, 30)
        }
    }

    @ViewBuilder
    private func recentSearchesList(_ vm: SearchViewModel) -> some View {
        if vm.recentSearches.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(String(localized: "Search your notes", comment: "Search empty state title"))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text(String(localized: "Type to search by title, content, or attributes", comment: "Search empty state hint"))
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            Spacer()
        } else {
            List {
                ForEach(vm.recentSearches, id: \.id) { search in
                    Button {
                        vm.selectRecentSearch(search)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(search.query)
                                    .font(.body)
                                    .lineLimit(2)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                                Text(search.searchedAt.relativeDisplay)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.quaternary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(listRowBackgroundColor)
                }
                .onDelete { offsets in
                    vm.deleteRecentSearches(at: offsets)
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(treeChromeBackground)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Text(String(localized: "Recent Searches", comment: "Search history section"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                    Spacer()
                    Button(String(localized: "Clear", comment: "Clear all recent searches")) {
                        vm.clearRecentSearches()
                    }
                    .font(.subheadline)
                    .accessibilityHint(String(localized: "Clears all recent searches", comment: "Clear recent searches accessibility hint"))
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
                .background(treeChromeBackground)
            }
        }
    }
}

// MARK: - Query highlight (titles + previews)

enum SearchQueryHighlight {
    static func attributedString(text: String, query: String) -> AttributedString {
        attributedString(text: text, terms: [query], options: [.caseInsensitive])
    }

    /// Highlights every term (offline results: each word or phrase of the query, ignoring case and accents as the
    /// offline index does).
    static func attributedString(
        text: String,
        terms: [String],
        options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    ) -> AttributedString {
        let mutable = NSMutableAttributedString(string: text)
        let nsText = text as NSString
        let len = nsText.length
        let bg = UIColor.systemYellow.withAlphaComponent(0.38)
        for term in terms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var loc = 0
            while loc < len {
                let r = nsText.range(of: trimmed, options: options, range: NSRange(location: loc, length: len - loc))
                if r.location == NSNotFound { break }
                mutable.addAttribute(.backgroundColor, value: bg, range: r)
                loc = r.location + max(r.length, 1)
            }
        }
        return AttributedString(mutable)
    }
}

struct SearchMatchPreviewLine: View {
    let text: String
    let query: String

    var body: some View {
        Text(SearchQueryHighlight.attributedString(text: text, query: query))
            .font(.caption)
            .foregroundStyle(.primary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
    }
}

struct SearchResultRow: View {
    let note: NoteItem
    /// Current search query; title matches are highlighted (case-insensitive).
    var searchQuery: String = ""
    var showTrailingChevron: Bool = true
    /// Trilium's snippet for this result (matched text and breadcrumb), when the server sent one.
    var snippet: SearchResultSnippet? = nil
    /// Several terms to highlight in the title instead of `searchQuery`, for a saved search.
    var highlightTerms: [String] = []

    @Environment(AppState.self) private var appState
    @AppStorage("useTriliumNoteColors") private var useTriliumNoteColors: Bool = true

    private var displayTitle: String {
        note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
    }

    private var titleHighlightQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Breadcrumb under root (same as Recents); empty when it would only repeat the title.
    private var pathDisplay: String {
        guard let profileId = appState.activeProfile?.id else { return "" }
        let pathFull = PersistenceManager.shared.cachedNotePathDisplay(
            noteId: note.noteId,
            leafTitle: note.title,
            leafIsProtected: note.isProtected,
            serverProfileId: profileId,
            protectedSessionActive: appState.protectedSessionActive
        )
        if pathFull != displayTitle { return pathFull }
        // Not in the local cache: the server's breadcrumb, which ends with the note's own title.
        guard let serverPath = snippet?.pathTitle, serverPath != displayTitle else { return "" }
        return serverPath
    }

    private var modifiedLabel: String? {
        let raw = note.dateModified.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return raw.triliumDate()?.relativeDisplay ?? raw
    }

    /// Trilium `#color` when enabled; suppressed for locked protected notes (matches Recents).
    private var triliumColor: Color? {
        guard useTriliumNoteColors else { return nil }
        if note.isProtected, !appState.protectedSessionActive { return nil }
        return TriliumNoteColorMapper.swiftUIColor(for: note.colorLabelValue)
    }

    @ViewBuilder
    private var titleView: some View {
        let color = triliumColor ?? Color.primary
        Group {
            if !highlightTerms.isEmpty {
                Text(SearchQueryHighlight.attributedString(text: displayTitle, terms: highlightTerms))
            } else if titleHighlightQuery.isEmpty {
                Text(displayTitle)
            } else {
                Text(SearchQueryHighlight.attributedString(text: displayTitle, query: titleHighlightQuery))
            }
        }
        .font(.body)
        .lineLimit(2)
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private var effectiveIconClass: String? {
        let profileId = appState.activeProfile?.id
        if let resolved = NoteIconClassResolver.effectiveIconClass(
            noteId: note.noteId,
            ownIconClass: note.iconClass,
            templateRelationValue: note.templateRelationValue,
            parentNoteProvider: { parentId in
                guard let profileId else { return nil }
                return PersistenceManager.shared.parentNoteContextForIconWalk(
                    noteId: parentId,
                    serverProfileId: profileId
                )
            },
            templateIconClassProvider: { target in
                guard let profileId else {
                    return TriliumBuiltinTemplateIcons.iconClass(for: target)
                }
                return PersistenceManager.shared.cachedTemplateIconClass(
                    templateTarget: target,
                    serverProfileId: profileId
                )
            }
        ) {
            return resolved
        }
        guard let profileId else { return note.resolvedIconClass }
        return PersistenceManager.shared.cachedEffectiveNoteIconClass(noteId: note.noteId, serverProfileId: profileId)
            ?? note.resolvedIconClass
    }

    var body: some View {
        HStack(spacing: 12) {
            NoteIconView(
                iconClass: effectiveIconClass,
                fallbackNoteType: note.iconFallbackNoteType,
                size: .regular,
                foregroundStyle: triliumColor ?? .secondary
            )
            .frame(width: 24)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                titleView

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let modifiedLabel {
                        Text(modifiedLabel)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if !pathDisplay.isEmpty {
                        Text(pathDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if let content = snippet?.content {
                    Text(content)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 2)
                }
                if let attribute = snippet?.attribute {
                    Text(attribute)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showTrailingChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.quaternary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("\(displayTitle), \(note.uiNoteTypeDisplayName)")
    }
}

#Preview {
    NavigationStack {
        SearchView()
    }
    .environment(AppState())
    .modelContainer(PersistenceManager.shared.container)
}
