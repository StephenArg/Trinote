import AppIntents
import Foundation

/// The note a Home Screen or Lock Screen widget shows.
struct NoteWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Note", comment: "Widget configuration title")
    static let description = IntentDescription(
        LocalizedStringResource("Shows a note from Trinote.", comment: "Widget configuration description")
    )

    @Parameter(title: LocalizedStringResource("Note", comment: "Widget parameter: the note to show"))
    var note: WidgetNoteEntity?

    init() {}

    init(note: WidgetNoteEntity?) {
        self.note = note
    }
}

/// Opens a chosen note in Trinote: a Shortcuts action (Siri, the Action Button, a Home Screen shortcut), and the
/// action of the Control Center control. It runs in the app, which `OpenNoteRouter` hands the note to.
struct OpenNoteIntent: OpenIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Open Note", comment: "Shortcuts action title")
    static let description = IntentDescription(
        LocalizedStringResource("Opens a note in Trinote.", comment: "Shortcuts action description: Open Note")
    )

    @Parameter(title: LocalizedStringResource("Note", comment: "Shortcuts parameter: the note to open"))
    var target: WidgetNoteEntity

    init() {}

    init(note: WidgetNoteEntity) {
        self.target = note
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await OpenNoteRouter.open(profileId: target.profileId, noteId: target.noteId, title: target.title)
        return .result()
    }
}

/// Where `OpenNoteIntent` delivers its note. The app sets `handler` as it starts; the widget extension, which
/// compiles the intent too, never runs it.
@MainActor
enum OpenNoteRouter {
    static var handler: ((_ profileId: String, _ noteId: String, _ title: String) async -> Void)?

    static func open(profileId: String, noteId: String, title: String) async {
        await handler?(profileId, noteId, title)
    }
}
