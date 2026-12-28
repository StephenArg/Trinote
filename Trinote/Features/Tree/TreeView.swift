import SwiftUI
import UIKit

private struct SubTreeTarget: Hashable {
    let noteId: String
    let title: String
}

/// Settings → Tree View → Display Density, as in Trilium's tree settings. Relaxed (the default) is the tree as it
/// always was: separator lines and roomy rows. Dense drops the lines and most of the space above and below each title.
enum TreeDisplayDensity: String, CaseIterable, Identifiable {
    case relaxed
    case dense

    static let storageKey = "treeDisplayDensity"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relaxed: String(localized: "Relaxed", comment: "Settings: tree display density with roomy rows and separator lines")
        case .dense: String(localized: "Dense", comment: "Settings: tree display density with tight rows and no separator lines")
        }
    }

    /// Space above and below a row's content.
    var rowVerticalInset: CGFloat { self == .dense ? 2 : 8 }
    /// Height of a row's chevron and + buttons, which set the row's height.
    var rowButtonHeight: CGFloat { self == .dense ? 28 : 32 }
    /// The List's minimum row height (its default is 44, taller than a dense row).
    var minimumRowHeight: CGFloat { self == .dense ? 28 : 44 }
    var showsSeparators: Bool { self == .relaxed }
}

private struct NoteEditTarget: Hashable {
    let noteId: String
    let title: String
    var attachmentIdToInsert: String? = nil
    var attachmentTitleToInsert: String? = nil
}

/// A Protect/Unprotect Subtree waiting for confirmation (and the document password while protected notes are locked).
private struct TreeSubtreeProtectionRequest: Equatable {
    let noteId: String
    let protect: Bool
}

/// What the tree is built for: the server and the note whose children it lists.
private struct TreeRootKey: Equatable {
    let profileId: String?
    let rootNoteId: String
}

private struct CreateNoteSheetContext: Identifiable {
    let id = UUID()
    let parentNote: NoteItem
    let viewModel: TreeViewModel
}

private struct TreeShareSheetPayload: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareLocallySheetContext: Identifiable {
    var id: String { note.noteId }
    let note: NoteItem
}

private struct CopyToInstanceSheetContext: Identifiable {
    var id: String { note.noteId }
    let note: NoteItem
}

private struct RemindersSheetContext: Identifiable {
    var id: String { noteId }
    let noteId: String
    let title: String
}

private struct MoveNoteSheetContext: Identifiable {
    let id = UUID()
    let sourceBranchId: String
    let sourceNoteId: String
    let sourceTitle: String
    let oldParentNoteId: String
}

private struct MoveNoteConfirmPayload {
    let sourceBranchId: String
    let sourceNoteId: String
    let sourceTitle: String
    let oldParentNoteId: String
    let targetParentNoteId: String
    let targetTitle: String
    let targetParentBranchId: String
}

/// Shown over the bulk delete sheet while the selection is deleted.
private struct NoteDeletionProgressView: View {
    let progress: TreeViewModel.DeletionProgress?

    var body: some View {
        VStack(spacing: 12) {
            if let progress, let total = progress.total, total > 1 {
                ProgressView(value: Double(min(progress.completed, total)), total: Double(total))
                    .frame(maxWidth: 240)
                Text(
                    String(
                        format: String(localized: "Deleting %1$d of %2$d notes…", comment: "Tree bulk delete progress"),
                        min(progress.completed, total),
                        total
                    )
                )
            } else {
                ProgressView()
                Text(String(localized: "Deleting notes…", comment: "Tree bulk delete progress before the count is known"))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding()
    }
}

struct TreeView: View {
    let parentNoteId: String
    let parentTitle: String
    /// When set, tapping a note row selects it: parent for duplicate/move, or any note in the note / open-tab pickers. `(parentNoteId, displayTitle, parentBranchId)`.
    var onPickParent: ((String, String, String) -> Void)?
    /// Replaces the root **+** button in parent-picker mode (e.g. local transfer “Add as root note”).
    var rootPlacementButtonTitle: String?
    /// When `false`, hides sync / overflow toolbar items (embedded note pickers).
    var showsNavigationToolbar: Bool = true
    /// When `false`, hides the large “Notes” header row at the tree root (embedded note pickers).
    var showsRootNotebookHeader: Bool = true
    /// When `false`, hides the open-note tab bar inset (embedded note pickers).
    var showsNoteTabsBarInset: Bool = true
    /// Picker trees while a note is hoisted: on when the picker shows All Notes. A sheet passes it to follow the
    /// choice (to hide its own top-level button); otherwise the tree keeps it.
    var pickerShowsAllNotesBinding: Binding<Bool>?

    init(
        parentNoteId: String = "root",
        parentTitle: String = String(localized: "Notes", comment: "Notes tree title"),
        onPickParent: ((String, String, String) -> Void)? = nil,
        rootPlacementButtonTitle: String? = nil,
        showsNavigationToolbar: Bool = true,
        showsRootNotebookHeader: Bool = true,
        showsNoteTabsBarInset: Bool = true,
        pickerShowsAllNotes: Binding<Bool>? = nil
    ) {
        self.parentNoteId = parentNoteId
        self.parentTitle = parentTitle
        self.onPickParent = onPickParent
        self.rootPlacementButtonTitle = rootPlacementButtonTitle
        self.showsNavigationToolbar = showsNavigationToolbar
        self.showsRootNotebookHeader = showsRootNotebookHeader
        self.showsNoteTabsBarInset = showsNoteTabsBarInset
        self.pickerShowsAllNotesBinding = pickerShowsAllNotes
    }

    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    /// Set in the iPad split layout: notes open in the note pane instead of being pushed here.
    @Environment(\.noteWorkspace) private var noteWorkspace
    @State private var viewModel: TreeViewModel?
    /// Picker trees: All Notes chosen while a note is hoisted, when no sheet owns the choice.
    @State private var localPickerShowsAllNotes = false
    /// `#workspace` notes for the ⋯ menu's Workspaces submenu (Notes tree only).
    @State private var workspaces: [NoteReference] = []
    /// Long-press Protect/Unprotect Subtree: the confirmation, its password field, and the change while it runs.
    @State private var pendingTreeSubtreeProtection: TreeSubtreeProtectionRequest?
    @State private var treeSubtreeProtectionPassword = ""
    @State private var treeSubtreeProtectionInProgress: Bool?
    /// Pull-to-refresh / toolbar refresh in progress; it reloads the tree after its sync, so a finished sync needn't.
    @State private var isRefreshingWithSync = false
    @State private var navigateToNote: NoteItem?
    /// ⋯ → Scan Document: the scanner is up (then the place picker, the name prompt and the new PDF note).
    @State private var showsDocumentScanner = false
    /// The folder of the row that opened `navigateToNote`, for the note's Previous/Next Note Buttons.
    @State private var navigateToNoteParentId: String?
    @State private var drillDownTarget: SubTreeTarget?
    @State private var createSheetContext: CreateNoteSheetContext?
    @State private var navigateToNoteForEdit: NoteEditTarget?
    @State private var noteToDelete: (note: NoteItem, vm: TreeViewModel)?
    @State private var eraseNotesOnDelete = false
    /// A delete waiting for protected notes to be unlocked (issue #44).
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?
    @State private var favoriteNoteIds: Set<String> = []
    @State private var showSharedNotesManagement = false
    @State private var showSwitchUserSheet = false
    /// The AI Chats screen (iPhone; the iPad rail has its own section).
    @State private var showAIChats = false
    /// Trilium's notification list (iPhone; the iPad rail has its own bell).
    @State private var showNotifications = false
    /// Settings pushed from the … menu (iPhone; the iPad split layout opens its sheet instead).
    @State private var showSettings = false
    /// A tab location pushed from the … menu's Go to submenu (iPhone), whether or not it is in the bar.
    @State private var goToTab: MainTab?
    @AppStorage(MainTabPreferences.shownTabsKey) private var mainTabsRaw: String = ""
    @AppStorage(MainTabPreferences.customIconsKey) private var mainTabIconsRaw: String = ""
    @State private var treeShareSheetPayload: TreeShareSheetPayload?
    @State private var shareLocallySheetContext: ShareLocallySheetContext?
    @State private var copyToInstanceSheetContext: CopyToInstanceSheetContext?
    @State private var duplicateNoteRequest: DuplicateNoteRequest?
    @State private var treeSharingError: String?
    @State private var moveNoteSheetContext: MoveNoteSheetContext?
    @State private var remindersSheetContext: RemindersSheetContext?
    @State private var exportRequest: NoteExportRequest?
    @State private var importRequest: NoteImportRequest?
    /// What the Import sheet made, opened once the sheet is gone.
    @State private var importedNote: NoteItem?
    /// Export… and Import into Note… in the long-press menu (Settings → Import and Export).
    @AppStorage(ImportExportMenus.enabledKey) private var showsImportExport = ImportExportMenus.enabledDefault
    @State private var showsGlobalNoteMap = false
    /// The note tapped in the global note map, opened once the map is gone.
    @State private var globalNoteMapPick: String?
    @State private var moveNoteConfirmPayload: MoveNoteConfirmPayload?
    @State private var moveNoteError: String?
    /// Opens a note by id and title: tab bar taps, and today's journal note.
    @State private var tabsBarNav: NoteNavItem?
    /// A note asked for from outside the tree's own rows (a widget, a control, a Shortcut, a shared import), on its
    /// way: see `presentFromOutside`.
    @State private var outsideOpenTask: Task<Void, Never>?
    @State private var isOpeningTodaysJournalNote = false
    @State private var todaysJournalNoteError: String?
    /// Mirrors `LastActiveOpenTabStore` for the active profile so the tab bar updates when the store changes.
    @State private var lastActiveOpenTabIdForBar: String = ""
    /// Branch id to scroll into view after revealing a note’s ancestors.
    @State private var pendingScrollBranchId: String?
    /// Note id of the current note (or deepest visible ancestor) to lightly highlight in the list.
    @State private var highlightedNoteId: String?

    @State private var isSelectMode = false
    @State private var selectedIds: Set<String> = []
    @State private var showBulkDeleteConfirm = false
    @State private var eraseNotesOnBulkDelete = false
    @State private var isBulkDeleting = false
    @State private var bulkDeleteError: String?

    /// Settings → Tree View → Show Collapse All Button (on by default).
    static let showCollapseAllButtonKey = "treeShowCollapseAllButton"
    @AppStorage(TreeView.showCollapseAllButtonKey) private var showCollapseAllButton = true
    /// Settings → Tree View → Show Workspace Button (on by default): a workspace switcher beside Collapse All, shown
    /// when the server has `#workspace` notes.
    static let showWorkspaceButtonKey = "treeShowWorkspaceButton"
    @AppStorage(TreeView.showWorkspaceButtonKey) private var showWorkspaceButton = true
    /// Settings → Tree View → Show + on Note Rows (on by default): a child-note button instead of the row chevron.
    static let showRowAddButtonKey = "treeShowRowAddButton"
    @AppStorage(TreeView.showRowAddButtonKey) private var showRowAddButton = true
    @AppStorage("showNoteTabsBar") private var showNoteTabsBarCompact: Bool = false
    /// The iPad split layout has its own setting, on by default: Trilium desktop always shows tabs.
    @AppStorage("showNoteTabsBarPad") private var showNoteTabsBarPad: Bool = true
    /// Open-note tabs setting for the layout on screen.
    private var showNoteTabsBar: Bool {
        get { noteWorkspace != nil ? showNoteTabsBarPad : showNoteTabsBarCompact }
        nonmutating set {
            if noteWorkspace != nil { showNoteTabsBarPad = newValue } else { showNoteTabsBarCompact = newValue }
        }
    }
    @AppStorage("highlightCurrentNoteInTree") private var highlightCurrentNoteInTree: Bool = true
    @AppStorage(TreeDisplayDensity.storageKey) private var displayDensity: TreeDisplayDensity = .relaxed
    @AppStorage("useCustomTreeColors") private var useCustomTreeColors: Bool = false
    @AppStorage("useTriliumNoteColors") private var useTriliumNoteColors: Bool = true
    @AppStorage("treeLightTextColor") private var treeLightTextColor: String = "#1c1c1e"
    @AppStorage("treeDarkTextColor") private var treeDarkTextColor: String = "#e5e5e7"
    @AppStorage("treeLightBgColor") private var treeLightBgColor: String = "#ffffff"
    @AppStorage("treeDarkBgColor") private var treeDarkBgColor: String = "#1c1c1e"
    @AppStorage("treeLightSelectedNoteColor") private var treeLightSelectedNoteColor: String = "#E0EFFF"
    @AppStorage("treeDarkSelectedNoteColor") private var treeDarkSelectedNoteColor: String = "#192739"
    @AppStorage(CalendarJournalSettings.hideChildNotesInTree) private var hideCalendarChildNotesInTree = false

    private var treeTextColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark ? Color(hex: treeDarkTextColor) : Color(hex: treeLightTextColor)
    }

    private var treeBgColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark ? Color(hex: treeDarkBgColor) : Color(hex: treeLightBgColor)
    }

    /// Custom highlight fill when Custom Tree Colors is on; otherwise `nil` (accent wash is used).
    private var treeSelectedNoteColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark
            ? Color(hex: treeDarkSelectedNoteColor)
            : Color(hex: treeLightSelectedNoteColor)
    }

    /// Trilium `#color` label wins when enabled and recognized; else custom tree text color (if on); else `.primary`.
    private func resolvedTreeTitleColor(for note: NoteItem) -> Color {
        if useTriliumNoteColors, let c = TriliumNoteColorMapper.swiftUIColor(for: note.colorLabelValue) {
            return c
        }
        return treeTextColor ?? .primary
    }

    /// Fills space behind the tree list (scroll content is hidden); must not be `.clear` or the nav host shows white.
    private var treeChromeBackground: Color {
        treeBgColor ?? Color(.systemGroupedBackground)
    }

    /// Keep refresh disabled only while sync is actively running, except allow retry after failures.
    private var canTriggerRefresh: Bool {
        let sync = appState.syncManager
        if sync.syncError != nil { return true }
        if appState.connectionError != nil { return true }
        return !sync.isSyncing
    }

    private var pickerShowsAllNotes: Bool {
        pickerShowsAllNotesBinding?.wrappedValue ?? localPickerShowsAllNotes
    }

    private func setPickerShowsAllNotes(_ value: Bool) {
        if let pickerShowsAllNotesBinding {
            pickerShowsAllNotesBinding.wrappedValue = value
        } else {
            localPickerShowsAllNotes = value
        }
    }

    /// Trees that start at the root (the Notes tree and pickers) start at the hoisted note instead. Drill-down pages
    /// keep their own note, and a picker switched to All Notes shows everything.
    private var hoistedRootNoteId: String? {
        guard parentNoteId == TriliumTreeConstants.rootNoteId, let hoisted = appState.hoistedNoteId else { return nil }
        if onPickParent != nil, pickerShowsAllNotes { return nil }
        return hoisted
    }

    /// The note whose children this tree lists (the hoisted note is drawn above them as the top row).
    private var treeRootNoteId: String { hoistedRootNoteId ?? parentNoteId }

    /// Rebuilds the view model when either changes, once even when a server switch changes both.
    private var treeRootKey: TreeRootKey {
        TreeRootKey(profileId: appState.activeProfile?.id, rootNoteId: treeRootNoteId)
    }

    /// The hoisted note's top row id, for scrolling to it.
    static let hoistedTopRowId = "trinote.hoistedTopRow"

    /// Only the main Notes tab tree hosts local-transfer alerts/sheets (not picker-embedded trees).
    private var isLocalTransferUIHost: Bool {
        onPickParent == nil && parentNoteId == TriliumTreeConstants.rootNoteId
    }

    var body: some View {
        treeViewWithSharedSheetsAndAlerts
            .sheet(item: $moveNoteSheetContext, content: moveNoteParentPickerSheet)
            .alert(
                String(localized: "Move Note", comment: "Move confirmation title"),
                isPresented: moveNoteConfirmBinding,
                actions: moveNoteConfirmActions,
                message: moveNoteConfirmMessage
            )
            .alert(
                "Error",
                isPresented: moveNoteErrorBinding,
                actions: moveNoteErrorActions,
                message: moveNoteErrorMessage
            )
    }

    /// Split from `body` so Swift can type-check the tree without timing out on one huge expression.
    private var treeViewWithSharedSheetsAndAlerts: some View {
        Group {
            if isLocalTransferUIHost {
                treeViewCommonSheetsAndAlerts
                    .alert(
                        String(localized: "Incoming note", comment: "Local transfer offer alert title"),
                        isPresented: localTransferOfferAlertBinding,
                        actions: localTransferOfferAlertActions,
                        message: localTransferOfferAlertMessage
                    )
                    .sheet(isPresented: localTransferParentPickerBinding) {
                        localTransferParentPickerSheet
                    }
                    .onChange(of: appState.shareImport.pendingOpenNote) { _, pending in
                        guard let pending else { return }
                        if pending.startInEditMode {
                            openSharedImportNote(
                                noteId: pending.noteId,
                                title: pending.title,
                                attachmentIdToInsert: pending.attachmentIdToInsert,
                                attachmentTitleToInsert: pending.attachmentTitleToInsert
                            )
                        } else {
                            // An image or file note has nothing to edit: it opens to read, as a tapped note does.
                            viewModel?.reloadFromCache()
                            openExternalNote(NoteNavItem(noteId: pending.noteId, title: pending.title))
                        }
                        appState.shareImport.consumePendingOpenNote()
                    }
                    // `initial`: also when the tree first appears, after a cold launch set the request.
                    .onChange(of: appState.pendingExternalOpen, initial: true) { _, request in
                        guard let request else { return }
                        appState.consumePendingExternalOpen()
                        switch request {
                        case .note(let note):
                            openExternalNote(note)
                        case .edit(let note):
                            // A note Create Note just made: opened in the editor, as a shared import is.
                            openSharedImportNote(noteId: note.noteId, title: note.title)
                        case .search(let query):
                            appState.pendingSearchQuery = query
                            if goToTab != .search { presentFromOutside { goToTab = .search } }
                        case .failed(let message):
                            todaysJournalNoteError = message
                        }
                    }
            } else {
                treeViewCommonSheetsAndAlerts
            }
        }
    }

    // The tree screen is built in type-erased layers (this one and `treeViewChromeAndDestinations`), as the note screen
    // is (see `NoteDetailView.noteContentBase`): as one chain of about 40 modifiers, the runtime instantiates the
    // whole nested view type in one go and Debug builds copy the whole view value through every generic initializer,
    // both on the iPhone's 1 MB main-thread stack. Add new modifiers to the layer they belong to.
    private var treeViewCommonSheetsAndAlerts: AnyView {
        AnyView(treeViewSubtreeProtectionLayer)
    }

    /// Protect/Unprotect Subtree from the long-press menu: its confirmation and the cover while the server works. Its
    /// own layer over the type-erased alerts, so the chain above doesn't grow.
    private var treeViewSubtreeProtectionLayer: some View {
        AnyView(treeViewCommonSheetsAndAlertsContent)
            .sheet(item: $remindersSheetContext) { NoteRemindersSheet(noteId: $0.noteId, title: $0.title) }
            .sheet(item: $exportRequest) { NoteExportSheet(request: $0) }
            .sheet(item: $importRequest, onDismiss: {
                guard let note = importedNote else { return }
                importedNote = nil
                openNoteDetail(note)
            }) { NoteImportSheet(request: $0) { importedNote = $0 } }
            .sheet(isPresented: $showsGlobalNoteMap, onDismiss: {
                guard let noteId = globalNoteMapPick else { return }
                globalNoteMapPick = nil
                openExternalNote(NoteNavItem(noteId: noteId, title: ""))
            }) {
                GlobalNoteMapSheet { globalNoteMapPick = $0 }
                    .environment(appState)
            }
            .alert(
                SubtreeProtection.confirmationTitle(protect: pendingTreeSubtreeProtection?.protect ?? true),
                isPresented: Binding(
                    get: { pendingTreeSubtreeProtection != nil },
                    set: { if !$0 { pendingTreeSubtreeProtection = nil } }
                )
            ) {
                if !appState.protectedSessionActive {
                    SecureField(SubtreeProtection.passwordPlaceholder, text: $treeSubtreeProtectionPassword)
                        .textContentType(.password)
                }
                Button(SubtreeProtection.cancelTitle, role: .cancel) {
                    pendingTreeSubtreeProtection = nil
                    treeSubtreeProtectionPassword = ""
                }
                Button(SubtreeProtection.confirmButtonTitle(protect: pendingTreeSubtreeProtection?.protect ?? true)) {
                    guard let request = pendingTreeSubtreeProtection else { return }
                    let password = treeSubtreeProtectionPassword
                    pendingTreeSubtreeProtection = nil
                    treeSubtreeProtectionPassword = ""
                    changeSubtreeProtection(request, documentPassword: password)
                }
            } message: {
                Text(SubtreeProtection.confirmationMessage(
                    protect: pendingTreeSubtreeProtection?.protect ?? true,
                    protectedSessionActive: appState.protectedSessionActive
                ))
            }
            .overlay {
                if let protect = treeSubtreeProtectionInProgress {
                    SubtreeProtectionProgressView(protect: protect)
                }
            }
    }

    /// Runs a confirmed Protect/Unprotect Subtree; a failure shows in the tree's Error alert.
    private func changeSubtreeProtection(_ request: TreeSubtreeProtectionRequest, documentPassword: String) {
        guard treeSubtreeProtectionInProgress == nil else { return }
        treeSubtreeProtectionInProgress = request.protect
        Task { @MainActor in
            defer { treeSubtreeProtectionInProgress = nil }
            do {
                try await SubtreeProtection.apply(
                    noteId: request.noteId,
                    protect: request.protect,
                    documentPassword: documentPassword,
                    appState: appState
                )
            } catch {
                treeSharingError = SubtreeProtection.message(for: error)
                return
            }
            await SubtreeProtection.refreshAfterChange(appState: appState)
            await viewModel?.refresh()
        }
    }

    private var treeViewCommonSheetsAndAlertsContent: some View {
        treeViewChromeAndDestinations
            .noteDeleteConfirmationAlert(
                isPresented: noteToDeleteBinding,
                title: String(localized: "Delete Note", comment: "Tree delete alert title"),
                message: noteToDelete.map {
                    NoteDeleteConfirmationCopy.singleNoteMessage(
                        title: $0.note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
                    )
                } ?? "",
                confirmTitle: String(localized: "Delete Note and Subnotes", comment: "Tree delete confirm"),
                erasePermanently: $eraseNotesOnDelete,
                onConfirm: {
                    guard let (note, treeVm) = noteToDelete else { return }
                    let erase = eraseNotesOnDelete
                    let noteId = note.noteId
                    noteToDelete = nil
                    Task {
                        // Surfaced as an alert: the tree's inline error banner sits at the top of the list,
                        // out of sight when the deleted row was further down.
                        if !(await treeVm.deleteNoteAndSubnotes(noteId: noteId, eraseNotes: erase)) {
                            bulkDeleteError = treeVm.error ?? String(
                                localized: "The note could not be deleted.",
                                comment: "Tree single note delete failure"
                            )
                        }
                    }
                },
                onCancel: {
                    eraseNotesOnDelete = false
                    noteToDelete = nil
                }
            )
            .onReceive(NotificationCenter.default.publisher(for: .noteDeleted)) { notification in
                if let deletedId = notification.userInfo?["noteId"] as? String, deletedId == appState.hoistedNoteId {
                    appState.unhoist()
                }
                triggerSyncAndReload()
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteTreeShouldRefresh), perform: handleTreeShouldRefresh)
            .onReceive(NotificationCenter.default.publisher(for: .ghostNoteDetected)) { _ in
                appState.unhoistIfHoistedNoteIsGone()
                self.viewModel?.reloadFromCache()
            }
            .sheet(item: $createSheetContext, content: createChildNoteSheet)
            .sheet(isPresented: $showSharedNotesManagement) {
                SharedNotesManagementView()
                    .environment(appState)
            }
            .sheet(isPresented: $showSwitchUserSheet) {
                SwitchUserSheet()
                    .environment(appState)
            }
            .sheet(item: $treeShareSheetPayload, content: treeShareSheet)
            .sheet(item: $shareLocallySheetContext) { ctx in
                ShareLocallyView(note: ctx.note, client: appState.client)
                    .environment(appState)
            }
            .sheet(item: $copyToInstanceSheetContext) { ctx in
                CopyToInstanceSheet(note: ctx.note, sourceClient: appState.client)
                    .environment(appState)
            }
            .duplicateNoteDialog($duplicateNoteRequest)
            .documentScanFlow(isScanning: $showsDocumentScanner) { item in
                viewModel?.reloadFromCache()
                openExternalNote(item)
            }
            .alert(
                "Error",
                isPresented: treeSharingErrorBinding,
                actions: treeSharingErrorActions,
                message: treeSharingErrorMessage
            )
            .onReceive(NotificationCenter.default.publisher(for: .trinoteLastActiveOpenTabIdChanged)) { note in
                guard let pid = note.userInfo?["serverProfileId"] as? String,
                      pid == appState.activeProfile?.id
                else { return }
                lastActiveOpenTabIdForBar = LastActiveOpenTabStore.get(profileId: pid)
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in
                resetNavigationStackBeforeServerProfileChange()
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteNotesTabReselected)) { _ in
                popToTree()
            }
            .sheet(isPresented: $showBulkDeleteConfirm, onDismiss: { eraseNotesOnBulkDelete = false }) {
                treeBulkDeleteConfirmSheet
            }
            .protectedDeleteUnlockPrompt($protectedDeleteRequest)
            .alert(
                String(localized: "Couldn't Open Today's Journal Note", comment: "Today's journal note error title"),
                isPresented: todaysJournalNoteErrorBinding,
                actions: {
                    Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) { todaysJournalNoteError = nil }
                },
                message: {
                    if let todaysJournalNoteError {
                        Text(todaysJournalNoteError)
                    }
                }
            )
            .alert(
                String(localized: "Delete Failed", comment: "Tree bulk delete error"),
                isPresented: bulkDeleteErrorBinding,
                actions: {
                    Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) { bulkDeleteError = nil }
                },
                message: {
                    if let bulkDeleteError {
                        Text(bulkDeleteError)
                    }
                }
            )
    }

    // MARK: - Go to (the other tab locations, with or without their tabs)

    /// The list locations, in the order Settings lists them; AI Chat only while the server offers it. Pinned Note,
    /// Today and New Note are left out: the first two are single notes, and the menu already opens today's note.
    private var goToTabs: [MainTab] {
        [.favorites, .search, .recents, .aiChat, .calendar]
            .filter { $0 != .aiChat || appState.showsAIEntryPoints }
    }

    private var goToMenu: some View {
        let icons = MainTabPreferences.customIcons(fromStored: mainTabIconsRaw)
        return Menu {
            ForEach(goToTabs) { tab in
                Button {
                    if tab == .aiChat {
                        showAIChats = true
                    } else {
                        goToTab = tab
                    }
                } label: {
                    Label(tab.title, systemImage: MainTabPreferences.icon(for: tab, customIcons: icons))
                }
            }
        } label: {
            Label(String(localized: "Go to", comment: "Tree menu: submenu of the other tab locations"), systemImage: "arrow.right.circle")
        }
    }

    /// The location's screen, pushed on this stack (so its links push here too).
    @ViewBuilder
    private func goToScreen(for tab: MainTab) -> some View {
        switch tab {
        case .favorites:
            FavoritesView(onNoteDeleted: {
                Task { await appState.refreshSessionThenIncrementalSync(maxWaitSeconds: 120, downloadChangedBodies: false) }
            })
        case .search:
            SearchView()
        case .recents:
            RecentsView()
        case .calendar:
            JournalCalendarTabView()
        case .aiChat:
            AIChatsView()
        case .notifications:
            NotificationPanelView()
        case .notes, .settings, .addNote, .pinnedNote, .todaysJournal:
            EmptyView()
        }
    }

    private func openTodaysJournalNote() {
        guard let vm = viewModel, !isOpeningTodaysJournalNote else { return }
        isOpeningTodaysJournalNote = true
        Task {
            defer { isOpeningTodaysJournalNote = false }
            do {
                let note = try await vm.todaysJournalNote()
                if let paneWorkspace {
                    paneWorkspace.open(NoteRoute(noteId: note.noteId, title: note.title, openTabId: note.openTabId))
                    return
                }
                navigateToNote = nil
                navigateToNoteForEdit = nil
                drillDownTarget = nil
                tabsBarNav = note
            } catch {
                todaysJournalNoteError = error.localizedDescription
            }
        }
    }

    private var todaysJournalNoteErrorBinding: Binding<Bool> {
        Binding(
            get: { todaysJournalNoteError != nil },
            set: { if !$0 { todaysJournalNoteError = nil } }
        )
    }

    private var bulkDeleteErrorBinding: Binding<Bool> {
        Binding(
            get: { bulkDeleteError != nil },
            set: { if !$0 { bulkDeleteError = nil } }
        )
    }

    private var bulkDeleteConfirmPaths: [String] {
        guard let profileId = appState.activeProfile?.id else { return [] }
        return PersistenceManager.shared.slashPathsForNotesAndDescendants(
            selectedNoteIds: selectedIds,
            serverProfileId: profileId,
            protectedSessionActive: appState.protectedSessionActive
        )
    }

    private var treeBulkDeleteConfirmSheet: some View {
        NavigationStack {
            List {
                Section {
                    PermanentlyDeleteNotesToggle(isOn: $eraseNotesOnBulkDelete)
                } footer: {
                    Text(NoteDeleteConfirmationCopy.eraseFooter(erasePermanently: eraseNotesOnBulkDelete))
                }
                Section {
                    ForEach(bulkDeleteConfirmPaths, id: \.self) { path in
                        Text(path)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                } header: {
                    Text(NoteDeleteConfirmationCopy.bulkListHeader(erasePermanently: eraseNotesOnBulkDelete))
                    .textCase(nil)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(String(localized: "Delete Notes?", comment: "Tree bulk delete sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Tree bulk delete cancel")) {
                        showBulkDeleteConfirm = false
                    }
                    .disabled(isBulkDeleting)
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(String(localized: "Delete", comment: "Tree bulk delete confirm"), role: .destructive) {
                        Task { await performBulkDeleteSelectedNotes() }
                    }
                    .disabled(isBulkDeleting || selectedIds.isEmpty)
                }
            }
            .interactiveDismissDisabled(isBulkDeleting)
            .overlay {
                if isBulkDeleting {
                    NoteDeletionProgressView(progress: viewModel?.deletionProgress)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.ultraThinMaterial)
                }
            }
        }
    }

    private func exitSelectMode() {
        isSelectMode = false
        selectedIds.removeAll()
        showBulkDeleteConfirm = false
    }

    private func toggleNoteSelection(_ noteId: String) {
        guard noteId != "root" else { return }
        if selectedIds.contains(noteId) {
            selectedIds.remove(noteId)
        } else {
            selectedIds.insert(noteId)
        }
    }

    private func performBulkDeleteSelectedNotes() async {
        guard let vm = viewModel else { return }
        isBulkDeleting = true
        defer { isBulkDeleting = false }

        let profileId = appState.activeProfile?.id
        let idsToDelete: [String]
        if let profileId {
            idsToDelete = PersistenceManager.shared.maximalSelectedAncestorNoteIds(
                selectedNoteIds: selectedIds,
                serverProfileId: profileId
            )
        } else {
            idsToDelete = selectedIds.filter { $0 != "root" }.sorted()
        }

        // Protected notes locked again since the unlock prompt (issue #44): say so rather than "try again online".
        if ProtectedDeleteGuard.needsUnlock(noteIds: idsToDelete, appState: appState) {
            showBulkDeleteConfirm = false
            bulkDeleteError = ProtectedDeleteGuard.Failure.locked.errorDescription
            return
        }
        let failures = await vm.deleteNotesAndSubnotes(noteIds: idsToDelete, eraseNotes: eraseNotesOnBulkDelete)

        showBulkDeleteConfirm = false
        exitSelectMode()

        if failures > 0 {
            bulkDeleteError = String(
                localized: "Could not delete \(failures) note(s). Try again when online.",
                comment: "Tree bulk delete partial failure"
            )
        }
    }

    private var localTransferOfferAlertBinding: Binding<Bool> {
        Binding(
            get: { appState.localTransfer.incomingOffer != nil },
            set: { newValue in
                if !newValue, appState.localTransfer.incomingOffer != nil {
                    Task { await appState.localTransfer.declineIncomingOffer() }
                }
            }
        )
    }

    private var localTransferParentPickerBinding: Binding<Bool> {
        Binding(
            get: { appState.localTransfer.showParentPicker },
            set: { newValue in
                if !newValue {
                    Task { await appState.localTransfer.parentPickerWasDismissedWithoutSelection() }
                }
            }
        )
    }

    @ViewBuilder
    private func localTransferOfferAlertActions() -> some View {
        Button(String(localized: "Accept", comment: "Local transfer offer accept")) {
            appState.localTransfer.beginAcceptanceFlow()
        }
        Button(String(localized: "Decline", comment: "Local transfer offer decline"), role: .cancel) {
            Task { await appState.localTransfer.declineIncomingOffer() }
        }
    }

    @ViewBuilder
    private func localTransferOfferAlertMessage() -> some View {
        if let offer = appState.localTransfer.incomingOffer {
            Text(
                String(
                    format: String(
                        localized: "%1$@ wants to send you “%2$@”.",
                        comment: "Local transfer offer message. %1$@ sender name, %2$@ note title."
                    ),
                    offer.senderDisplayName,
                    offer.title
                )
            )
        }
    }

    private var localTransferParentPickerSheet: some View {
        ParentPickerSheet(
            navigationTitle: String(localized: "Place Note", comment: "Local transfer parent picker title"),
            instruction: String(
                localized: "Choose where to add the received note in your tree.",
                comment: "Local transfer parent picker instruction"
            ),
            topLevelButtonTitle: "",
            showsTopLevelButton: false,
            rootHeaderPlacementTitle: String(
                localized: "Add as root note",
                comment: "Local transfer: place received note at top level"
            ),
            onPick: { parentNoteId, _, _ in
                Task {
                    await appState.localTransfer.parentPickerDidSelect(parentNoteId)
                }
            }
        )
        .environment(appState)
    }

    /// Type-erased; see `treeViewCommonSheetsAndAlerts`.
    private var treeViewChromeAndDestinations: AnyView {
        AnyView(treeViewChromeAndDestinationsContent)
    }

    private var treeViewChromeAndDestinationsContent: some View {
        Group {
            if let viewModel {
                treeContent(viewModel)
                    .onChange(of: viewModel.isLoading && viewModel.rootChildren.isEmpty, initial: true) { _, loading in
                        // The launch cover lifts onto the list (or its error), not "Loading note tree…".
                        if !loading, onPickParent == nil, parentNoteId == TriliumTreeConstants.rootNoteId {
                            LaunchCurtain.shared.treeShown()
                        }
                    }
                    .onChange(of: appState.protectedSessionActive) { _, _ in
                        Task { await viewModel.refresh() }
                    }
                    .onChange(of: appState.syncManager.lastSyncDate) { _, _ in
                        // Pull-to-refresh reloads the tree itself once its sync is done.
                        guard !isRefreshingWithSync else { return }
                        Task { await viewModel.reloadAfterSyncIfShowingError() }
                    }
            } else {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(treeChromeBackground)
            }
        }
        .background(treeChromeBackground)
        .modifier(TreeNavigationTitleModifier(
            parentNoteId: parentNoteId,
            parentTitle: parentTitle,
            showsRootNotebookHeader: showsRootNotebookHeader
        ))
        .if(showsNavigationToolbar) { view in
            view.toolbar { treeToolbarContent }
        }
        .task {
            if viewModel == nil {
                await installViewModel()
            }
            loadFavoriteIds()
            lastActiveOpenTabIdForBar = LastActiveOpenTabStore.get(profileId: appState.activeProfile?.id)
            autoRestoreOpenTabOnLaunchIfNeeded()
            // Launches nothing above described (the tree's restore already ran for this server): the tree it is.
            if onPickParent == nil, parentNoteId == TriliumTreeConstants.rootNoteId, LaunchCurtain.shared.isUp {
                LaunchCurtain.shared.expectIfUnset(.tree)
            }
            followPaneNote(paneWorkspace?.visibleNoteId)
        }
        .onChange(of: hideCalendarChildNotesInTree) { _, _ in
            if let viewModel {
                applyCalendarTreePreference(to: viewModel)
            }
        }
        .onChange(of: treeRootKey) { old, new in
            let switchedServer = old.profileId != new.profileId
            if switchedServer {
                loadFavoriteIds()
                Self.autoRestoreOpenTabHandledForProfileId = nil
                lastActiveOpenTabIdForBar = LastActiveOpenTabStore.get(profileId: appState.activeProfile?.id)
                resetNavigationStackBeforeServerProfileChange()
            } else {
                // Hoisted (from here or a drilled page) or back to All Notes: this page shows the new root.
                drillDownTarget = nil
                highlightedNoteId = nil
                isSelectMode = false
                selectedIds = []
            }
            Task { @MainActor in
                await installViewModel()
                if switchedServer {
                    if parentNoteId == "root" {
                        autoRestoreOpenTabOnLaunchIfNeeded()
                    }
                } else if new.rootNoteId == parentNoteId, old.rootNoteId != parentNoteId {
                    // Back to All Notes: show where the hoisted note sits in the whole tree.
                    await revealNoteInTree(old.rootNoteId, collapsingOthers: true)
                }
            }
        }
        .navigationDestination(item: $navigateToNote, destination: noteDetailDestination)
        .navigationDestination(item: $navigateToNoteForEdit, destination: noteEditDestination)
        .navigationDestination(item: $drillDownTarget, destination: subtreeDestination)
        .navigationDestination(isPresented: $showAIChats) { AIChatsView() }
        .navigationDestination(isPresented: $showNotifications) { NotificationPanelView() }
        .onChange(of: opensWaitingNotificationList, initial: true) { _, opens in
            guard opens else { return }
            appState.pendingNotificationListOpen = false
            showNotifications = true
        }
        .navigationDestination(isPresented: $showSettings) { SettingsView() }
        .navigationDestination(item: $goToTab) { tab in goToScreen(for: tab) }
        .navigationDestination(item: $tabsBarNav) { item in
            NoteDetailView(noteId: item.noteId, title: item.title, openTabId: item.openTabId)
        }
        .onChange(of: navigateToNote) { oldValue, newValue in
            guard newValue == nil, let old = oldValue else { return }
            revealPreviousNoteAfterPop(fallbackNoteId: old.noteId)
        }
        .onChange(of: tabsBarNav) { oldValue, newValue in
            guard newValue == nil, let old = oldValue else { return }
            revealPreviousNoteAfterPop(fallbackNoteId: old.noteId)
        }
        .onChange(of: paneWorkspace?.visibleNoteId) { _, noteId in
            followPaneNote(noteId)
        }
        .onChange(of: paneWorkspace?.commandRequest) { _, request in
            // ⌘N with no note open makes a top-level note; with one open, the note makes a child.
            guard request?.command == .newNote,
                  parentNoteId == TriliumTreeConstants.rootNoteId,
                  paneWorkspace?.route == nil,
                  !isSelectMode,
                  let viewModel
            else { return }
            createSheetContext = CreateNoteSheetContext(parentNote: syntheticRootNoteItem(), viewModel: viewModel)
        }
        .onChange(of: navigateToNoteForEdit) { oldValue, newValue in
            guard newValue == nil, let old = oldValue else { return }
            revealPreviousNoteAfterPop(fallbackNoteId: old.noteId)
        }
        // Returning from a nested tree must not re-reveal / re-center: the user was browsing the
        // tree and expects this page’s expand + scroll position to stay where they left it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The iPad split layout shows tabs above the note pane instead.
            if showNoteTabsBar, showsNoteTabsBarInset, noteWorkspace == nil {
                NoteTabsBar(
                    currentOpenTabId: lastActiveOpenTabIdForBar.isEmpty ? nil : lastActiveOpenTabIdForBar,
                    onSelect: { tab in
                        LastActiveOpenTabStore.set(tab.id, profileId: appState.activeProfile?.id)
                        lastActiveOpenTabIdForBar = tab.id
                        openNoteNavItem(NoteNavItem(noteId: tab.noteId, title: tab.title, openTabId: tab.id))
                    },
                    onOpenTabRemoved: { _ in },
                    onTabsBecameEmpty: {
                        LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
                        lastActiveOpenTabIdForBar = ""
                    }
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var treeToolbarContent: some ToolbarContent {
        if isSelectMode, parentNoteId == "root", onPickParent == nil {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Done", comment: "Tree select mode done")) {
                    exitSelectMode()
                }
                .disabled(isBulkDeleting)
            }
            ToolbarItem(placement: .principal) {
                Text(String(localized: "\(selectedIds.count) selected", comment: "Tree select mode selected count"))
                .font(.headline)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    ProtectedDeleteGuard.requestDelete(
                        noteIds: selectedIds,
                        appState: appState,
                        request: $protectedDeleteRequest
                    ) {
                        eraseNotesOnBulkDelete = false
                        showBulkDeleteConfirm = true
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(selectedIds.isEmpty || isBulkDeleting)
                .accessibilityLabel(String(localized: "Delete selected notes", comment: "Tree select mode delete"))
            }
        } else if parentNoteId == "root", viewModel != nil {
            // On its own at the left. Not while Notifications has its own tab in the bar (iPad: the launcher rail has
            // the bell).
            if noteWorkspace == nil, appState.showsNotificationEntryPoints,
               !MainTabPreferences.tabs(fromStored: mainTabsRaw).contains(.notifications) {
                ToolbarItem(placement: .topBarLeading) {
                    NotificationBellButton {
                        showNotifications = true
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    triggerSyncAndReload()
                } label: {
                    SyncToolbarIcon(isSyncing: appState.syncManager.isSyncing)
                }
                .disabled(!canTriggerRefresh)
                .accessibilityLabel(
                    appState.syncManager.isSyncing
                        ? String(localized: "Syncing…", comment: "Accessibility: tree sync in progress")
                        : String(localized: "Refresh tree", comment: "Toolbar sync tree")
                )

                // Not while AI Chat has its own tab in the bar.
                if noteWorkspace == nil, appState.showsAIEntryPoints,
                   !MainTabPreferences.tabs(fromStored: mainTabsRaw).contains(.aiChat) {
                    Button {
                        showAIChats = true
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel(String(localized: "AI Chat", comment: "Note type"))
                }

                Menu {
                    if onPickParent == nil, PersistenceManager.shared.hasMultipleServerProfiles() {
                        Button {
                            showSwitchUserSheet = true
                        } label: {
                            Label(
                                String(localized: "Switch instance", comment: "Tree menu: switch signed-in instance"),
                                systemImage: "person.2"
                            )
                        }
                        Divider()
                    }

                    if onPickParent == nil {
                        Button {
                            openTodaysJournalNote()
                        } label: {
                            Label(
                                String(localized: "Open Today's Journal Note", comment: "Tree menu: open (or create) today's journal day note, as in Trilium"),
                                systemImage: "calendar"
                            )
                        }
                        .disabled(isOpeningTodaysJournalNote)

                        Button {
                            isSelectMode = true
                            selectedIds.removeAll()
                        } label: {
                            Label(
                                String(localized: "Select", comment: "Tree menu: enter multi-select mode"),
                                systemImage: "checkmark.circle"
                            )
                        }

                        if DocumentScannerView.isSupported {
                            Button {
                                EditorCameraCapture.preparePortraitSession { showsDocumentScanner = true }
                            } label: {
                                Label(
                                    String(localized: "Scan Document", comment: "Tree menu: scan paper pages with the camera into a new PDF note"),
                                    systemImage: "doc.viewfinder"
                                )
                            }
                            .disabled(appState.activeProfile == nil)
                        }

                        Button {
                            showsGlobalNoteMap = true
                        } label: {
                            Label(
                                String(localized: "Note Map", comment: "Note menu item and screen title: a picture of the notes around a note"),
                                systemImage: "point.3.connected.trianglepath.dotted"
                            )
                        }

                        workspacesMenu
                    }

                    Button {
                        let enabled = !appState.localTransfer.receiveModeEnabled
                        appState.localTransfer.setReceiveMode(enabled)
                    } label: {
                        if appState.localTransfer.receiveModeEnabled {
                            Label(
                                String(localized: "Stop receiving notes", comment: "Tree menu: disable local receive"),
                                systemImage: "antenna.radiowaves.left.and.right.slash"
                            )
                        } else {
                            Label(
                                String(localized: "Receive note locally", comment: "Tree menu: enable local receive"),
                                systemImage: "antenna.radiowaves.left.and.right"
                            )
                        }
                    }

                    Button {
                        showSharedNotesManagement = true
                    } label: {
                        Label(String(localized: "Shared notes…", comment: "Open shared notes manager"), systemImage: "scale.3d")
                    }
                    Button {
                        showNoteTabsBar.toggle()
                    } label: {
                        if showNoteTabsBar {
                            Label(
                                String(localized: "Hide tab bar", comment: "Root tree menu: hide open-note tab strip"),
                                systemImage: "rectangle.split.1x2"
                            )
                        } else {
                            Label(
                                String(localized: "Show tab bar", comment: "Root tree menu: show open-note tab strip"),
                                systemImage: "rectangle.split.1x2"
                            )
                        }
                    }

                    if onPickParent == nil {
                        Divider()
                        if noteWorkspace == nil {
                            goToMenu
                        }
                        Button {
                            if let noteWorkspace {
                                noteWorkspace.showSettings = true
                            } else {
                                showSettings = true
                            }
                        } label: {
                            Label(String(localized: "Settings", comment: "Tree menu: open Settings"), systemImage: "gearshape")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(String(localized: "More", comment: "Root tree overflow menu"))
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    triggerSyncAndReload()
                } label: {
                    SyncToolbarIcon(isSyncing: appState.syncManager.isSyncing)
                }
                .disabled(!canTriggerRefresh)
                .accessibilityLabel(
                    appState.syncManager.isSyncing
                        ? String(localized: "Syncing…", comment: "Accessibility: tree sync in progress")
                        : String(localized: "Refresh tree", comment: "Toolbar sync subtree")
                )

                if onPickParent == nil, PersistenceManager.shared.hasMultipleServerProfiles() {
                    Menu {
                        Button {
                            showSwitchUserSheet = true
                        } label: {
                            Label(
                                String(localized: "Switch instance", comment: "Tree menu: switch signed-in instance"),
                                systemImage: "person.2"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(String(localized: "More", comment: "Subtree overflow menu"))
                }
            }
        }
    }

    private var noteToDeleteBinding: Binding<Bool> {
        Binding(
            get: { noteToDelete != nil },
            set: { if !$0 { noteToDelete = nil } }
        )
    }

    private func handleTreeShouldRefresh(_ notification: Notification) {
        let nid = notification.userInfo?["noteId"] as? String
        guard let nid else {
            // Sync erased or deleted the hoisted note: back to All Notes.
            appState.unhoistIfHoistedNoteIsGone()
            // A label added or removed elsewhere (`#workspace`) shows in the workspace switcher.
            if parentNoteId == TriliumTreeConstants.rootNoteId, onPickParent == nil, let profileId = appState.activeProfile?.id {
                workspaces = HoistWorkspaces.cached(profileId: profileId, protectedSessionActive: appState.protectedSessionActive)
            }
            self.viewModel?.pruneDeletedNodes()
            if notification.userInfo?[Notification.Name.trinoteTreeReloadFromServerUserInfoKey] as? Bool == true {
                Task { await self.viewModel?.refreshFromServerIfOnline() }
            } else {
                self.viewModel?.reloadFromCache()
            }
            return
        }
        Task {
            guard let client = appState.client, let vm = viewModel else {
                self.viewModel?.reloadFromCache()
                return
            }
            do {
                let response = try await client.getNote(nid)
                let item = NoteItem(from: response)
                vm.applyNoteMetadataPatch(noteId: nid, newNote: item, animateList: false)
            } catch {
                vm.reloadFromCache()
            }
        }
    }

    /// The iPad note pane's workspace, for the main tree only; picker-embedded trees pick instead of opening.
    private var paneWorkspace: NoteWorkspace? {
        onPickParent == nil ? noteWorkspace : nil
    }

    /// Opens `note` in the iPad note pane, or pushes it onto this stack. `parentNoteId` is the folder of the row
    /// tapped, which the note's Previous/Next Note Buttons step through.
    private func openNoteDetail(_ note: NoteItem, parentNoteId: String? = nil) {
        guard let paneWorkspace else {
            navigateToNoteParentId = parentNoteId
            navigateToNote = note
            return
        }
        paneWorkspace.open(NoteRoute(
            noteId: note.noteId,
            title: note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive),
            seedChildSummaries: viewModel?.childNoteSummariesForDetailNavigation(parentNoteId: note.noteId),
            siblingParentNoteId: parentNoteId
        ))
    }

    /// Opens a note in edit mode in the iPad note pane, or pushes it onto this stack.
    private func openNoteForEdit(_ target: NoteEditTarget) {
        guard let paneWorkspace else {
            navigateToNoteForEdit = target
            return
        }
        paneWorkspace.open(NoteRoute(
            noteId: target.noteId,
            title: target.title,
            startInEditMode: true,
            attachmentIdToInsert: target.attachmentIdToInsert,
            attachmentTitleToInsert: target.attachmentTitleToInsert
        ))
    }

    /// iPad: adds a tab for `note` and shows it, like Trilium's "Open in a new tab".
    private func openNoteInNewTab(_ note: NoteItem) {
        guard let paneWorkspace, let profileId = appState.activeProfile?.id,
              let tabId = try? PersistenceManager.shared.addOpenNoteTab(
                  noteId: note.noteId,
                  title: note.title,
                  noteType: note.type.rawValue,
                  serverProfileId: profileId
              )
        else { return }
        LastActiveOpenTabStore.set(tabId, profileId: profileId)
        paneWorkspace.open(NoteRoute(
            noteId: note.noteId,
            title: note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive),
            openTabId: tabId
        ))
    }

    /// Opens an open-tab / journal destination in the iPad note pane, or pushes it onto this stack.
    private func openNoteNavItem(_ item: NoteNavItem) {
        guard let paneWorkspace else {
            tabsBarNav = item
            return
        }
        paneWorkspace.open(NoteRoute(noteId: item.noteId, title: item.title, openTabId: item.openTabId))
    }

    private func noteDetailDestination(_ note: NoteItem) -> some View {
        NoteDetailView(
            noteId: note.noteId,
            title: note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive),
            seedChildSummaries: viewModel?.childNoteSummariesForDetailNavigation(parentNoteId: note.noteId),
            siblingParentNoteId: navigateToNote?.noteId == note.noteId ? navigateToNoteParentId : nil
        )
    }

    private func noteEditDestination(_ target: NoteEditTarget) -> some View {
        NoteDetailView(
            noteId: target.noteId,
            title: target.title,
            startInEditMode: true,
            attachmentIdToInsert: target.attachmentIdToInsert,
            attachmentTitleToInsert: target.attachmentTitleToInsert
        )
    }

    private func subtreeDestination(_ target: SubTreeTarget) -> some View {
        TreeView(
            parentNoteId: target.noteId,
            parentTitle: target.title,
            onPickParent: onPickParent,
            showsNavigationToolbar: showsNavigationToolbar,
            showsRootNotebookHeader: showsRootNotebookHeader,
            showsNoteTabsBarInset: showsNoteTabsBarInset
        )
    }

    private func createChildNoteSheet(_ ctx: CreateNoteSheetContext) -> some View {
        CreateChildNoteFromTreeSheet(
            parentNote: ctx.parentNote,
            viewModel: ctx.viewModel,
            onDismiss: { createSheetContext = nil },
            onNoteCreated: { noteId, title in
                openNoteForEdit(NoteEditTarget(noteId: noteId, title: title))
            }
        )
    }

    private func treeShareSheet(_ payload: TreeShareSheetPayload) -> some View {
        ShareSheet(items: [payload.url])
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
    }

    private var treeSharingErrorBinding: Binding<Bool> {
        Binding(
            get: { treeSharingError != nil },
            set: { if !$0 { treeSharingError = nil } }
        )
    }

    @ViewBuilder
    private func treeSharingErrorActions() -> some View {
        Button(String(localized: "OK", comment: "Dismiss error"), role: .cancel) { treeSharingError = nil }
    }

    private func treeSharingErrorMessage() -> Text {
        Text(treeSharingError ?? String(localized: "An unknown error occurred.", comment: "Generic error"))
    }

    private func moveNoteParentPickerSheet(_ ctx: MoveNoteSheetContext) -> some View {
        ParentPickerSheet(
            navigationTitle: String(localized: "Move to…", comment: "Sheet title: pick parent for move"),
            instruction: String(
                localized: "Choose where to move the note. Open folders, then tap a note to select it as the new parent.",
                comment: "Instructions for move-note parent picker"
            ),
            topLevelButtonTitle: String(localized: "Top level (under Notes)", comment: "Move note under root"),
            onPick: { parentNoteId, title, parentBranchId in
                if parentNoteId == ctx.sourceNoteId {
                    moveNoteError = String(localized: "A note cannot be moved under itself.", comment: "Move validation")
                    moveNoteSheetContext = nil
                    return
                }
                moveNoteConfirmPayload = MoveNoteConfirmPayload(
                    sourceBranchId: ctx.sourceBranchId,
                    sourceNoteId: ctx.sourceNoteId,
                    sourceTitle: ctx.sourceTitle,
                    oldParentNoteId: ctx.oldParentNoteId,
                    targetParentNoteId: parentNoteId,
                    targetTitle: title,
                    targetParentBranchId: parentBranchId
                )
                moveNoteSheetContext = nil
            }
        )
        .environment(appState)
    }

    private var moveNoteConfirmBinding: Binding<Bool> {
        Binding(
            get: { moveNoteConfirmPayload != nil },
            set: { if !$0 { moveNoteConfirmPayload = nil } }
        )
    }

    @ViewBuilder
    private func moveNoteConfirmActions() -> some View {
        Button(String(localized: "Cancel", comment: "Cancel move"), role: .cancel) {
            moveNoteConfirmPayload = nil
        }
        Button(String(localized: "Move", comment: "Confirm move note")) {
            // Capture before the alert dismisses — `isPresented` can clear `moveNoteConfirmPayload` before the Task runs.
            guard let p = moveNoteConfirmPayload else { return }
            moveNoteConfirmPayload = nil
            Task { await performConfirmedTreeMove(payload: p) }
        }
    }

    @ViewBuilder
    private func moveNoteConfirmMessage() -> some View {
        if let p = moveNoteConfirmPayload {
            Text(
                String(
                    localized: "Move “\(p.sourceTitle)” under “\(p.targetTitle)”? The note will appear in the new location in the tree.",
                    comment: "Move confirmation: source and destination titles"
                )
            )
        }
    }

    private var moveNoteErrorBinding: Binding<Bool> {
        Binding(
            get: { moveNoteError != nil },
            set: { if !$0 { moveNoteError = nil } }
        )
    }

    @ViewBuilder
    private func moveNoteErrorActions() -> some View {
        Button(String(localized: "OK", comment: "Dismiss error"), role: .cancel) { moveNoteError = nil }
    }

    private func moveNoteErrorMessage() -> Text {
        Text(moveNoteError ?? "")
    }

    private func performConfirmedTreeMove(payload p: MoveNoteConfirmPayload) async {
        let persistence = PersistenceManager.shared
        if let profileId = appState.activeProfile?.id, !appState.isOnline {
            do {
                try persistence.applyOptimisticBranchMove(
                    sourceBranchId: p.sourceBranchId,
                    sourceNoteId: p.sourceNoteId,
                    targetParentNoteId: p.targetParentNoteId,
                    serverProfileId: profileId
                )
                try persistence.enqueuePendingBranchMove(
                    sourceBranchId: p.sourceBranchId,
                    targetParentBranchId: p.targetParentBranchId,
                    sourceNoteId: p.sourceNoteId,
                    oldParentNoteId: p.oldParentNoteId,
                    targetParentNoteId: p.targetParentNoteId,
                    serverProfileId: profileId
                )
                NotificationCenter.default.post(
                    name: .trinoteTreeShouldRefresh,
                    object: nil,
                    userInfo: ["noteId": p.sourceNoteId]
                )
                viewModel?.reloadFromCache()
            } catch {
                moveNoteError = APIError.from(error).localizedDescription
            }
            return
        }

        guard let client = appState.client else { return }
        do {
            try await client.moveBranchToParent(branchId: p.sourceBranchId, parentBranchId: p.targetParentBranchId)
            NotificationCenter.default.post(
                name: .trinoteTreeShouldRefresh,
                object: nil,
                userInfo: ["noteId": p.sourceNoteId]
            )
            await viewModel?.refresh()
        } catch {
            moveNoteError = APIError.from(error).localizedDescription
        }
    }

    private func setArchived(_ isArchived: Bool, noteId: String) {
        Task {
            do {
                try await NoteArchiving.setArchived(isArchived, noteId: noteId, appState: appState)
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil, userInfo: ["noteId": noteId])
            } catch {
                treeSharingError = APIError.from(error).localizedDescription
            }
        }
    }

    private func toggleFavorite(_ note: NoteItem, isFav: Bool, onFavoriteChanged: @escaping () -> Void) {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            if isFav {
                try PersistenceManager.shared.removeFavorite(noteId: note.noteId, serverProfileId: profileId)
            } else {
                try PersistenceManager.shared.addFavorite(noteId: note.noteId, title: note.title, noteType: note.type.rawValue, serverProfileId: profileId)
            }
            onFavoriteChanged()
        } catch {
            Log.persistence.error("Failed to toggle favorite: \(error)")
        }
    }

    /// Tapping the Notes tab again (iPhone): pops whatever is pushed on the notes stack (notes, subtrees, Settings,
    /// Go to screens) so the tree shows. Only the stack's root tree answers; clearing its destinations pops the
    /// screens above them too. Pickers and the iPad pane are left alone. The editor hides the tab bar while it
    /// edits, so this never leaves an edit unsaved.
    /// The notification list was asked for, and this is the iPhone's root tree, whose bell is the way to it (no
    /// Notifications tab in the bar).
    private var opensWaitingNotificationList: Bool {
        appState.pendingNotificationListOpen
            && parentNoteId == TriliumTreeConstants.rootNoteId && onPickParent == nil && noteWorkspace == nil
            && appState.showsNotificationEntryPoints
            && !MainTabPreferences.tabs(fromStored: mainTabsRaw).contains(.notifications)
    }

    private func popToTree() {
        guard parentNoteId == TriliumTreeConstants.rootNoteId, onPickParent == nil, noteWorkspace == nil else { return }
        navigateToNote = nil
        navigateToNoteForEdit = nil
        drillDownTarget = nil
        tabsBarNav = nil
        showSettings = false
        showAIChats = false
        showNotifications = false
        goToTab = nil
    }

    /// Pops note / subtree / tab destinations so no `NoteDetailView` stays mounted with the outgoing profile’s note ids when `activeProfile` changes (see `AppState` posting `.trinoteWillSwitchServerProfile`).
    private func resetNavigationStackBeforeServerProfileChange() {
        navigateToNote = nil
        navigateToNoteForEdit = nil
        drillDownTarget = nil
        tabsBarNav = nil
        pendingScrollBranchId = nil
        highlightedNoteId = nil
        moveNoteSheetContext = nil
        moveNoteConfirmPayload = nil
        createSheetContext = nil
        treeShareSheetPayload = nil
        noteToDelete = nil
        showSharedNotesManagement = false
        showSwitchUserSheet = false
        showSettings = false
        showAIChats = false
        showNotifications = false
        goToTab = nil
        exitSelectMode()
        appState.localTransfer.cancelStagedIncomingOffer()
        appState.localTransfer.setReceiveMode(false)
    }

    private func loadFavoriteIds() {
        guard let profileId = appState.activeProfile?.id else {
            favoriteNoteIds = []
            return
        }
        do {
            let favs = try PersistenceManager.shared.fetchFavorites(serverProfileId: profileId)
            favoriteNoteIds = Set(favs.map(\.noteId))
        } catch {
            Log.persistence.error("Failed to load favorite IDs: \(error)")
        }
    }

    private func triggerSyncAndReload() {
        Task { await refreshWithSync() }
    }

    /// Shared by pull-to-refresh and the toolbar refresh button.
    private func refreshWithSync() async {
        isRefreshingWithSync = true
        defer { isRefreshingWithSync = false }
        // A sync that changed the cache already pruned and reloaded the tree (`.trinoteTreeShouldRefresh`); the
        // server reload below rebuilds it either way.
        await self.appState.refreshSessionThenIncrementalSync(maxWaitSeconds: 120, downloadChangedBodies: false)
        await self.viewModel?.refreshFromServerIfOnline()
        await refreshWorkspaces()
    }

    /// Process-wide flag so we only auto-open a tab on the first qualifying root-tree appearance per app launch.
    /// Re-arms when the profile changes (multi-account switch) so the new profile gets its own one-shot restore.
    private static var autoRestoreOpenTabHandledForProfileId: String?

    /// On app launch, when the open-tab bar is enabled and the current profile has at least one tab,
    /// push the last active tab (or fall back to the most recently added — same precedence as
    /// `eagerRetargetActiveOpenTabFromCache` / `reconcileOpenTabsAfterLoad`).
    private func autoRestoreOpenTabOnLaunchIfNeeded() {
        guard parentNoteId == "root" else { return }
        guard showNoteTabsBar else {
            expectAtLaunch(.tree)
            return
        }
        guard let profileId = appState.activeProfile?.id else { return }
        if Self.autoRestoreOpenTabHandledForProfileId == profileId { return }
        // A widget, a control or a Shortcut asked for a note: that note opens, not the last tab on top of it.
        if ExternalOpenInbox.hasPending || appState.pendingExternalOpen != nil || outsideOpenTask != nil {
            Self.autoRestoreOpenTabHandledForProfileId = profileId
            expectAtLaunch(.anyNote)
            return
        }

        let pm = PersistenceManager.shared
        guard pm.openNoteTabCount(serverProfileId: profileId) > 0 else {
            // No tabs to restore — still mark as handled so we don't keep retrying this launch.
            Self.autoRestoreOpenTabHandledForProfileId = profileId
            expectAtLaunch(.tree)
            return
        }

        let storedTabId = LastActiveOpenTabStore.get(profileId: profileId)
        var resolved: OpenNoteTabItem?
        if !storedTabId.isEmpty,
           let row = try? pm.fetchOpenNoteTab(id: storedTabId, serverProfileId: profileId) {
            resolved = row
        } else if let mostRecentId = try? pm.mostRecentlyAddedOpenNoteTabId(serverProfileId: profileId),
                  let row = try? pm.fetchOpenNoteTab(id: mostRecentId, serverProfileId: profileId) {
            resolved = row
        }
        guard let tab = resolved else {
            Self.autoRestoreOpenTabHandledForProfileId = profileId
            expectAtLaunch(.tree)
            return
        }

        Self.autoRestoreOpenTabHandledForProfileId = profileId
        LastActiveOpenTabStore.set(tab.id, profileId: profileId)
        lastActiveOpenTabIdForBar = tab.id
        if let paneWorkspace {
            if paneWorkspace.route == nil {
                paneWorkspace.open(NoteRoute(noteId: tab.noteId, title: tab.title, openTabId: tab.id))
                expectAtLaunch(.note(tab.noteId))
            } else {
                expectAtLaunch(.anyNote)
            }
            return
        }
        // Only push if we're not already showing a destination from this stack.
        if navigateToNote == nil, navigateToNoteForEdit == nil, drillDownTarget == nil, tabsBarNav == nil {
            // Under the launch cover the note is simply there when it lifts, without sliding in.
            var transaction = Transaction()
            transaction.disablesAnimations = LaunchCurtain.shared.isUp
            withTransaction(transaction) {
                tabsBarNav = NoteNavItem(noteId: tab.noteId, title: tab.title, openTabId: tab.id)
            }
            expectAtLaunch(.note(tab.noteId))
        } else {
            expectAtLaunch(.anyNote)
        }
    }

    /// Tells the launch cover where the launch lands; only the Notes tree's own root speaks for it, not pickers.
    private func expectAtLaunch(_ destination: LaunchDestination) {
        guard onPickParent == nil, parentNoteId == TriliumTreeConstants.rootNoteId else { return }
        LaunchCurtain.shared.expect(destination)
    }

    @ViewBuilder
    private func treeContent(_ vm: TreeViewModel) -> some View {
        if vm.isLoading && vm.rootChildren.isEmpty {
            loadingView
        } else if let error = vm.error, vm.rootChildren.isEmpty {
            connectionErrorView(vm: vm, error: error)
        } else {
            treeListView(vm)
        }
    }

    private var loadingView: some View {
        VStack(spacing: 16) {
            LaunchAppMark(size: 56)
            ProgressView()
            Text("Loading note tree…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(treeChromeBackground)
    }

    private func connectionErrorView(vm: TreeViewModel, error: String) -> some View {
        ContentUnavailableView {
            Label("Connection Error", systemImage: "wifi.exclamationmark")
        } description: {
            Text(error)
        } actions: {
            Button("Retry") {
                Task { await vm.loadTree() }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(treeChromeBackground)
    }

    @ViewBuilder
    private func treeListView(_ vm: TreeViewModel) -> some View {
        treeList(vm)
            .background(treeChromeBackground)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
            Text(error)
                .font(.caption)
                .lineLimit(1)
        }
        .foregroundStyle(.red)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .padding(.horizontal)
    }

    private var localTransferReceiveBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Receiving notes locally", comment: "Tree banner title"))
                    .font(.subheadline.weight(.semibold))
                Text(
                    String(
                        localized: "Nearby Trinote users can send you a note. Turn this off from ⋯ when you are done.",
                        comment: "Tree banner local receive help"
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.accentColor.opacity(0.08))
    }

    private func rootNotebookHeaderRow(viewModel vm: TreeViewModel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Hoisted, the title's place goes to the way back to every note.
                if hoistedRootNoteId != nil {
                    showAllNotesButton
                } else {
                    ScreenLargeTitleText(title: String(localized: "Notes", comment: "Root notebook screen title"))
                }
                if !appState.isOnline, vm.isFromCache {
                    Image(systemName: "icloud.slash")
                        .font(.headline)
                        .accessibilityLabel(String(localized: "Showing cached data", comment: "Offline cached data indicator"))
                }
            }
            Spacer(minLength: 0)
            // Placing at the top level means the whole tree's top: not offered while the picker shows a hoisted note.
            if let onPickParent, let rootPlacementButtonTitle, parentNoteId == TriliumTreeConstants.rootNoteId,
               hoistedRootNoteId == nil {
                pickerReturnToHoistButton
                Button {
                    onPickParent(
                        TriliumTreeConstants.rootNoteId,
                        String(localized: "Notes", comment: "Root notebook screen title"),
                        TriliumTreeConstants.rootBranchId
                    )
                } label: {
                    Text(rootPlacementButtonTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
            } else if !isSelectMode {
                pickerReturnToHoistButton
                // Only while something is open: with every root note closed there is nothing to collapse.
                if showCollapseAllButton, vm.canCollapseAll {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { vm.collapseEverything() }
                    } label: {
                        CollapseAllIcon()
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .transition(.opacity)
                    .accessibilityLabel(String(localized: "Collapse All", comment: "Tree: close every open branch"))
                }
                // Stays while hoisted, so another workspace (or All Notes) is one tap away.
                if showWorkspaceButton, onPickParent == nil, parentNoteId == TriliumTreeConstants.rootNoteId,
                   !workspaces.isEmpty {
                    Menu {
                        workspacePicker
                            .pickerStyle(.inline)
                    } label: {
                        Image(systemName: appState.hoistedNote == nil ? "square.stack.3d.up" : "square.stack.3d.up.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "Workspaces", comment: "Tree menu: hoist a #workspace note"))
                }
                // Not while hoisted: the hoisted note's own row (its "+" and long-press New Note) adds notes there.
                if hoistedRootNoteId == nil {
                    Button {
                        createSheetContext = CreateNoteSheetContext(parentNote: syntheticRootNoteItem(), viewModel: vm)
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "New top-level note", comment: "Toolbar add note"))
                }
            }
        }
    }

    /// "← Show all notes", in the header title's place while this tree shows a hoisted note. The Notes tree unhoists;
    /// a picker switches only itself.
    @ViewBuilder
    private var showAllNotesButton: some View {
        if hoistedRootNoteId != nil {
            Button {
                if onPickParent == nil {
                    appState.unhoist()
                } else {
                    setPickerShowsAllNotes(true)
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "arrow.left")
                        .fontWeight(.light)
                    Text(String(localized: "Show all notes", comment: "Tree header while a note is hoisted: leave it and show every note"))
                        .lineLimit(1)
                }
                .font(.body)
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
        }
    }

    /// A picker switched to All Notes while a note is hoisted: "← <hoisted note>" goes back to it.
    @ViewBuilder
    private var pickerReturnToHoistButton: some View {
        if onPickParent != nil, parentNoteId == TriliumTreeConstants.rootNoteId, pickerShowsAllNotes,
           let hoisted = appState.hoistedNote {
            Button {
                setPickerShowsAllNotes(false)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "arrow.left")
                        .fontWeight(.light)
                    Text(hoisted.title)
                        .lineLimit(1)
                }
                .font(.subheadline)
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: 180, alignment: .trailing)
            }
            .buttonStyle(.borderless)
        }
    }

    /// Where "new top-level note" flows put a note: the hoisted note while one is shown, else Trilium's `root`.
    private func syntheticRootNoteItem() -> NoteItem {
        if let hoisted = hoistedRootNoteId {
            if let note = viewModel?.treeParentNote, note.noteId == hoisted { return note }
            return NoteItem(
                noteId: hoisted,
                title: appState.hoistedNote?.title ?? "",
                type: .text,
                mime: "text/html",
                isProtected: false,
                dateCreated: "",
                dateModified: "",
                parentNoteIds: [],
                childNoteIds: [],
                parentBranchIds: [],
                childBranchIds: [],
                attributes: []
            )
        }
        return NoteItem(
            noteId: "root",
            title: String(localized: "Notes", comment: "Root notebook screen title"),
            type: .text,
            mime: "text/html",
            isProtected: false,
            dateCreated: "",
            dateModified: "",
            parentNoteIds: [],
            childNoteIds: [],
            parentBranchIds: [],
            childBranchIds: [],
            attributes: []
        )
    }

    private func openSharedImportNote(
        noteId: String,
        title: String,
        attachmentIdToInsert: String? = nil,
        attachmentTitleToInsert: String? = nil
    ) {
        viewModel?.reloadFromCache()
        let target = NoteEditTarget(
            noteId: noteId,
            title: title,
            attachmentIdToInsert: attachmentIdToInsert,
            attachmentTitleToInsert: attachmentTitleToInsert
        )
        if paneWorkspace != nil {
            openNoteForEdit(target)
            return
        }
        // Pop any open note / subtree / tab destination first. Setting `navigateToNoteForEdit`
        // while another destination is already pushed leaves the user on the old note.
        presentFromOutside {
            navigateToNoteForEdit = target
        }
    }

    /// Opens a note asked for from outside the app's screens (the Open Today's Journal Shortcut), in read mode, as
    /// the tree's Open Today's Journal Note does.
    private func openExternalNote(_ note: NoteNavItem) {
        if let paneWorkspace {
            paneWorkspace.open(NoteRoute(noteId: note.noteId, title: note.title, openTabId: note.openTabId))
            return
        }
        // As with shared imports: pop what's open first, or the user stays on the old note.
        presentFromOutside {
            tabsBarNav = note
        }
    }

    /// Pushes a note asked for from outside the tree's own rows once what's open is closed and the screen has
    /// settled. Such a request arrives while the app comes to the front and the Notes tab is brought forward (a
    /// widget, a control, a Shortcut), or as a sheet goes away; pushing in that same moment, or one turn after
    /// popping what was open while that pop still animates, could leave a blank page with no title and no buttons.
    /// So the app becomes active first, what's open closes without animating, and the push waits for both to land.
    private func presentFromOutside(_ push: @escaping @MainActor () -> Void) {
        outsideOpenTask?.cancel()
        outsideOpenTask = Task { @MainActor in
            var waited = 0
            while UIApplication.shared.applicationState != .active, waited < 30 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            guard !Task.isCancelled else { return }
            let hadExistingDestination = navigateToNote != nil
                || navigateToNoteForEdit != nil
                || drillDownTarget != nil
                || tabsBarNav != nil
            if hadExistingDestination {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    navigateToNote = nil
                    navigateToNoteForEdit = nil
                    drillDownTarget = nil
                    tabsBarNav = nil
                }
            }
            try? await Task.sleep(for: .milliseconds(hadExistingDestination ? 450 : 150))
            guard !Task.isCancelled else { return }
            push()
            outsideOpenTask = nil
        }
    }

    private func treeList(_ vm: TreeViewModel) -> some View {
        ScrollViewReader { proxy in
            List {
                if isLocalTransferUIHost, appState.localTransfer.receiveModeEnabled {
                    localTransferReceiveBanner
                }
                if let error = vm.error, !vm.rootChildren.isEmpty {
                    errorBanner(error)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.red.opacity(0.08))
                }
                // Its own view: progress ticks then redraw only this row, not the whole list.
                TreeSyncStatusRows(sync: appState.syncManager)
                if parentNoteId == "root", showsRootNotebookHeader {
                    rootNotebookHeaderRow(viewModel: vm)
                        .listRowInsets(ScreenLargeTitle.insets)
                        .listRowSeparator(.hidden)
                        .listRowBackground(treeBgColor ?? Color(.systemGroupedBackground))
                } else if parentNoteId == "root", onPickParent != nil, appState.hoistedNote != nil {
                    // Embedded pickers without the header still need a way out of the hoisted note.
                    HStack {
                        showAllNotesButton
                        pickerReturnToHoistButton
                        Spacer(minLength: 0)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(treeBgColor ?? Color(.systemGroupedBackground))
                }
                if let topNode = hoistedTopRowNode(vm) {
                    hoistedTopRow(topNode, vm: vm)
                        .id(Self.hoistedTopRowId)
                }
                // A folded hoisted top row hides everything under it.
                ForEach(vm.showsParentAsTopRow && vm.isTreeParentCollapsed ? [] : vm.visibleNodes) { flat in
                    treeNodeRow(flat: flat, vm: vm, favoriteNoteIds: favoriteNoteIds, onFavoriteChanged: loadFavoriteIds)
                        .id(flat.id)
                }
                .if(onPickParent == nil && !isSelectMode) { view in
                    view.onMove(perform: vm.handleMove)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, displayDensity.minimumRowHeight)
            .scrollContentBackground(.hidden)
            .refreshable { await refreshWithSync() }
            .background(treeChromeBackground)
            .onChange(of: pendingScrollBranchId) { _, branchId in
                guard let branchId else { return }
                // Rows are identified by their path of branch ids; scroll to the first row showing this branch.
                let rowId = vm.visibleNodes.first(where: { $0.node.branch.branchId == branchId })?.id ?? branchId
                // Jump in place after unanimated expand — animated scrollTo fights List restore and
                // reads as bottom → top → bottom.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(rowId, anchor: .center)
                }
                pendingScrollBranchId = nil
            }
        }
    }

    /// After popping a **note** destination, expands ancestors toward that note (or the active tab)
    /// and centers it. Not used when popping a nested tree — that should leave scroll/expand alone.
    private func revealPreviousNoteAfterPop(fallbackNoteId: String) {
        guard onPickParent == nil else { return }
        Task { @MainActor in
            // Destination swaps clear then push on the next turn; skip if something was pushed.
            await Task.yield()
            guard navigateToNote == nil,
                  navigateToNoteForEdit == nil,
                  tabsBarNav == nil,
                  drillDownTarget == nil
            else { return }

            let noteId = resolveNoteIdForTreeReveal(fallbackNoteId: fallbackNoteId)
            await revealNoteInTree(noteId, collapsingOthers: true)
        }
    }

    /// iPad split layout: highlights the note in the note pane, as Trilium's tree follows the active note.
    /// When its row isn't in the list yet (opened from search, a link, another tab…), expands its folders
    /// without closing others and scrolls to it.
    private func followPaneNote(_ noteId: String?) {
        guard paneWorkspace != nil else { return }
        guard let noteId else {
            highlightedNoteId = nil
            return
        }
        guard let vm = viewModel else { return }
        let rowsShown = !(vm.showsParentAsTopRow && vm.isTreeParentCollapsed)
        if (rowsShown && vm.visibleNodes.contains(where: { $0.node.note.noteId == noteId }))
            || (vm.showsParentAsTopRow && vm.treeParentNoteId == noteId) {
            highlightedNoteId = noteId
            return
        }
        Task { @MainActor in
            await revealNoteInTree(noteId, collapsingOthers: false)
        }
    }

    /// Expands ancestors toward `noteId`, highlights the deepest visible row on its path and centers it.
    private func revealNoteInTree(_ noteId: String, collapsingOthers: Bool) async {
        guard let vm = viewModel else { return }
        if vm.showsParentAsTopRow, noteId == vm.treeParentNoteId {
            highlightedNoteId = noteId
            await Task.yield()
            pendingScrollBranchId = Self.hoistedTopRowId
            return
        }
        if let target = await vm.expandAncestorsTowardNote(noteId, collapsingOthers: collapsingOthers) {
            highlightedNoteId = target.noteId
            // Let the list apply the unanimated expansion before scrolling.
            await Task.yield()
            pendingScrollBranchId = target.branchId
        } else {
            highlightedNoteId = nil
        }
    }

    private func resolveNoteIdForTreeReveal(fallbackNoteId: String) -> String {
        guard showNoteTabsBar, showsNoteTabsBarInset,
              let profileId = appState.activeProfile?.id
        else {
            return fallbackNoteId
        }
        let tabId = LastActiveOpenTabStore.get(profileId: profileId)
        guard !tabId.isEmpty,
              let tab = try? PersistenceManager.shared.fetchOpenNoteTab(id: tabId, serverProfileId: profileId)
        else {
            return fallbackNoteId
        }
        return tab.noteId
    }

    /// Defers past UIKit context-menu dismissal and cold-launch window timing (`TrinoteDeferredSystemShareSheet`).
    private func scheduleTreeShareSheet(url: URL) {
        TrinoteDeferredSystemShareSheet.schedulePresentation {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                treeShareSheetPayload = TreeShareSheetPayload(url: url)
            }
        }
    }

    /// A view model for this tree's current root (the hoisted note, when one applies), loaded.
    private func installViewModel() async {
        let vm = TreeViewModel(
            appState: appState,
            parentNoteId: treeRootNoteId,
            showsParentAsTopRow: hoistedRootNoteId != nil
        )
        applyCalendarTreePreference(to: vm)
        viewModel = vm
        await vm.loadTree()
        await refreshWorkspaces()
    }

    private func refreshWorkspaces() async {
        guard parentNoteId == TriliumTreeConstants.rootNoteId, onPickParent == nil else { return }
        workspaces = await HoistWorkspaces.load(appState: appState)
    }

    /// The ⋯ menu's Workspaces submenu.
    @ViewBuilder
    private var workspacesMenu: some View {
        if !workspaces.isEmpty || appState.hoistedNote != nil {
            workspacePicker
                .pickerStyle(.menu)
        }
    }

    /// Trilium's workspace switcher: All Notes, every `#workspace` note, and the hoisted note when it isn't one, with
    /// a checkmark on the current choice.
    private var workspacePicker: some View {
        let hoisted = appState.hoistedNote
        let choices = workspaces + (hoisted.map { note in
            workspaces.contains { $0.noteId == note.noteId } ? [] : [note]
        } ?? [])
        return Picker(
            selection: Binding(
                get: { appState.hoistedNoteId ?? "" },
                set: { noteId in
                    if noteId.isEmpty {
                        appState.unhoist()
                    } else if let choice = choices.first(where: { $0.noteId == noteId }) {
                        appState.hoist(noteId: choice.noteId, title: choice.title)
                    }
                }
            )
        ) {
            Text(String(localized: "All Notes", comment: "Tree header: leave the hoisted note and show every note"))
                .tag("")
            ForEach(choices, id: \.noteId) { choice in
                Text(choice.title).tag(choice.noteId)
            }
        } label: {
            Label(
                String(localized: "Workspaces", comment: "Tree menu: hoist a #workspace note"),
                systemImage: "square.stack.3d.up"
            )
        }
    }

    /// Parent/move pickers keep year/month/day notes visible so notes can still be filed under a day.
    private func applyCalendarTreePreference(to vm: TreeViewModel) {
        vm.hidesCalendarRootChildrenInTree = onPickParent == nil && hideCalendarChildNotesInTree
        // Trilium's "Hide child notes in tree"; pickers still show those children so they can be chosen.
        vm.hidesSubtreeHiddenChildren = onPickParent == nil
    }

    private func buildTreeNodeRow(node: TreeNode, depth: Int, vm: TreeViewModel, isHoistedTopRow: Bool = false) -> TreeNodeRow {
        let noteId = node.note.noteId
        return TreeNodeRow(
            node: node,
            depth: depth,
            viewModel: vm,
            resolvedTitleColor: resolvedTreeTitleColor(for: node.note),
            // The hoisted note can't be picked for a bulk delete (Trilium won't delete the hoisted note).
            isSelectMode: isSelectMode && !isHoistedTopRow,
            isSelected: selectedIds.contains(noteId),
            forceInlineExpand: isSelectMode,
            buttonHeight: displayDensity.rowButtonHeight,
            isHoistedTopRow: isHoistedTopRow,
            onSelect: { note, parentBranchId in
                if isSelectMode, isHoistedTopRow {
                    return
                } else if isSelectMode {
                    toggleNoteSelection(note.noteId)
                } else if let pick = onPickParent {
                    pick(note.noteId, note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive), parentBranchId)
                } else {
                    openNoteDetail(note, parentNoteId: node.branch.parentNoteId)
                }
            },
            onDrillDown: { noteId, title in
                drillDownTarget = SubTreeTarget(noteId: noteId, title: title)
            },
            onNewChild: (onPickParent == nil && showRowAddButton) ? { note in
                createSheetContext = CreateNoteSheetContext(parentNote: note, viewModel: vm)
            } : nil
        )
    }

    /// Tree menu's Duplicate Note: a note with sub-notes asks first (Include Sub-notes, off by default); the new
    /// note opens once the server has made it.
    private func duplicateNote(_ note: NoteItem, parentNoteId: String, vm: TreeViewModel) {
        let perform: @MainActor (Bool) -> Void = { withChildren in
            Task { @MainActor in
                if let newNote = await vm.duplicateNote(
                    sourceNoteId: note.noteId,
                    parentNoteId: parentNoteId,
                    withChildren: withChildren
                ) {
                    openNoteDetail(newNote)
                }
            }
        }
        guard DuplicateNoteRequest.asksAboutSubNotes(note, serverAppInfo: appState.serverAppInfo) else {
            perform(true)
            return
        }
        DuplicateNoteRequest.present {
            duplicateNoteRequest = DuplicateNoteRequest(
                noteTitle: note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive),
                perform: perform
            )
        }
    }

    private func treeRowContextMenuModel(
        node: TreeNode,
        vm: TreeViewModel,
        isFav: Bool,
        onFavoriteChanged: @escaping () -> Void,
        isHoistedTopRow: Bool = false
    ) -> TreeListRowContextMenuModel {
        return TreeListRowContextMenuModel(
            note: node.note,
            vm: vm,
            isFavorite: isFav,
            isRootRow: node.note.noteId == "root",
            client: appState.client,
            onNewNote: {
                createSheetContext = CreateNoteSheetContext(parentNote: node.note, viewModel: vm)
            },
            onDuplicate: {
                duplicateNote(node.note, parentNoteId: node.branch.parentNoteId, vm: vm)
            },
            onFavoriteToggle: {
                toggleFavorite(node.note, isFav: isFav, onFavoriteChanged: onFavoriteChanged)
            },
            onDelete: {
                ProtectedDeleteGuard.requestDelete(
                    noteIds: [node.note.noteId],
                    appState: appState,
                    request: $protectedDeleteRequest
                ) {
                    eraseNotesOnDelete = false
                    noteToDelete = (node.note, vm)
                }
            },
            onPresentShareSheet: { scheduleTreeShareSheet(url: $0) },
            onSharingError: { treeSharingError = $0 },
            onShareLocally: {
                shareLocallySheetContext = ShareLocallySheetContext(note: node.note)
            },
            onCopyToAnotherInstance: {
                copyToInstanceSheetContext = CopyToInstanceSheetContext(note: node.note)
            },
            showsCopyToAnotherInstance: CrossInstanceCopyAvailability.shouldShowMenuItem(
                noteId: node.note.noteId
            ),
            onMove: {
                moveNoteSheetContext = MoveNoteSheetContext(
                    sourceBranchId: node.branch.branchId,
                    sourceNoteId: node.note.noteId,
                    sourceTitle: node.displayTitle(protectedSessionActive: appState.protectedSessionActive),
                    oldParentNoteId: node.branch.parentNoteId
                )
            },
            onOpenInNewTab: paneWorkspace != nil && showNoteTabsBar
                ? { openNoteInNewTab(node.note) }
                : nil,
            onHoist: (isHoistedTopRow || node.note.type == .search) ? nil : {
                appState.hoist(
                    noteId: node.note.noteId,
                    title: node.note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
                )
            },
            isHoistedTopRow: isHoistedTopRow,
            onShowAllNotes: isHoistedTopRow ? { appState.unhoist() } : nil,
            previewBackgroundColor: treeBgColor.map { UIColor($0) } ?? .systemBackground,
            subtreeProtection: SubtreeProtection.canChange(noteId: node.note.noteId)
                ? (appState.isOnline && appState.client != nil
                    ? .available(protect: !node.note.isProtected)
                    : .needsConnection)
                : nil,
            onChangeSubtreeProtection: {
                treeSubtreeProtectionPassword = ""
                pendingTreeSubtreeProtection = TreeSubtreeProtectionRequest(
                    noteId: node.note.noteId,
                    protect: !node.note.isProtected
                )
            },
            onSetReminder: appState.supportsNotifications && SubtreeProtection.canChange(noteId: node.note.noteId) ? {
                remindersSheetContext = RemindersSheetContext(
                    noteId: node.note.noteId,
                    title: node.displayTitle(protectedSessionActive: appState.protectedSessionActive)
                )
            } : nil,
            canSetReminder: appState.isOnline,
            onSetArchived: SubtreeProtection.canChange(noteId: node.note.noteId) ? { isArchived in
                setArchived(isArchived, noteId: node.note.noteId)
            } : nil,
            canSetArchived: appState.isOnline,
            onExport: !showsImportExport || NoteExportFormat.formats(for: node.note, serverInfo: appState.serverAppInfo).isEmpty ? nil : {
                exportRequest = NoteExportRequest(note: node.note, branchId: node.branch.branchId)
            },
            onImport: !showsImportExport || node.note.type == .search ? nil : {
                importRequest = NoteImportRequest(parent: node.note)
            }
        )
    }

    /// The hoisted note as the tree's single top row (Trilium style): from the server or cache, else the hoist's
    /// remembered title until the note loads.
    private func hoistedTopRowNode(_ vm: TreeViewModel) -> TreeNode? {
        guard vm.showsParentAsTopRow else { return nil }
        let note = vm.treeParentNote ?? NoteItem(
            noteId: vm.treeParentNoteId,
            title: appState.hoistedNote?.title ?? "",
            type: .text,
            mime: "text/html",
            isProtected: false,
            dateCreated: "",
            dateModified: "",
            parentNoteIds: [],
            childNoteIds: [],
            parentBranchIds: [],
            childBranchIds: [],
            attributes: []
        )
        let branch = BranchItem(
            branchId: note.parentBranchIds.first ?? Self.hoistedTopRowId,
            noteId: note.noteId,
            parentNoteId: note.parentNoteIds.first ?? TriliumTreeConstants.rootNoteId,
            prefix: nil,
            notePosition: 0,
            isExpanded: true
        )
        return TreeNode(branch: branch, note: note, children: [])
    }

    private func hoistedTopRow(_ node: TreeNode, vm: TreeViewModel) -> some View {
        let isFav = favoriteNoteIds.contains(node.note.noteId)
        let isHighlighted = highlightCurrentNoteInTree && highlightedNoteId == node.note.noteId
        let row = buildTreeNodeRow(node: node, depth: 0, vm: vm, isHoistedTopRow: true)
        return Group {
            if onPickParent == nil, !isSelectMode {
                TreeListRowUIKitContextMenu(
                    model: treeRowContextMenuModel(
                        node: node,
                        vm: vm,
                        isFav: isFav,
                        onFavoriteChanged: loadFavoriteIds,
                        isHoistedTopRow: true
                    )
                ) {
                    row
                }
            } else {
                row
            }
        }
        .listRowInsets(EdgeInsets(
            top: displayDensity.rowVerticalInset,
            leading: 16,
            bottom: displayDensity.rowVerticalInset,
            trailing: 16
        ))
        .listRowBackground(treeRowBackground(isHighlighted: isHighlighted))
        .listRowSeparator(displayDensity.showsSeparators ? .automatic : .hidden)
        .listRowSeparatorTint(Color(.separator))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private func treeNodeRow(flat: FlatTreeNode, vm: TreeViewModel, favoriteNoteIds: Set<String>, onFavoriteChanged: @escaping () -> Void) -> some View {
        // Under a hoisted top row everything sits one level deeper, so deep folders open on their own page sooner.
        let depth = flat.depth + (vm.showsParentAsTopRow ? 1 : 0)
        let leading = CGFloat(depth) * 20 + 16
        let isFav = favoriteNoteIds.contains(flat.node.note.noteId)
        let isHighlighted = highlightCurrentNoteInTree
            && highlightedNoteId == flat.node.note.noteId
        let row = buildTreeNodeRow(node: flat.node, depth: depth, vm: vm)

        return Group {
            if onPickParent == nil, !isSelectMode {
                TreeListRowUIKitContextMenu(
                    model: treeRowContextMenuModel(node: flat.node, vm: vm, isFav: isFav, onFavoriteChanged: onFavoriteChanged)
                ) {
                    row
                }
            } else {
                row
            }
        }
        // iPad: a row dragged out of the tree into the editor becomes a link to the note. `itemProvider` (not
        // `onDrag`) keeps the List's own drag-to-reorder working.
        .if(paneWorkspace != nil && !isSelectMode && flat.node.note.noteId != TriliumTreeConstants.rootNoteId) { view in
            view.itemProvider { treeNoteDrag(for: flat).itemProvider() }
        }
        .listRowInsets(EdgeInsets(
            top: displayDensity.rowVerticalInset,
            leading: leading,
            bottom: displayDensity.rowVerticalInset,
            trailing: 16
        ))
        .listRowBackground(treeRowBackground(isHighlighted: isHighlighted))
        .listRowSeparator(displayDensity.showsSeparators ? .automatic : .hidden)
        .listRowSeparatorTint(Color(.separator))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private func treeNoteDrag(for flat: FlatTreeNode) -> TreeNoteDrag {
        TreeNoteDrag(
            noteId: flat.node.note.noteId,
            branchId: flat.node.branch.branchId,
            parentNoteId: flat.node.branch.parentNoteId,
            title: flat.node.displayTitle(protectedSessionActive: appState.protectedSessionActive)
        )
    }

    private func treeRowBackground(isHighlighted: Bool) -> some View {
        ZStack {
            treeBgColor ?? Color(.systemBackground)
            if isHighlighted {
                if let treeSelectedNoteColor {
                    treeSelectedNoteColor
                } else {
                    Color.accentColor.opacity(0.12)
                }
            }
        }
    }
}

@MainActor
extension TreeViewModel {
    /// Handles List row reordering (any depth; see `reorderNodes`).
    func handleMove(_ source: IndexSet, _ destination: Int) {
        reorderNodes(from: source, to: destination)
    }
}

// MARK: - Tree Node Row

struct TreeNodeRow: View {
    /// Reserves space so share/clone badges do not change row intrinsic size when they appear (avoids `List` self-sizing jumps).
    private static let badgeTrayWidth: CGFloat = 40
    private static let badgeTrayHeight: CGFloat = 18

    @Environment(AppState.self) private var appState

    let node: TreeNode
    let depth: Int
    let viewModel: TreeViewModel
    var resolvedTitleColor: Color
    var isSelectMode: Bool = false
    var isSelected: Bool = false
    /// When true, expand/collapse inline even past `TriliumTreeConstants.maxInlineDepth` (used by tree multi-select).
    var forceInlineExpand: Bool = false
    /// Height of the chevron and + buttons, which set the row's height (`TreeDisplayDensity.rowButtonHeight`).
    var buttonHeight: CGFloat = TreeDisplayDensity.relaxed.rowButtonHeight
    /// The hoisted note's top row: its chevron folds or opens the whole tree under it.
    var isHoistedTopRow: Bool = false
    let onSelect: (NoteItem, String) -> Void
    let onDrillDown: (String, String) -> Void
    /// Set to show a "+" at the row's trailing edge that makes a child of this note (Trilium's hover button);
    /// nil keeps the plain chevron.
    var onNewChild: ((NoteItem) -> Void)? = nil

    /// iPad pointer over the row: the "+" shows only then, as on desktop.
    @State private var isHovering = false

    private var isExpanded: Bool { node.children != nil }
    private var shouldDrillDown: Bool { !forceInlineExpand && depth >= TriliumTreeConstants.maxInlineDepth }
    private var titleForegroundColor: Color {
        if node.note.isProtected, !appState.protectedSessionActive { return .secondary }
        return resolvedTitleColor
    }

    var body: some View {
        HStack(spacing: 0) {
            if isSelectMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.body)
                    .frame(width: 28, alignment: .leading)
                    .accessibilityHidden(true)
            }

            expandChevron

            noteLabel

            trailingAccessory
        }
        .onHover { isHovering = $0 }
        .onAppear { if appState.serverIsV0109 { appState.notificationCenter.treeIcons.show(node.note.noteId) } }
    }

    /// The "+" that makes a child note: always on iPhone, on pointer hover on iPad (the chevron until then).
    @ViewBuilder
    private var trailingAccessory: some View {
        if let onNewChild, !isSelectMode {
            if UIDevice.current.userInterfaceIdiom != .pad || isHovering {
                Button {
                    onNewChild(node.note)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .frame(width: 32, height: buttonHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "New Note", comment: "Tree row: make a child note"))
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.quaternary)
                    .frame(width: 32, height: buttonHeight)
            }
        }
    }

    @ViewBuilder
    private var expandChevron: some View {
        if isHoistedTopRow {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { viewModel.isTreeParentCollapsed.toggle() }
            } label: {
                Image(systemName: viewModel.isTreeParentCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: buttonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(
                viewModel.isTreeParentCollapsed
                    ? String(localized: "Expand", comment: "Notes tree: show the sub-notes")
                    : String(localized: "Collapse", comment: "Notes tree: hide the sub-notes")
            )
        } else if viewModel.showsExpandChevron(for: node.note) {
            Button {
                if shouldDrillDown {
                    onDrillDown(node.note.noteId, node.displayTitle(protectedSessionActive: appState.protectedSessionActive))
                } else {
                    Task { await viewModel.toggleExpand(node) }
                }
            } label: {
                Group {
                    if node.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else if shouldDrillDown {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 32, height: buttonHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(
                shouldDrillDown
                    ? String(localized: "Open sub-notes", comment: "Notes tree: open a deep note's sub-notes on their own")
                    : (isExpanded
                        ? String(localized: "Collapse", comment: "Notes tree: hide the sub-notes")
                        : String(localized: "Expand", comment: "Notes tree: show the sub-notes"))
            )
        } else {
            Spacer()
                .frame(width: 32)
        }
    }

    private var displayTitle: String {
        node.displayTitle(protectedSessionActive: appState.protectedSessionActive)
    }

    private var noteLabel: some View {
        Button {
            onSelect(node.note, node.branch.branchId)
        } label: {
            HStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    NoteIconView(
                        iconClass: viewModel.effectiveIconClass(for: node.note),
                        fallbackNoteType: node.note.iconFallbackNoteType,
                        size: .compact,
                        foregroundStyle: titleForegroundColor
                    )
                    .frame(width: 20)
                    .accessibilityHidden(true)

                    if node.note.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                            .offset(x: 4, y: 2)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(displayTitle)
                        .font(.body)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(titleForegroundColor)
                }

                // Children hidden by "Hide child notes in tree": their count, as Trilium's tree shows it.
                if viewModel.isSubtreeHidden(node.note) {
                    Text("\(node.note.childNoteIds.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .accessibilityLabel(String(
                            format: String(localized: "%lld hidden child notes", comment: "Tree row: children hidden by Hide child notes in tree"),
                            node.note.childNoteIds.count
                        ))
                }

                if node.note.hasOwnArchivedLabel {
                    Image(systemName: "archivebox")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "Archived", comment: "Tree row: the note is archived"))
                }

                if let status = appState.notificationCenter.treeIcons.statuses[node.note.noteId] {
                    TreeReminderIcon(status: status)
                }

                Spacer()

                Group {
                    if node.note.isSharedWithMultipleTreePlacements {
                        HStack(spacing: 4) {
                            Image(systemName: "scale.3d")
                                .font(.caption2)
                                .foregroundStyle(Color.green)
                                .accessibilityLabel(String(localized: "Shared note", comment: "Tree row: note has public share link"))
                            Image(systemName: "arrow.triangle.branch")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .accessibilityLabel(String(localized: "Cloned note", comment: "Tree row: note has multiple parents"))
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        HStack(spacing: 4) {
                            if node.note.showsSharingBadge {
                                Image(systemName: "scale.3d")
                                    .font(.caption2)
                                    .foregroundStyle(Color.green)
                                    .accessibilityLabel(String(localized: "Shared note", comment: "Tree row: note has public share link"))
                            } else if node.note.showsMultiCloneBadge {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .accessibilityLabel(String(localized: "Cloned note", comment: "Tree row: note has multiple parents"))
                            }
                        }
                    }
                }
                .frame(width: Self.badgeTrayWidth, height: Self.badgeTrayHeight, alignment: .center)

                // The chevron lives here only without the "+" (see `trailingAccessory`).
                if !isSelectMode, onNewChild == nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.quaternary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverEffect(.highlight)
        .accessibilityLabel(
            Text(verbatim: isSelectMode
                ? "\(displayTitle), \(isSelected ? String(localized: "selected", comment: "VoiceOver: state of a note in the list") : String(localized: "not selected", comment: "VoiceOver: state of a note in the list"))"
                : "\(displayTitle), \(String(localized: "\(node.note.uiNoteTypeDisplayName) Note", comment: "A note of a type, such as Text Note"))")
        )
    }
}

/// Trilium's reminder icon beside a title: red once it is due, orange while it is snoozed.
private struct TreeReminderIcon: View {
    let status: ReminderNoteStatus

    var body: some View {
        Image(systemName: "alarm")
            .font(.caption2)
            .foregroundStyle(style)
            .accessibilityLabel(status.text)
    }

    private var style: AnyShapeStyle {
        switch status.status {
        case "due": AnyShapeStyle(.red)
        case "snoozed": AnyShapeStyle(.orange)
        case "dismissed": AnyShapeStyle(.quaternary)
        default: AnyShapeStyle(.secondary)
        }
    }
}

// MARK: - Create Child Note Sheet (from Tree)

private struct CreateChildNoteFromTreeSheet: View {
    let parentNote: NoteItem
    let viewModel: TreeViewModel
    let onDismiss: () -> Void
    var onNoteCreated: ((String, String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var newNoteTitle = ""
    @State private var newNoteKind: NewNoteKind = .text
    @State private var isCreating = false
    @State private var templateChoice = NewNoteTemplateChoice()

    private var supportsSpreadsheetNoteType: Bool {
        TriliumServerCompatibility.supportsSpreadsheetNotes(appState.serverAppInfo)
    }

    private var supportsKanbanNoteType: Bool {
        TriliumServerCompatibility.supportsKanbanNotes(appState.serverAppInfo)
    }

    private var supportsPresentationNoteType: Bool {
        TriliumServerCompatibility.supportsPresentationNotes(appState.serverAppInfo)
    }

    var body: some View {
        NavigationStack {
            Form {
                // A template may send the note elsewhere, so the notice follows where it really goes.
                if templateChoice.parentNoteId(defaultParentNoteId: parentNote.noteId) == TriliumTreeConstants.rootNoteId {
                    RootNoteNotice()
                }

                TextField(
                    String(localized: "Note Title (leave blank for default)", comment: "New note from tree"),
                    text: $newNoteTitle
                )
                    .textInputAutocapitalization(.sentences)

                if templateChoice.template == nil {
                    NewNoteTypePicker(
                        selection: $newNoteKind,
                        supportsSpreadsheet: supportsSpreadsheetNoteType,
                        supportsKanban: supportsKanbanNoteType,
                        supportsPresentation: supportsPresentationNoteType,
                        supportsAIChat: appState.showsAIEntryPoints,
                        supportsDashboard: TriliumServerCompatibility.supportsDashboardView(appState.serverAppInfo),
                        supportsTasks: TriliumServerCompatibility.usesV0109(appState.serverAppInfo),
                        supportsHandwriting: TriliumServerCompatibility.supportsHandwriting(appState.serverAppInfo)
                    )
                    if newNoteKind == .type(.code) {
                        NewNoteCodeLanguageRow()
                    }
                }

                NewNoteTemplateSection(choice: $templateChoice)
            }

            .navigationTitle(String(localized: "New Note", comment: "New child sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "New note sheet")) {
                        onDismiss()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Create", comment: "New note sheet")) {
                        Task { await createAndDismiss() }
                    }
                    .disabled(isCreating)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func createAndDismiss() async {
        isCreating = true
        defer { isCreating = false }

        let title = NoteCreationTitle.resolved(from: newNoteTitle)
        let noteId: String?
        if let template = templateChoice.template {
            noteId = await viewModel.createNoteFromTemplate(
                template,
                parentNoteId: templateChoice.parentNoteId(defaultParentNoteId: parentNote.noteId),
                title: newNoteTitle
            )
            let clones = templateChoice.cloneParentNoteIds
            if let noteId, !clones.isEmpty {
                Task { await NoteTemplates.cloneNewNote(noteId, into: clones, appState: appState) }
            }
        } else {
            noteId = await viewModel.createChildNote(
                parentNoteId: parentNote.noteId,
                title: title,
                kind: newNoteKind
            )
        }
        onDismiss()
        dismiss()
        if let noteId {
            onNoteCreated?(noteId, title)
        }
    }
}

/// Applies tree-local navigation titles without clearing an embedded picker sheet title at root.
private struct TreeNavigationTitleModifier: ViewModifier {
    let parentNoteId: String
    let parentTitle: String
    let showsRootNotebookHeader: Bool

    func body(content: Content) -> some View {
        if parentNoteId == "root", !showsRootNotebookHeader {
            content
        } else {
            content
                .navigationTitle(parentNoteId == "root" ? "" : parentTitle)
                .toolbarTitleDisplayMode(parentNoteId == "root" ? .inline : .automatic)
        }
    }
}

/// Spinning sync arrow in the nav bar while `SyncManager` is syncing (replaces the former blue list banner).
private struct SyncToolbarIcon: View {
    let isSyncing: Bool

    var body: some View {
        if isSyncing {
            TimelineView(.animation(minimumInterval: 1 / 45.0, paused: false)) { context in
                Image(systemName: "arrow.trianglehead.2.clockwise")
                    .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate * 320))
            }
        } else {
            Image(systemName: "arrow.trianglehead.2.clockwise")
        }
    }
}

#Preview {
    NavigationStack {
        TreeView()
    }
    .environment(AppState())
    .modelContainer(PersistenceManager.shared.container)
}

/// The tree's sync banner and progress bars. A separate view so only it reads `SyncManager`'s progress, and a progress
/// tick redraws this row instead of every tree row.
private struct TreeSyncStatusRows: View {
    let sync: SyncManager

    var body: some View {
        if sync.isSyncing, !sync.hasCompletedFullSync {
            fullSyncBanner
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.accentColor.opacity(0.08))
        } else if sync.showsIncrementalProgress {
            syncProgressBar(
                title: sync.phase == .downloadingContent
                    ? String(localized: "Downloading notes", comment: "Tree sync progress: note bodies")
                    : String(localized: "Syncing changes", comment: "Tree sync progress: entity changes"),
                done: sync.syncedNoteCount,
                total: sync.totalNoteCount,
                fraction: sync.syncProgress
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.accentColor.opacity(0.06))
        } else if sync.hasCompletedFullSync, let server = sync.serverPullProgress {
            syncProgressBar(
                title: String(localized: "Server is syncing", comment: "Tree progress: the server pulls from its own sync server"),
                done: server.pulled,
                total: server.total,
                fraction: server.fraction
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.accentColor.opacity(0.06))
        }
    }

    private var fullSyncBanner: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(fullSyncPhaseLabel)
                        .font(.subheadline.weight(.medium))
                    Text("Please keep the app open while syncing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if sync.totalNoteCount > 0 {
                    Text("\(sync.syncedNoteCount)/\(sync.totalNoteCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if sync.totalNoteCount > 0 {
                ProgressView(value: sync.syncProgress)
                    .tint(.accentColor)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    /// Slim bar for a large quick sync (or the server's own sync); small ones keep to the toolbar spinner.
    private func syncProgressBar(title: String, done: Int, total: Int, fraction: Double) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(String(
                    format: String(localized: "%1$@ of %2$@", comment: "Tree sync progress count"),
                    done.formatted(),
                    total.formatted()
                ))
                .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.secondary)
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(.accentColor)
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var fullSyncPhaseLabel: String {
        switch sync.phase {
        case .walkingTree:       String(localized: "Building note tree…", comment: "Full sync phase")
        case .downloadingContent: String(localized: "Downloading notes…", comment: "Full sync phase")
        case .cleaningUp:        String(localized: "Finishing up…", comment: "Full sync phase")
        default:                 String(localized: "Syncing…", comment: "Full sync phase")
        }
    }
}

/// Two chevrons pointing at each other (SF Symbols has none), sized to sit beside the root header's "+".
private struct CollapseAllIcon: View {
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "chevron.down")
            Image(systemName: "chevron.up")
        }
        .font(.system(size: 11, weight: .bold))
        .frame(width: 22)
        // Non-text views align by their bottom in a baseline stack; lift it to sit level with the "+".
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
    }
}
