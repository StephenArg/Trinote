import SwiftUI

/// Set Reminder…: the reminders of a note from the note menu, the tree or the list of reminders. A note without one
/// opens on a new reminder.
struct NoteRemindersSheet: View {
    let noteId: String
    let title: String
    /// The label of the reminder to open first.
    var attributeId: String?
    /// The note as it is open on screen; nil reads it from the server.
    var openNote: NoteDetailViewModel?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var model: NoteAttributesModel?
    @State private var startsWithNew = false
    @State private var path: [AttributeRoute] = []
    @State private var loadError: String?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(startsWithNew
                            ? String(localized: "Cancel", comment: "Cancel button")
                            : String(localized: "Done", comment: "Dismiss sheet")) { dismiss() }
                    }
                }
                .navigationDestination(for: AttributeRoute.self) { route in
                    if let model { AttributeRouteDestination(route: route, model: model) }
                }
        }
        .task { if model == nil { await load() } }
        .alert(
            String(localized: "Error", comment: "Generic error title"),
            isPresented: Binding(get: { model?.errorMessage != nil }, set: { if !$0 { model?.errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(model?.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in dismiss() }
    }

    @ViewBuilder
    private var content: some View {
        if let model {
            if startsWithNew {
                AttributeRouteDestination(route: .reminder(.new(.reminder)), model: model)
            } else {
                ReminderChooser(model: model)
            }
        } else if let loadError {
            ContentUnavailableView {
                Label(loadError, systemImage: "exclamationmark.triangle")
            } actions: {
                Button(String(localized: "Try Again", comment: "Retry button")) { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    private func load() async {
        loadError = nil
        let host: any NoteAttributesHost
        if let openNote {
            host = openNote
        } else {
            let remote = RemoteAttributesHost(noteId: noteId, appState: appState)
            do {
                try await remote.load()
            } catch {
                loadError = APIError.from(error).localizedDescription
                return
            }
            host = remote
        }
        let created = NoteAttributesModel(viewModel: host, appState: appState)
        let sources = created.reminderSources(isV0109: appState.serverIsV0109)
        startsWithNew = sources.isEmpty && created.canEdit
        if let attributeId, sources.contains(.label(attributeId: attributeId)),
           ReminderForm.opens(.label(attributeId: attributeId), model: created) {
            path = [.reminder(.label(attributeId: attributeId))]
        }
        model = created
    }
}

/// A note whose attributes are edited without it being open: read from the server, and its cached copy kept in step.
@Observable
@MainActor
final class RemoteAttributesHost: NoteAttributesHost {
    let noteId: String
    private(set) var note: NoteItem?
    private let appState: AppState

    init(noteId: String, appState: AppState) {
        self.noteId = noteId
        self.appState = appState
    }

    var needsProtectedSession: Bool { note?.isProtected == true && !appState.protectedSessionActive }

    func load() async throws {
        guard appState.isOnline, let client = appState.client else { throw APIError.networkUnavailable }
        note = NoteItem(from: try await client.getNote(noteId))
    }

    func applyServerNoteUpdate(_ response: NoteResponse, profileId: String) async {
        guard response.noteId == noteId else { return }
        note = NoteItem(from: response)
        let persistence = PersistenceManager.shared
        let policy = CacheExclusionPolicy()
        try? persistence.cacheNoteIfAllowed(from: response, serverProfileId: profileId, policy: policy)
        for attribute in response.attributes {
            try? persistence.cacheAttributeBatchIfAllowed(
                from: attribute, parentNoteIds: response.parentNoteIds, serverProfileId: profileId, policy: policy
            )
        }
        try? persistence.pruneCachedAttributes(
            noteId: response.noteId, keeping: Set(response.attributes.map(\.attributeId)), serverProfileId: profileId
        )
        try? persistence.commitBatch()
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": response.noteId])
    }
}
