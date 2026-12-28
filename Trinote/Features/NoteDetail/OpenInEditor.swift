import Foundation
import Observation

/// Settings → Opening Notes → Open Notes in the Editor (off by default): notes open ready to edit instead of in the
/// reading view, which the book button in the editor's top bar shows. All Notes decides for every note, and a note's
/// own setting (Always Open in Editor in its ⋯ menu) goes before it.
enum OpenInEditor {
    static let enabledKey = "noteEditorOpenNotes"
    static let enabledDefault = false
    /// Only applies while the setting above is on.
    static let allNotesKey = "noteEditorOpenAllNotes"
    static let allNotesDefault = true

    /// The button in the editor's top bar and its item in the ⋯ menu.
    static var readingViewTitle: String {
        String(localized: "Reading View", comment: "Button in a note's editor: shows the note for reading, with its images, attachments and sub-notes")
    }
    static let readingViewSystemImage = "book"

    static var alwaysOpenTitle: String {
        String(localized: "Always Open in Editor", comment: "Note menu, with a checkmark: this note opens ready to edit instead of in the reading view")
    }

    /// What a note without a setting of its own does. One marked read-only in Trilium (`#readOnly`) and an icon pack,
    /// whose reading view shows the icons, open for reading even with All Notes on.
    static func noteDefault(allNotes: Bool, readsByDefault: Bool) -> Bool {
        allNotes && !readsByDefault
    }

    /// Whether the note opens in the editor. `choice` is its own setting, if it has one.
    static func opensInEditor(enabled: Bool, allNotes: Bool, choice: Bool?, readsByDefault: Bool) -> Bool {
        guard enabled else { return false }
        return choice ?? noteDefault(allNotes: allNotes, readsByDefault: readsByDefault)
    }

    static func readsByDefault(_ note: NoteItem) -> Bool {
        note.isIconPackNote || CollectionNoteModels.isTruthyLabel(
            (note.attributes + note.inheritedAttributes).first { $0.type == .label && $0.name == "readOnly" }?.value
        )
    }

    /// Whether the open editor stands in for the note's reading view, keeping the tab bar, the open-tabs bar and the
    /// swipe back. The drawing editors take the whole screen, and edge swipes move the drawing there.
    static func keepsNoteChrome(_ type: NoteType) -> Bool {
        switch type {
        case .text, .code, .markdown, .mermaid: true
        default: false
        }
    }
}

/// The notes with a setting of their own for Open Notes in the Editor, per server. Kept on this device only.
@Observable
@MainActor
final class OpenInEditorChoices {
    static let shared = OpenInEditorChoices()
    static let storageKey = "noteEditorOpenNotes.choices"

    /// Server profile id → note id → whether the note opens in the editor.
    private var byProfile: [String: [String: Bool]]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        byProfile = defaults.dictionary(forKey: Self.storageKey) as? [String: [String: Bool]] ?? [:]
    }

    func choices(profileId: String?) -> [String: Bool] {
        profileId.flatMap { byProfile[$0] } ?? [:]
    }

    /// The note's own setting; `nil` when it follows All Notes.
    func choice(noteId: String, profileId: String?) -> Bool? {
        profileId.flatMap { byProfile[$0]?[noteId] }
    }

    /// `nil` makes the note follow All Notes again.
    func setChoice(_ choice: Bool?, noteId: String, profileId: String) {
        guard self.choice(noteId: noteId, profileId: profileId) != choice else { return }
        byProfile[profileId, default: [:]][noteId] = choice
        if byProfile[profileId]?.isEmpty == true { byProfile[profileId] = nil }
        save()
    }

    /// A note made offline got its server id: its setting goes with it.
    func remapOfflineId(from: String, to: String, profileId: String) {
        guard let choice = choice(noteId: from, profileId: profileId) else { return }
        byProfile[profileId]?[from] = nil
        byProfile[profileId]?[to] = choice
        save()
    }

    /// The server was removed from the device.
    func forget(profileId: String) {
        guard byProfile.removeValue(forKey: profileId) != nil else { return }
        save()
    }

    private func save() {
        if byProfile.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(byProfile, forKey: Self.storageKey)
        }
    }
}
