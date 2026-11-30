import SwiftUI

/// Pick a note from the tree (browse) or from search. Used for “include note” in the editor and
/// for the open-tabs bar “+” button.
struct NotePickerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// Hide the note being edited (cannot include self), or from another flow (e.g. not applicable).
    var excludeNoteId: String?
    /// If non-nil, overrides the default “Include note” title (e.g. add open tab from the bar).
    var navigationTitleOverride: String? = nil
    /// Hides sync / overflow toolbar on the embedded tree (link-note picker).
    var hidesEmbeddedTreeToolbar: Bool = false
    /// Hides the large “Notes” header row on the embedded tree root (link-note picker).
    var hidesEmbeddedTreeRootHeader: Bool = false
    /// Hides the open-note tab bar on the embedded tree (link-note picker).
    var hidesEmbeddedTreeTabsBar: Bool = false
    /// A switch shown above the list for a choice about how the picked note is used (the Include picker's
    /// "Add as Aside"). `nil` shows none.
    var optionToggle: OptionToggle? = nil
    let onPick: (_ noteId: String, _ title: String) -> Void

    struct OptionToggle {
        let title: String
        let footnote: String?
        let isOn: Binding<Bool>
    }

    @AppStorage("notePickerMode") private var modeRaw: String = PickerMode.search.rawValue
    @State private var searchViewModel: SearchViewModel?
    /// While a note is hoisted: on when this picker shows All Notes (its tree and its search follow it).
    @State private var showsAllNotes = false

    private var modeSelection: Binding<PickerMode> {
        Binding(
            get: { PickerMode(rawValue: modeRaw) ?? .search },
            set: { modeRaw = $0.rawValue }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: modeSelection) {
                    Label {
                        Text(String(localized: "Tree", comment: "Note picker: pick from tree"))
                    } icon: {
                        Image(systemName: "list.bullet.indent")
                    }
                    .tag(PickerMode.tree)
                    Label {
                        Text(String(localized: "Search", comment: "Note picker: pick from search"))
                    } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                    .tag(PickerMode.search)
                }
                .accessibilityLabel(String(localized: "Source", comment: "Note picker: Tree vs Search"))
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 4)

                if let optionToggle {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(optionToggle.title, isOn: optionToggle.isOn)
                        if let footnote = optionToggle.footnote {
                            Text(footnote)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                Group {
                    switch PickerMode(rawValue: modeRaw) ?? .search {
                    case .tree:
                        treeContent
                    case .search:
                        if let vm = searchViewModel {
                            searchContent(vm)
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .navigationTitle(
                navigationTitleOverride
                    ?? String(localized: "Include note", comment: "Include note picker title")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Dismiss sheet")) { dismiss() }
                }
            }
            .toolbar(hidesEmbeddedTreeTabsBar ? .hidden : .visible, for: .tabBar)
        }
        .task(id: modeRaw) {
            if PickerMode(rawValue: modeRaw) == .search, searchViewModel == nil {
                searchViewModel = SearchViewModel(appState: appState, fetchesSnippets: false)
            }
        }
    }

    @ViewBuilder
    private var treeContent: some View {
        TreeView(
            parentNoteId: TriliumTreeConstants.rootNoteId,
            parentTitle: String(localized: "Notes", comment: "Root notebook / tree title"),
            onPickParent: { noteId, title, _ in
                guard noteId != excludeNoteId else { return }
                onPick(noteId, title)
                dismiss()
            },
            showsNavigationToolbar: !hidesEmbeddedTreeToolbar,
            showsRootNotebookHeader: !hidesEmbeddedTreeRootHeader,
            showsNoteTabsBarInset: !hidesEmbeddedTreeTabsBar,
            pickerShowsAllNotes: $showsAllNotes
        )
    }

    @ViewBuilder
    private func searchContent(_ vm: SearchViewModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(String(localized: "Search notes…", comment: "Include picker search"), text: Binding(
                    get: { vm.query },
                    set: { newValue in
                        vm.query = newValue
                        vm.onQueryChanged()
                    }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { vm.searchNow() }

                if !vm.query.isEmpty {
                    Button {
                        vm.clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(String(localized: "Clear search", comment: ""))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            HoistSearchScopePicker(viewModel: vm, showsAllNotes: $showsAllNotes)

            Divider()

            if !vm.isSearching, vm.hasSearched, let notice = vm.localResultsDetails.first {
                Label(notice, systemImage: "icloud.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }

            if vm.isSearching {
                Spacer()
                ProgressView(String(localized: "Searching…", comment: ""))
                Spacer()
            } else if let err = vm.error, vm.results.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "Search Error", comment: ""), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                }
                Spacer()
            } else if vm.hasSearched && vm.results.isEmpty {
                Spacer()
                ContentUnavailableView.search(text: vm.query)
                Spacer()
            } else if vm.hasSearched {
                List {
                    ForEach(vm.results.filter { $0.noteId != excludeNoteId }) { note in
                        Button {
                            let t = note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
                            onPick(note.noteId, t)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                NoteIconView(
                                    iconClass: note.resolvedIconClass,
                                    fallbackNoteType: note.iconFallbackNoteType,
                                    size: .regular,
                                    foregroundStyle: .secondary
                                )
                                .frame(width: 24)
                                Text(note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive))
                                    .lineLimit(2)
                                Spacer()
                            }
                        }
                    }
                }
                .listStyle(.plain)
            } else {
                Spacer()
                Text(String(localized: "Type to search your notes.", comment: "Include picker empty state"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                Spacer()
            }
        }
    }
}

// MARK: - PickerMode

private enum PickerMode: String, CaseIterable {
    case tree
    case search
}
