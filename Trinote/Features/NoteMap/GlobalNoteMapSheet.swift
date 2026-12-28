import SwiftUI

/// The map of all notes, or of the hoisted note and what is under it, opened from the tree's ⋯ menu. It is Trilium's
/// own Note Map note, so what is chosen here (links or hierarchy) is what Trilium's launcher shows, and the other way
/// round.
struct GlobalNoteMapSheet: View {
    static let noteId = "_globalNoteMap"

    let onOpenNote: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: NoteDetailViewModel?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    NoteMapView(viewModel: viewModel, appState: appState) { noteId in
                        dismiss()
                        onOpenNote(noteId)
                    }
                } else if !appState.isOnline {
                    ContentUnavailableView(
                        String(localized: "You’re Offline", comment: "Title where a screen needs the server"),
                        systemImage: "wifi.slash",
                        description: Text(String(localized: "Connect to the server to see the note map.", comment: "Note map: offline"))
                    )
                } else if let failure {
                    ContentUnavailableView {
                        Label(String(localized: "Couldn’t Load the Map", comment: "Note map: the server gave an error"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button(String(localized: "Retry", comment: "Retry load")) { Task { await load() } }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(String(localized: "Note Map", comment: "Note menu item and screen title: a picture of the notes around a note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Dismiss")) { dismiss() }
                }
            }
        }
        .presentationSizing(.page)
        .task(id: appState.isOnline) {
            if viewModel == nil { await load() }
        }
    }

    private func load() async {
        guard appState.isOnline, let client = appState.client else { return }
        failure = nil
        do {
            let model = NoteDetailViewModel(noteId: Self.noteId, appState: appState)
            model.note = NoteItem(from: try await client.getNote(Self.noteId))
            viewModel = model
        } catch {
            guard !Task.isCancelled else { return }
            failure = APIError.from(error).localizedDescription
        }
    }
}
