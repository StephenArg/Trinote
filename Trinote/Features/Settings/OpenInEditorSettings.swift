import SwiftUI

/// Settings → Opening Notes: Open Notes in the Editor, whether that goes for all notes, and the notes with a setting of
/// their own (see `OpenInEditor`).
struct OpenInEditorSettingsSection: View {
    @Environment(AppState.self) private var appState
    @AppStorage(OpenInEditor.enabledKey) private var opensNotesInEditor = OpenInEditor.enabledDefault
    @AppStorage(OpenInEditor.allNotesKey) private var opensAllNotes = OpenInEditor.allNotesDefault

    var body: some View {
        Section {
            Toggle(
                String(localized: "Open Notes in the Editor", comment: "Settings toggle: notes open ready to edit instead of in the reading view"),
                isOn: $opensNotesInEditor
            )
            if opensNotesInEditor {
                Toggle(
                    String(localized: "All Notes", comment: "Settings toggle under Open Notes in the Editor: it goes for every note, not only for chosen ones"),
                    isOn: $opensAllNotes
                )
                NavigationLink {
                    OpenInEditorNotesView()
                        .environment(appState)
                } label: {
                    LabeledContent {
                        Text(OpenInEditorChoices.shared.choices(profileId: appState.activeProfile?.id).count, format: .number)
                    } label: {
                        Text(OpenInEditorNotesView.title)
                    }
                }
            }
        } header: {
            Text(String(localized: "Opening Notes", comment: "Settings section header: whether notes open in the editor or for reading"))
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text(String(
                    localized: "Open Notes in the Editor opens notes ready to edit. The book button at the top shows the reading view, with the note's images, attachments and sub-notes.",
                    comment: "Settings footer: Open Notes in the Editor"
                ))
                Text(String(
                    localized: "Autosave is automatically on for notes that open in the editor, even when the Autosave setting is off: your changes are saved when you leave the note or the app. With the Autosave setting on, they are also saved a few seconds after you stop typing.",
                    comment: "Settings footer: Open Notes in the Editor"
                ))
                if opensNotesInEditor {
                    Text(String(
                        localized: "All Notes goes for every note except those marked read-only in Trilium. When it's off, only the notes you choose open in the editor.",
                        comment: "Settings footer: All Notes (Open Notes in the Editor)"
                    ))
                    Text(String(
                        localized: "To choose for a single note, use Always Open in Editor in its ⋯ menu.",
                        comment: "Settings footer: a note's own setting for Open Notes in the Editor"
                    ))
                }
            }
        }
    }
}

/// The notes with a setting of their own for Open Notes in the Editor, on the server in use.
struct OpenInEditorNotesView: View {
    static var title: String {
        String(localized: "Individual Notes", comment: "Settings link and screen title: notes with their own setting for Open Notes in the Editor")
    }

    @Environment(AppState.self) private var appState

    private struct Row: Identifiable {
        let id: String
        let title: String
        let opensInEditor: Bool
    }

    private var rows: [Row] {
        guard let profileId = appState.activeProfile?.id else { return [] }
        return OpenInEditorChoices.shared.choices(profileId: profileId)
            .map { noteId, opens in
                let note = NoteDetailViewModel.cachedNoteItem(noteId: noteId, serverProfileId: profileId)
                let title = note?.uiTitle(forProtectedSessionActive: appState.protectedSessionActive) ?? ""
                return Row(id: noteId, title: title.isEmpty ? noteId : title, opensInEditor: opens)
            }
            .sorted { ($0.title.localizedLowercase, $0.id) < ($1.title.localizedLowercase, $1.id) }
    }

    var body: some View {
        let rows = rows
        List {
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        Toggle(row.title, isOn: Binding(
                            get: { row.opensInEditor },
                            set: { setChoice($0, for: row) }
                        ))
                    }
                    .onDelete { offsets in
                        for index in offsets { setChoice(nil, for: rows[index]) }
                    }
                } footer: {
                    Text(String(
                        localized: "Notes that are on open in the editor, the others open for reading. Swipe a note away to let it follow All Notes again.",
                        comment: "Settings footer: list of notes with their own setting for Open Notes in the Editor"
                    ))
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(
                        String(localized: "No Individual Notes", comment: "Settings: no note has its own setting for Open Notes in the Editor"),
                        systemImage: "square.and.pencil"
                    )
                } description: {
                    Text(String(
                        localized: "To choose for a single note, use Always Open in Editor in its ⋯ menu.",
                        comment: "Settings footer: a note's own setting for Open Notes in the Editor"
                    ))
                }
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func setChoice(_ choice: Bool?, for row: Row) {
        guard let profileId = appState.activeProfile?.id else { return }
        OpenInEditorChoices.shared.setChoice(choice, noteId: row.id, profileId: profileId)
    }
}
