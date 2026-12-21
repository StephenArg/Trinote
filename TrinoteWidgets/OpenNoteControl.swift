import AppIntents
import SwiftUI
import WidgetKit

// The Open Note control (issue #49): Control Center, the Lock Screen and the Action Button open a chosen note.

struct OpenNoteControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Open Note", comment: "Control configuration title")

    @Parameter(title: LocalizedStringResource("Note", comment: "Control parameter: the note to open"))
    var note: WidgetNoteEntity?

    init() {}
}

struct OpenNoteControlValue {
    let title: String
    let symbol: String
    let note: WidgetNoteEntity
}

struct OpenNoteControlProvider: AppIntentControlValueProvider {
    func previewValue(configuration: OpenNoteControlConfiguration) -> OpenNoteControlValue {
        value(for: configuration)
    }

    func currentValue(configuration: OpenNoteControlConfiguration) async throws -> OpenNoteControlValue {
        value(for: configuration)
    }

    private func value(for configuration: OpenNoteControlConfiguration) -> OpenNoteControlValue {
        guard let note = configuration.note else {
            // Not picked yet: the button only opens Trinote.
            let title = String(localized: "Open Note", comment: "Control title before a note is picked")
            return OpenNoteControlValue(
                title: title, symbol: "note.text",
                note: WidgetNoteEntity(profileId: "", noteId: "", title: title, location: nil, symbol: "note.text")
            )
        }
        // The note's title as the app last saw it.
        let title = NoteWidgetStore().readSnapshot(profileId: note.profileId, noteId: note.noteId)?.title ?? note.title
        return OpenNoteControlValue(title: title, symbol: note.symbol, note: note)
    }
}

struct OpenNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: NoteWidgetKinds.openNoteControl, provider: OpenNoteControlProvider()) { value in
            ControlWidgetButton(action: OpenNoteIntent(note: value.note)) {
                Label(value.title, systemImage: value.symbol)
            }
        }
        .displayName(LocalizedStringResource("Open Note", comment: "Control gallery: name of the Open Note control"))
        .description(LocalizedStringResource("Opens a note in Trinote.", comment: "Control gallery: description of the Open Note control"))
        .promptsForUserConfiguration()
    }
}
