import SwiftUI

/// A note map with its controls.
struct NoteMapView: View {
    @State private var model: NoteMapModel
    let onOpenNote: (String) -> Void

    @State private var page = NoteMapPage()
    @State private var linkDistance = 40.0
    @State private var keepsPlaces = false
    /// What Links goes back to from Hierarchy.
    @State private var linksKind: NoteMapKind?

    init(viewModel: NoteDetailViewModel, appState: AppState, onOpenNote: @escaping (String) -> Void) {
        _model = State(initialValue: NoteMapModel(viewModel: viewModel, appState: appState))
        self.onOpenNote = onOpenNote
    }

    /// Changes when the map must be read again.
    private var loadKey: String {
        let note = model.viewModel.note
        let labels = model.isMapNote
            ? (note.map { $0.attributes + $0.inheritedAttributes } ?? []).filter { $0.name.hasPrefix("map") }.map { "\($0.name)=\($0.value)" }.joined(separator: "|") : ""
        return "\(model.viewModel.isOnline)|\(model.appState.protectedSessionActive)|\(model.appState.hoistedNote?.noteId ?? "")|\(labels)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                if let graph = model.graph, model.phase == .ready || model.phase == .loading {
                    NoteMapWebView(
                        graph: graph, page: page, linkDistance: linkDistance, keepsPlaces: keepsPlaces, onOpen: onOpenNote
                    ) { model.isArranging = $0 }
                    .accessibilityElement()
                    .accessibilityLabel(Text(String(localized: "Note Map", comment: "Note menu item and screen title: a picture of the notes around a note")))
                    .accessibilityValue(Text(String(localized: "\(graph.nodes.count) notes", comment: "Note map: how many notes it shows")))
                }
                status
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { if model.phase == .ready, !model.isArranging { controls } }
        }
        .task(id: loadKey) { await model.load() }
        .alert(
            String(localized: "Error", comment: "Generic error title"),
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: Header

    private var showsTree: Binding<Bool> {
        Binding { model.settings.kind == .tree } set: { isTree in
            if isTree { linksKind = model.settings.kind }
            let kind = isTree ? .tree : linksKind ?? (model.isMapNote || !model.hasLinkedNotes ? .subtree : .linked)
            Task { await model.change { $0.kind = kind } }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker(String(localized: "View", comment: "Calendar and note map: menu that chooses how it is shown"), selection: showsTree) {
                Text(String(localized: "Links", comment: "Note map: shows the links between notes")).tag(false)
                Text(String(localized: "Hierarchy", comment: "Note map: shows how the notes lie under each other in the tree")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            Spacer(minLength: 0)
            Menu { options } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .tint(.primary)
            .accessibilityLabel(Text(String(localized: "Map Options", comment: "Note map: accessibility label of the options menu")))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var options: some View {
        if model.settings.kind != .tree {
            if model.hasLinkedNotes {
                Picker(String(localized: "Notes Shown", comment: "Note map: which notes it draws"), selection: Binding { model.settings.kind } set: { kind in
                    linksKind = kind
                    Task { await model.change { $0.kind = kind } }
                }) {
                    Text(String(localized: "Linked Notes", comment: "Note map: draws the notes that link to the note or that it links to")).tag(NoteMapKind.linked)
                    Text(String(localized: "Sub-Notes", comment: "Note map: draws the notes under the note and the links between them")).tag(NoteMapKind.subtree)
                }
                .pickerStyle(.inline)
            }
            if model.settings.kind == .linked {
                Picker(selection: Binding { model.settings.depth } set: { depth in Task { await model.change { $0.depth = depth } } }) {
                    ForEach(NoteMapSettings.depths, id: \.self) { depth in
                        Text(depth == 1
                            ? String(localized: "Directly Linked", comment: "Note map: only notes with a link to or from the note")
                            : String(localized: "Up to \(depth) Links Away", comment: "Note map: how far from the note other notes may be; a number from 2 to 5")
                        ).tag(depth)
                    }
                } label: {
                    Text(String(localized: "Distance", comment: "Note map: how many links away from the note other notes may be"))
                }
                .pickerStyle(.menu)
            }
            if !model.relationNames.isEmpty {
                Menu(String(localized: "Connections", comment: "Note map: which kinds of links and relations it draws")) {
                    ForEach(model.relationNames, id: \.self) { name in
                        Toggle(NoteMapModel.title(ofRelation: name), isOn: Binding { model.settings.draws(name) } set: { isOn in
                            Task { await model.change { $0.setDraws(name, isOn) } }
                        })
                    }
                }
                .menuActionDismissBehavior(.disabled)
            }
            Divider()
        }
        Toggle(isOn: Binding { !model.settings.showsAll } set: { isLimited in Task { await model.change { $0.showsAll = !isLimited } } }) {
            Text(String(localized: "Ask before Large Maps", comment: "Note map: asks before it draws more than 4,000 notes"))
            Text(String(localized: "Maps of more than 4,000 notes can be slow.", comment: "Note map: explains Ask before Large Maps"))
        }
    }

    // MARK: Over the map

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                keepsPlaces.toggle()
                page.setKeepsPlaces(keepsPlaces)
            } label: {
                Image(systemName: keepsPlaces ? "pin.fill" : "pin")
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(String(localized: "Keep Moved Notes in Place", comment: "Note map: notes stay where they are dragged to")))
            .accessibilityAddTraits(keepsPlaces ? .isSelected : [])
            Slider(value: $linkDistance, in: 5...100, step: 5)
                .tint(.secondary)
                .frame(maxWidth: 200)
                .accessibilityLabel(Text(String(localized: "Distance between Notes", comment: "Note map: slider for how far apart linked notes are drawn")))
                .onChange(of: linkDistance) { _, value in page.setLinkDistance(value) }
            Button { page.fit() } label: {
                Image(systemName: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(String(localized: "Fit to View", comment: "Note map: zooms so that the whole map is visible")))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .padding(12)
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .loading:
            if model.graph == nil { ProgressView() }
        case .ready:
            if model.isArranging {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(String(localized: "Arranging the notes…", comment: "Note map: a large map is being laid out")).foregroundStyle(.secondary)
                }
            }
        case .offline:
            message(
                String(localized: "You’re Offline", comment: "Title where a screen needs the server"), systemImage: "wifi.slash",
                String(localized: "Connect to the server to see the note map.", comment: "Note map: offline")
            )
        case .failed(let reason):
            ContentUnavailableView {
                Label(String(localized: "Couldn’t Load the Map", comment: "Note map: the server gave an error"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button(String(localized: "Retry", comment: "Retry load")) { Task { await model.load() } }.buttonStyle(.bordered)
            }
        case .tooMany(let count):
            ContentUnavailableView {
                Label(String(localized: "Large Map", comment: "Note map: more notes than are drawn without asking"), systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(String(localized: "There are \(count) notes here. Showing them all may be slow.", comment: "Note map: more notes than are drawn without asking"))
            } actions: {
                Button(String(localized: "Show Map", comment: "Note map: draws a large map this time")) { Task { await model.showAnyway() } }.buttonStyle(.bordered)
                if model.isMapNote {
                    Button(String(localized: "Always Show This Map", comment: "Note map: draws it from now on however many notes it has")) {
                        Task { await model.change { $0.showsAll = true } }
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func message(_ title: String, systemImage: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
    }
}

/// The map of an ordinary note, opened from its menu.
struct NoteMapSheet: View {
    let viewModel: NoteDetailViewModel
    let onOpenNote: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NoteMapView(viewModel: viewModel, appState: appState) { noteId in
                dismiss()
                // The note the map is of is right behind it.
                if noteId != viewModel.noteId { onOpenNote(noteId) }
            }
            .navigationTitle(viewModel.note?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Dismiss")) { dismiss() }
                }
            }
        }
        .presentationSizing(.page)
    }
}
