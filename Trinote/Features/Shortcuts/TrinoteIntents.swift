import AppIntents
import Foundation

// Shortcuts actions (issue #36). The work lives in `JournalShortcut`, `CreateNoteShortcut` and `ExternalOpenInbox`;
// these types only describe the actions to the system. They run in the app's process: with Trinote not running, iOS
// starts it in the background without a window (`ShortcutSession` then restores the login itself).

// MARK: - Add to Today's Journal

struct AddToJournalIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Add to Today's Journal", comment: "Shortcuts action title")
    static let description = IntentDescription(
        LocalizedStringResource("Adds text to the end of today's journal note. Without a connection, the text is kept on this device and added when Trinote next connects.", comment: "Shortcuts action description: Add to Today's Journal")
    )
    static let openAppWhenRun = false

    @Parameter(
        title: LocalizedStringResource("Text", comment: "Shortcuts parameter: text to add or put in the note"),
        inputOptions: String.IntentInputOptions(multiline: true),
        requestValueDialog: IntentDialog(LocalizedStringResource("What would you like to add to today's journal?", comment: "Shortcuts: asks for the text to add to the journal"))
    )
    var text: String

    @Parameter(
        title: LocalizedStringResource("Add Time", comment: "Shortcuts parameter: start the journal text with the current time"),
        default: false
    )
    var addTime: Bool

    @Parameter(
        title: LocalizedStringResource("Workspace", comment: "Shortcuts parameter type: a Trilium workspace note"),
        description: LocalizedStringResource("Adds to this workspace's own journal, or the main journal when it has none.", comment: "Shortcuts parameter description: Add to Today's Journal's Workspace")
    )
    var workspace: WorkspaceEntity?

    @Parameter(
        title: LocalizedStringResource("When Protected", comment: "Shortcuts parameter: what happens when the note is protected and protected notes are locked"),
        description: LocalizedStringResource("For a protected note while protected notes are locked: Save Until Unlocked keeps the text on this device without asking and adds it the next time you unlock protected notes in Trinote. Unlock in Trinote offers to open Trinote and unlock them now.", comment: "Shortcuts parameter description: When Protected"),
        default: .saveUntilUnlocked
    )
    var whenProtected: ProtectedCaptureMode

    /// Shows the text continuing in the foreground (iOS 26 and later), for Unlock in Trinote.
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to today's journal") {
            \.$addTime
            \.$workspace
            \.$whenProtected
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let capture = try await JournalShortcut.add(text: text, addTime: addTime, workspaceNoteId: workspace?.id)
        switch capture.outcome {
        case .added(let noteTitle):
            return .result(
                value: noteTitle,
                dialog: IntentDialog(LocalizedStringResource("Added to today's journal.", comment: "Shortcuts: text was added to the journal note"))
            )
        case .savedOnDevice(.journalNoteProtected):
            if whenProtected == .unlockInTrinote {
                await handOverToUnlock(
                    entryId: capture.entryId,
                    dialog: IntentDialog(LocalizedStringResource("Today's journal note is protected. Continue in Trinote to unlock it and add the text.", comment: "Shortcuts: offer to open Trinote to unlock the protected journal note"))
                )
            }
            return .result(value: "", dialog: IntentDialog(Self.savedOnDeviceMessage(.journalNoteProtected)))
        case .savedOnDevice(let reason):
            return .result(value: "", dialog: IntentDialog(Self.savedOnDeviceMessage(reason)))
        }
    }

    static func savedOnDeviceMessage(_ reason: ShortcutError) -> LocalizedStringResource {
        switch reason {
        case .sessionExpired:
            LocalizedStringResource("Saved on this device. Sign in again in Trinote and it will be added to your journal.", comment: "Shortcuts: journal text kept on the device because the login expired")
        case .journalNoteProtected:
            LocalizedStringResource("Saved on this device. It will be added to your journal when you unlock protected notes in Trinote.", comment: "Shortcuts: journal text kept on the device because the journal is protected and locked")
        default:
            LocalizedStringResource("Saved on this device. It will be added to your journal when Trinote next connects to your server.", comment: "Shortcuts: journal text kept on the device because the server couldn't be reached")
        }
    }
}

// MARK: - Append to Note

struct AppendToNoteIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Append to Note", comment: "Shortcuts action title")
    static let description = IntentDescription(
        LocalizedStringResource("Adds text to the end of a text note. Without a connection, the text is kept on this device and added when Trinote next connects. A protected note is unlocked in Trinote.", comment: "Shortcuts action description: Append to Note")
    )
    static let openAppWhenRun = false

    @Parameter(
        title: LocalizedStringResource("Text", comment: "Shortcuts parameter: text to add or put in the note"),
        inputOptions: String.IntentInputOptions(multiline: true),
        requestValueDialog: IntentDialog(LocalizedStringResource("What would you like to add?", comment: "Shortcuts: asks for the text to append to the note"))
    )
    var text: String

    @Parameter(
        title: LocalizedStringResource("Note", comment: "Shortcuts parameter type: a Trilium note"),
        requestValueDialog: IntentDialog(LocalizedStringResource("Which note?", comment: "Shortcuts: asks for the note to append to"))
    )
    var note: NoteEntity

    @Parameter(
        title: LocalizedStringResource("Workspace", comment: "Shortcuts parameter type: a Trilium workspace note"),
        description: LocalizedStringResource("Lists only this workspace's notes when choosing the note.", comment: "Shortcuts parameter description: Append to Note's Workspace")
    )
    var workspace: WorkspaceEntity?

    @Parameter(
        title: LocalizedStringResource("Add Time", comment: "Shortcuts parameter: start the journal text with the current time"),
        default: false
    )
    var addTime: Bool

    @Parameter(
        title: LocalizedStringResource("When Protected", comment: "Shortcuts parameter: what happens when the note is protected and protected notes are locked"),
        description: LocalizedStringResource("For a protected note while protected notes are locked: Save Until Unlocked keeps the text on this device without asking and adds it the next time you unlock protected notes in Trinote. Unlock in Trinote offers to open Trinote and unlock them now.", comment: "Shortcuts parameter description: When Protected"),
        default: .saveUntilUnlocked
    )
    var whenProtected: ProtectedCaptureMode

    /// Shows the text continuing in the foreground (iOS 26 and later), for Unlock in Trinote.
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    static var parameterSummary: some ParameterSummary {
        Summary("Append \(\.$text) to \(\.$note)") {
            \.$workspace
            \.$addTime
            \.$whenProtected
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let title = note.title
        let capture = try await JournalShortcut.add(
            text: text,
            addTime: addTime,
            targetNoteId: note.id,
            targetTitle: title
        )
        switch capture.outcome {
        case .added(let noteTitle):
            return .result(
                value: noteTitle,
                dialog: IntentDialog(LocalizedStringResource("Added to “\(title)”.", comment: "Shortcuts: text was appended to the note; the argument is its title"))
            )
        case .savedOnDevice(.noteProtected):
            if whenProtected == .unlockInTrinote {
                await handOverToUnlock(
                    entryId: capture.entryId,
                    dialog: IntentDialog(LocalizedStringResource("“\(title)” is protected. Continue in Trinote to unlock it and add the text.", comment: "Shortcuts: offer to open Trinote to unlock the protected note; the argument is its title"))
                )
            }
            return .result(value: "", dialog: IntentDialog(Self.savedOnDeviceMessage(.noteProtected, title: title)))
        case .savedOnDevice(let reason):
            return .result(value: "", dialog: IntentDialog(Self.savedOnDeviceMessage(reason, title: title)))
        }
    }

    static func savedOnDeviceMessage(_ reason: ShortcutError, title: String) -> LocalizedStringResource {
        switch reason {
        case .sessionExpired:
            LocalizedStringResource("Saved on this device. Sign in again in Trinote and it will be added to “\(title)”.", comment: "Shortcuts: appended text kept on the device because the login expired; the argument is the note's title")
        case .noteProtected:
            LocalizedStringResource("Saved on this device. It will be added to “\(title)” when you unlock protected notes in Trinote.", comment: "Shortcuts: appended text kept on the device because the note is protected and locked; the argument is the note's title")
        default:
            LocalizedStringResource("Saved on this device. It will be added to “\(title)” when Trinote next connects to your server.", comment: "Shortcuts: appended text kept on the device because the server couldn't be reached; the argument is the note's title")
        }
    }
}

/// What Add to Today's Journal and Append to Note do with text for a protected note while protected notes are
/// locked. Either way the text is already saved on the device, and goes in at the next unlock in Trinote.
enum ProtectedCaptureMode: String, Sendable, CaseIterable, AppEnum {
    /// Keep it without asking; the action ends at once.
    case saveUntilUnlocked
    /// Offer to continue in Trinote, which asks for the document password in its own hidden field.
    case unlockInTrinote

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("When Protected", comment: "Shortcuts parameter: what happens when the note is protected and protected notes are locked")
    )
    static let caseDisplayRepresentations: [ProtectedCaptureMode: DisplayRepresentation] = [
        .saveUntilUnlocked: DisplayRepresentation(title: LocalizedStringResource("Save Until Unlocked", comment: "Shortcuts option: keep the text for a protected note on the device, without asking, until protected notes are unlocked")),
        .unlockInTrinote: DisplayRepresentation(title: LocalizedStringResource("Unlock in Trinote", comment: "Shortcuts option: offer to open Trinote to unlock protected notes and add the text now")),
    ]
}

/// A protected note while protected notes are locked, with Unlock in Trinote: the text is already saved on the
/// device; Shortcuts offers to continue in Trinote, which asks for the document password in its own (hidden) field,
/// adds the text and opens the note. The intent waits for the answer and always returns afterwards, so declining
/// ends the action (the text waits for the next unlock) rather than leaving it running.
extension ForegroundContinuableIntent {
    /// Whether Trinote came to the foreground to unlock.
    @MainActor
    @discardableResult
    func handOverToUnlock(entryId: UUID, dialog: IntentDialog) async -> Bool {
        if #available(iOS 26.0, *) {
            guard systemContext.currentMode.canContinueInForeground else { return false }
            do {
                try await continueInForeground(dialog, alwaysConfirm: true)
            } catch {
                return false
            }
            await Self.startCaptureUnlock(entryId: entryId)
            return true
        }
        do {
            try await requestToContinueInForeground(dialog) {
                await Self.startCaptureUnlock(entryId: entryId)
            }
            return true
        } catch {
            return false
        }
    }

    /// Asks the running app for the password prompt; on a cold launch the app picks the request up once it has
    /// started (`ExternalOpenInbox`).
    @MainActor
    private static func startCaptureUnlock(entryId: UUID) async {
        ExternalOpenInbox.post(.unlockForCapture(entryId))
        await AppState.current?.handleExternalOpenRequests()
    }
}

// MARK: - Create Note

extension CaptureDestination: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Destination", comment: "Shortcuts parameter type: where the new note goes")
    )
    static let caseDisplayRepresentations: [CaptureDestination: DisplayRepresentation] = [
        .inbox: DisplayRepresentation(title: LocalizedStringResource("Inbox", comment: "Inbox destination without a title")),
        .todaysJournal: DisplayRepresentation(title: LocalizedStringResource("Today's journal note", comment: "Inbox destination: the journal's day note")),
        .topLevel: DisplayRepresentation(title: LocalizedStringResource("Top of the tree", comment: "Inbox destination: the root note")),
    ]
}

struct CreateNoteIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Create Note", comment: "Shortcuts action title")
    static let description = IntentDescription(
        LocalizedStringResource("Creates a text note in your inbox, today's journal note, or at the top of the tree, and opens it in Trinote to edit.", comment: "Shortcuts action description: Create Note")
    )
    /// Opens Trinote on the new note in the editor; it runs there, so it also works offline.
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Title", comment: "Shortcuts parameter: the new note's title"))
    var noteTitle: String?

    @Parameter(
        title: LocalizedStringResource("Text", comment: "Shortcuts parameter: text to add or put in the note"),
        inputOptions: String.IntentInputOptions(multiline: true)
    )
    var text: String?

    @Parameter(
        title: LocalizedStringResource("Destination", comment: "Shortcuts parameter type: where the new note goes"),
        default: .inbox
    )
    var destination: CaptureDestination

    static var parameterSummary: some ParameterSummary {
        Summary("Create \(\.$noteTitle) in \(\.$destination)") {
            \.$text
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let title = try await CreateNoteShortcut.createAndOpen(title: noteTitle, text: text, destination: destination)
        return .result(value: title)
    }
}

// MARK: - Open Today's Journal

struct OpenTodaysJournalIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Open Today's Journal", comment: "Shortcuts action title")
    static let description = IntentDescription(
        LocalizedStringResource("Opens today's journal note in Trinote, making it when it doesn't exist yet.", comment: "Shortcuts action description: Open Today's Journal")
    )
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ExternalOpenInbox.post(.todaysJournal)
        // Already running: open it now. On a cold launch the app picks the request up once it has started.
        await AppState.current?.handleExternalOpenRequests()
        return .result()
    }
}

// MARK: - App Shortcuts (Spotlight, Siri, the Action Button)

struct TrinoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddToJournalIntent(),
            phrases: [
                "Add to my journal in \(.applicationName)",
                "Add to today's journal in \(.applicationName)",
                "Write in my \(.applicationName) journal",
            ],
            shortTitle: LocalizedStringResource("Add to Journal", comment: "App Shortcut short title: Add to Today's Journal"),
            systemImageName: "book.pages"
        )
        AppShortcut(
            intent: AppendToNoteIntent(),
            phrases: [
                "Append to a note in \(.applicationName)",
                "Add to a \(.applicationName) note",
            ],
            shortTitle: LocalizedStringResource("Append to Note", comment: "Shortcuts action title"),
            systemImageName: "text.append"
        )
        AppShortcut(
            intent: CreateNoteIntent(),
            phrases: [
                "Create a note in \(.applicationName)",
                "New \(.applicationName) note",
            ],
            shortTitle: LocalizedStringResource("Create Note", comment: "Shortcuts action title"),
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenNoteIntent(),
            phrases: [
                "Open a note in \(.applicationName)",
                "Show a \(.applicationName) note",
            ],
            shortTitle: LocalizedStringResource("Open Note", comment: "Shortcuts action title"),
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: OpenTodaysJournalIntent(),
            phrases: [
                "Open today's journal in \(.applicationName)",
                "Show my \(.applicationName) journal",
            ],
            shortTitle: LocalizedStringResource("Today's Journal", comment: "App Shortcut short title: Open Today's Journal"),
            systemImageName: "calendar"
        )
    }
}
