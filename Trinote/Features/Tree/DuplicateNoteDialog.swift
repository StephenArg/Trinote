import SwiftUI

/// A pending "Duplicate Note" for a note with sub-notes: the dialog asks whether the copy takes them along.
struct DuplicateNoteRequest: Identifiable {
    let id = UUID()
    let noteTitle: String
    let perform: @MainActor (_ withChildren: Bool) -> Void

    /// Whether Duplicate Note asks first: only for a note with sub-notes, on a server that can copy without them
    /// (Trilium v0.107+). Otherwise there's nothing to choose and the note is duplicated at once, with its sub-notes.
    static func asksAboutSubNotes(_ note: NoteItem, serverAppInfo: AppInfoResponse?) -> Bool {
        !note.childNoteIds.isEmpty && TriliumServerCompatibility.supportsDuplicateWithoutChildren(serverAppInfo)
    }

    /// Sets the request with sliding turned off, so the cover holding the dialog appears in place and the dialog
    /// fades in on its own.
    @MainActor
    static func present(_ apply: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, apply)
    }
}

extension View {
    /// Centered Duplicate Note dialog over the whole window (tab bar and iPad columns included).
    func duplicateNoteDialog(_ request: Binding<DuplicateNoteRequest?>) -> some View {
        modifier(DuplicateNoteDialogPresenter(request: request))
    }
}

private struct DuplicateNoteDialogPresenter: ViewModifier {
    @Binding var request: DuplicateNoteRequest?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $request) { pending in
            DuplicateNoteDialog(
                noteTitle: pending.noteTitle,
                onDuplicate: { withChildren in
                    DuplicateNoteRequest.present { request = nil }
                    pending.perform(withChildren)
                },
                onCancel: {
                    DuplicateNoteRequest.present { request = nil }
                }
            )
            .presentationBackground(.clear)
        }
    }
}

/// Centered card with an Include Sub-notes switch (off by default) and Cancel / Duplicate.
struct DuplicateNoteDialog: View {
    let noteTitle: String
    let onDuplicate: (_ withChildren: Bool) -> Void
    let onCancel: () -> Void

    @State private var includeSubNotes = false
    @State private var shown = false
    @State private var closing = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { close(onCancel) }

            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text(String(localized: "Duplicate Note", comment: "Duplicate note dialog title"))
                        .font(.headline)
                    Text(noteTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)

                Divider()

                Toggle(isOn: $includeSubNotes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Include Sub-notes", comment: "Duplicate note dialog: copy the note's sub-notes too"))
                            .font(.body)
                        Text(
                            includeSubNotes
                                ? String(localized: "All sub-notes are copied too.", comment: "Duplicate note dialog: switch on")
                                : String(localized: "Only this note is copied.", comment: "Duplicate note dialog: switch off")
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

                Divider()

                HStack(spacing: 0) {
                    Button { close(onCancel) } label: {
                        Text(String(localized: "Cancel", comment: "Duplicate note dialog"))
                            .font(.body)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider()
                        .frame(height: 48)

                    Button {
                        let withChildren = includeSubNotes
                        close { onDuplicate(withChildren) }
                    } label: {
                        Text(String(localized: "Duplicate", comment: "Duplicate note dialog: confirm"))
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .frame(maxWidth: 320)
            .padding(.horizontal, 40)
            .scaleEffect(shown ? 1 : 1.06)
        }
        .opacity(shown ? 1 : 0)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
        }
    }

    /// Fades out, then runs `then` (which takes the cover away). A second tap while fading does nothing.
    private func close(_ then: @escaping () -> Void) {
        guard !closing else { return }
        closing = true
        withAnimation(.easeIn(duration: 0.15)) {
            shown = false
        } completion: {
            then()
        }
    }
}
