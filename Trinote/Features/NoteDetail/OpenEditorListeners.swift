import SwiftUI

/// What the note screen listens for while an editor is open. A view of its own, so the screen's long modifier chain
/// doesn't grow (see `NoteDetailView.noteContentBase`).
struct OpenEditorListeners: View {
    let viewModel: NoteDetailViewModel
    /// The on-screen keyboard is up.
    @Binding var keyboardRaised: Bool
    /// Rename was chosen in the ⋯ menu while editing.
    @Binding var asksForTitle: Bool
    /// The device may have another version of the note than the open editor.
    let onOutsideChange: () -> Void
    /// Another server is about to be opened: the last moment to save an edit for this one.
    let onLeavingServer: () -> Void

    var body: some View {
        @Bindable var viewModel = viewModel
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: viewModel.isEditorContentUp) { _, isUp in
                if isUp { onOutsideChange() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinotePendingBodyUploadsChanged)) { _ in onOutsideChange() }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in onLeavingServer() }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                setKeyboardRaised(LandscapeTyping.softwareKeyboardRaised(after: note))
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                setKeyboardRaised(false)
            }
            .alert(String(localized: "Rename", comment: "Note overflow menu"), isPresented: $asksForTitle) {
                TextField(String(localized: "Title", comment: "Note title field"), text: $viewModel.editedTitle)
                Button(String(localized: "Cancel", comment: "Cancel title edit"), role: .cancel) {}
                Button(String(localized: "Save", comment: "Save title")) {
                    Task { await viewModel.renameNote() }
                }
            }
    }

    private func setKeyboardRaised(_ raised: Bool) {
        guard raised != keyboardRaised else { return }
        withAnimation(.easeInOut(duration: 0.25)) { keyboardRaised = raised }
        if !raised { onOutsideChange() }
    }
}
