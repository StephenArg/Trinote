import Foundation

/// The state of one note map: of a note of the type Note Map, or of any note (⋯ → Note Map).
@MainActor
@Observable
final class NoteMapModel {
    enum Phase: Equatable {
        case loading
        case offline
        case failed(String)
        /// Too many notes to draw without asking.
        case tooMany(Int)
        case ready
    }

    let viewModel: NoteDetailViewModel
    let appState: AppState
    /// The note is a map itself and keeps its settings in its labels.
    let isMapNote: Bool

    private(set) var settings = NoteMapSettings(labels: [], defaultKind: .linked)
    private(set) var phase = Phase.loading
    private(set) var graph: NoteMapGraph?
    /// The relations there are to choose from, those left out included.
    private(set) var relationNames: [String] = []
    /// The page is working out a large map before it can show it.
    var isArranging = false
    var errorMessage: String?
    private(set) var rootId = "root"
    private var isSetUp = false
    /// Show Map, for this time only.
    private var ignoresLimit = false
    private var loadTask: Task<Void, Never>?

    init(viewModel: NoteDetailViewModel, appState: AppState) {
        self.viewModel = viewModel
        self.appState = appState
        isMapNote = viewModel.note?.type == .noteMap
    }

    /// Older servers draw only the notes under a note, with those they link to.
    var hasLinkedNotes: Bool { appState.serverIsV0109 }
    private var isReadOnly: Bool {
        guard let note = viewModel.note else { return true }
        return !note.isContentWritable || labels(of: note).contains { $0.type == .label && $0.name == "readOnly" && $0.value != "false" }
    }

    private func labels(of note: NoteItem) -> [AttributeItem] { note.attributes.filter { $0.noteId == note.noteId } + note.inheritedAttributes }

    // MARK: Loading

    func load() async {
        guard let note = viewModel.note else { return }
        if isMapNote || !isSetUp {
            var read = NoteMapSettings(labels: labels(of: note), defaultKind: isMapNote || !hasLinkedNotes ? .subtree : .linked)
            // An ordinary note's own map always opens on its links.
            if !isMapNote { read.kind = hasLinkedNotes ? .linked : .subtree }
            if read.kind == .linked, !hasLinkedNotes { read.kind = .subtree }
            // What a read-only map was changed to holds while it is open.
            if !isSetUp || !isReadOnly { settings = read }
            isSetUp = true
        }
        rootId = isMapNote ? mapRoot(of: note) : note.noteId
        await fetch()
    }

    private func mapRoot(of note: NoteItem) -> String {
        switch labels(of: note).first(where: { $0.type == .label && $0.name == "mapRootNoteId" })?.value.nilIfEmpty {
        case "hoisted": appState.hoistedNote?.noteId ?? "root"
        case let id?: id
        case nil: note.parentNoteIds.first { !TriliumSharing.hiddenSystemChildNoteIds.contains($0) } ?? "root"
        }
    }

    private func fetch() async {
        loadTask?.cancel()
        let task = Task { await self.fetchNow() }
        loadTask = task
        await task.value
    }

    private func fetchNow() async {
        guard viewModel.isOnline, let client = viewModel.client else {
            // The map on the screen stays.
            if graph == nil { phase = .offline }
            return
        }
        let settings = settings, rootId = rootId
        if graph == nil { phase = .loading }
        do {
            let response = try await client.getNoteMap(noteId: rootId, settings: settings)
            let new = await Task.detached { NoteMapGraph(response, kind: settings.kind, rootId: rootId) }.value
            guard !Task.isCancelled else { return }
            if settings.kind != .tree {
                relationNames = Set(relationNames + new.relationNames + settings.excluded + settings.included)
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            if new.nodes.count > NoteMapGraph.noteLimit, !settings.showsAll, !ignoresLimit {
                phase = .tooMany(new.nodes.count)
                return
            }
            if new != graph { graph = new }
            phase = .ready
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(APIError.from(error).localizedDescription)
        }
    }

    func showAnyway() async {
        ignoresLimit = true
        await fetch()
    }

    // MARK: Changing

    func change(_ change: (inout NoteMapSettings) -> Void) async {
        let old = settings
        change(&settings)
        guard settings != old else { return }
        let new = settings
        await fetch()
        guard isMapNote, !isReadOnly, viewModel.isOnline, let client = viewModel.client else { return }
        do {
            let own = try await client.getNote(viewModel.noteId).attributes.map(AttributeItem.init)
            let edits = new.edits(from: old, own: own)
            guard !edits.isEmpty else { return }
            try await client.replaceOwnedAttributes(noteId: viewModel.noteId, try OwnedAttributeEdits.apply(.batch(edits), to: own))
            await viewModel.applyNoteAfterLabelWrite(try await client.getNote(viewModel.noteId))
        } catch {
            errorMessage = APIError.from(error).localizedDescription
        }
    }

    /// A relation's name, with words for the ones Trilium makes itself.
    static func title(ofRelation name: String) -> String {
        switch name {
        case "internalLink": String(localized: "Links in Text", comment: "Note map: the kind of connection that a link in a note's text makes")
        case "imageLink": String(localized: "Pictures in Text", comment: "Note map: the kind of connection that a picture in a note's text makes")
        case "includeNoteLink": String(localized: "Included Notes", comment: "Note map: the kind of connection that a note shown inside another makes")
        default: name
        }
    }
}
