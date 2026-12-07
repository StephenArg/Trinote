import SwiftUI

/// Settings → Note Editor options for the note screen's floating buttons (issue #12).
enum NoteFloatingButtons {
    /// Previous/Next Note Buttons: ‹ and › beside the floating edit button. Off by default.
    static let siblingArrowsKey = "noteEditorSiblingArrows"
    /// Wrap Around (only with the arrows on): › on the last note opens the first, ‹ on the first opens the last.
    /// On by default; off greys the arrow out at either end.
    static let siblingArrowsWrapKey = "noteEditorSiblingArrowsWrap"
    /// Keep Floating Buttons Visible: the edit, arrow and save buttons don't hide while scrolling or typing.
    /// Off by default.
    static let alwaysVisibleKey = "noteEditorFloatingButtonsAlwaysVisible"

    static let siblingArrowsDefault = false
    static let siblingArrowsWrapDefault = true
    static let alwaysVisibleDefault = false
}

/// The round floating button of the note screen: a 48-point circle of thin material with a soft shadow, the look
/// of the edit and save buttons.
struct FloatingCircleButtonLabel<Icon: View>: View {
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        icon()
            .frame(width: 24, height: 24)
            .foregroundStyle(.primary)
            .padding(12)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }
}

/// ‹ and › for the previous and next note in the folder, drawn like the edit button beside them. A nil action
/// shows its arrow greyed out (an end of the folder with Wrap Around off).
struct SiblingNoteArrowButtons: View {
    let previous: (() -> Void)?
    let next: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            arrow(systemImage: "chevron.left", action: previous, label: String(
                localized: "Previous Note",
                comment: "VoiceOver: floating button opening the previous note in the same folder"
            ))
            arrow(systemImage: "chevron.right", action: next, label: String(
                localized: "Next Note",
                comment: "VoiceOver: floating button opening the next note in the same folder"
            ))
        }
    }

    private func arrow(systemImage: String, action: (() -> Void)?, label: String) -> some View {
        Button {
            action?()
        } label: {
            FloatingCircleButtonLabel {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
            }
            .opacity(action == nil ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityLabel(label)
    }
}

/// The notes of one folder in tree order, for stepping between them (issue #12).
enum SiblingNoteOrder {
    /// The notes before and after `noteId` in `orderedIds`. With `wraps`, the ends join up; without, an end has no
    /// neighbour on that side. Nothing when the note isn't there or is the only one.
    static func neighbours(of noteId: String, in orderedIds: [String], wraps: Bool) -> (previous: String?, next: String?) {
        guard orderedIds.count > 1, let index = orderedIds.firstIndex(of: noteId) else { return (nil, nil) }
        let last = orderedIds.count - 1
        let previous: String? = index > 0 ? orderedIds[index - 1] : (wraps ? orderedIds[last] : nil)
        let next: String? = index < last ? orderedIds[index + 1] : (wraps ? orderedIds[0] : nil)
        return (previous, next)
    }

    /// The children of `parentNoteId` in tree order (`notePosition`), without Trilium's hidden system notes or notes
    /// deleted on the server that the cache still lists. From the cache; from the server when the cache has none.
    @MainActor
    static func load(parentNoteId: String, appState: AppState) async -> [String] {
        guard let profileId = appState.activeProfile?.id else { return [] }
        let hidden = TriliumSharing.hiddenSystemChildNoteIds
        let ghosts = GhostNoteTracker.shared.all(serverProfileId: profileId)
        let cached = ((try? PersistenceManager.shared.fetchChildNoteIdsOrderedFromBranches(
            parentNoteId: parentNoteId,
            serverProfileId: profileId
        )) ?? []).filter { !hidden.contains($0) && !ghosts.contains($0) }
        guard cached.isEmpty, let client = appState.client, appState.isOnline,
              !parentNoteId.isOfflineLocalNoteId
        else { return cached }
        guard let (_, branches) = try? await client.getNoteWithBranches(parentNoteId) else { return cached }
        var seen = Set<String>()
        return branches
            .filter { $0.parentNoteId == parentNoteId }
            .sorted { $0.notePosition < $1.notePosition }
            .map(\.noteId)
            .filter { !hidden.contains($0) && !ghosts.contains($0) && seen.insert($0).inserted }
    }
}
