import Foundation

/// When the widgets' copies are written (issue #49): a few seconds after the notes change, once for many changes.
extension AppState {
    func observeNotesForWidgets() {
        guard noteWidgetObservers.isEmpty else { return }
        for name in [Notification.Name.trinoteTreeShouldRefresh, .trinotePendingBodyUploadsChanged] {
            noteWidgetObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isInBackground else { return }
                    NoteWidgetPublisher.shared.schedule(appState: self)
                }
            })
        }
        NoteWidgetPublisher.shared.schedule(appState: self)
    }
}
