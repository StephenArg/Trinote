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

    /// On the Lock Screen: the system's frosted panel behind the note, so its text reads on any wallpaper. The Lock
    /// Screen draws widgets in its own see-through style; this panel is as solid as iOS lets one be.
    @Parameter(
        title: LocalizedStringResource("Lock Screen Background", comment: "Widget parameter: a panel behind the note on the Lock Screen"),
        default: true
    )
    var lockScreenBackground: Bool

    init() {}

    init(note: WidgetNoteEntity?, lockScreenBackground: Bool = true) {
        self.note = note
        self.lockScreenBackground = lockScreenBackground
    }
}

/// Ticks or unticks a to-do item of the note a widget shows. A Live Activity intent only so that iOS runs it in the
/// app, which can write the note (the widget extension can't), even when Trinote isn't running; it has nothing to do
/// with Live Activities. Should it run in the extension all the same, the tick waits in the App Group for the app.
///
/// The state to set travels in the intent itself (`isChecked`): not a `SetValueIntent`, because iOS 27.2 handed a
/// widget toggle's intent `value` = false when an unticked box was tapped, so a tick became an untick of an unticked
/// item, changed nothing, and the widget sprang back.
struct ToggleNoteWidgetTodoIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Tick To-do Item", comment: "Widget action title: tick or untick a to-do item")
    static let isDiscoverable = false
    /// A note isn't changed from a locked iPhone.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: LocalizedStringResource("Server", comment: "Widget action parameter: the note's server"))
    var profileId: String

    @Parameter(title: LocalizedStringResource("Note", comment: "Widget parameter: the note to show"))
    var noteId: String

    @Parameter(title: LocalizedStringResource("Item", comment: "Widget action parameter: which to-do item"))
    var todoIndex: Int

    @Parameter(title: LocalizedStringResource("Text", comment: "Widget action parameter: the to-do item's text"))
    var text: String

    /// The state the tap sets: ticked (true) or unticked, the opposite of what the row showed.
    @Parameter(title: LocalizedStringResource("Ticked", comment: "Widget action parameter: whether the to-do item is ticked"))
    var isChecked: Bool

    init() {}

    init(profileId: String, noteId: String, todoIndex: Int, text: String, isChecked: Bool) {
        self.profileId = profileId
        self.noteId = noteId
        self.todoIndex = todoIndex
        self.text = text
        self.isChecked = isChecked
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let toggle = NoteWidgetTodoToggle(profileId: profileId, noteId: noteId, todoIndex: todoIndex, text: text, isChecked: isChecked)
        if let handler = NoteWidgetTodoRouter.handler {
            await handler(toggle)
        } else {
            NoteWidgetStore().addPendingToggle(toggle)
        }
        return .result()
    }
}

/// Where `ToggleNoteWidgetTodoIntent` hands its tick in the app, which sets `handler` as it starts.
@MainActor
enum NoteWidgetTodoRouter {
    static var handler: ((NoteWidgetTodoToggle) async -> Void)?
}

/// Scrolls the note a widget shows by a page: widgets can't scroll by touch, so arrows move the lines shown.
struct ScrollNoteWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Scroll Note", comment: "Widget action title: show the note's next or previous lines")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Note", comment: "Widget parameter: the note to show"))
    var key: String

    @Parameter(title: LocalizedStringResource("Lines", comment: "Widget action parameter: how many lines to scroll"))
    var delta: Int

    @Parameter(title: LocalizedStringResource("Lines", comment: "Widget action parameter: how many lines to scroll"))
    var limit: Int

    init() {}

    init(key: String, delta: Int, limit: Int) {
        self.key = key
        self.delta = delta
        self.limit = limit
    }

    func perform() async throws -> some IntentResult {
        NoteWidgetStore().scroll(key: key, by: delta, limit: limit)
        return .result()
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
