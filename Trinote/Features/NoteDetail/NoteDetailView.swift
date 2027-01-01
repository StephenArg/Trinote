import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Which ⋯ menu command to mirror on the trailing toolbar; stored in `UserDefaults` via `@AppStorage`.

/// Tracked ⋯ menu actions mirrored on the trailing toolbar (delete, edit, rename, and cancel editing are never tracked).
private enum NoteDetailToolbarQuickAction: String, CaseIterable {
    case cancelEditing
    /// From an editor the note opened in (Open Notes in the Editor) to its reading view.
    case readingView
    case newChild
    case duplicate
    case noteDetails
    case favorite
    case findOnPage
    /// Runs a script note (the Run button).
    case run
}

/// Tabs of the iPad note inspector (Trilium's right pane).
private enum NoteInspectorTab: String {
    case contents
    case info
}

private enum EditorFullscreenCover: String, Identifiable {
    case photoLibrary
    case camera
    var id: String { rawValue }
}

private struct NoteDetailShareURLSheetItem: Identifiable {
    let id = UUID()
    let url: URL
}

private enum AttributesSheetKind: String, Identifiable {
    case attributes, reminders, export, map
    var id: String { rawValue }
}

private struct MoveNoteDetailConfirm {
    let targetParentNoteId: String
    let targetTitle: String
    let targetParentBranchId: String
}

private struct NoteEditTarget: Hashable {
    let noteId: String
    let title: String
}

/// Where leaving the editor leads: the note's reading view, or away from the note, when its editor is what it opens in.
private enum EditorExit {
    case readingView
    case note
}

/// A note that opens in its editor (Open Notes in the Editor), while it comes on screen.
private enum EditorOpening {
    /// Not opening by itself, or done.
    case none
    /// Opens as soon as the note is here.
    case waiting
    /// Opened with what the device had; the server's answer may still turn it into a note that opens for reading.
    case opened
}

private struct EditorAttachmentRenameContext {
    let attachmentId: String
    let nodePos: Int
    let fileExtension: String
}

struct NoteDetailView: View {
    let noteId: String
    let title: String
    /// Populated when opening from the tree so sub-notes match expanded in-memory children offline.
    var seedChildSummaries: [ChildNoteSummary]? = nil
    var startInEditMode: Bool = false
    /// When set (e.g. from search), opens find-on-page after content loads and jumps to this 1-based match.
    var pendingFindQuery: String? = nil
    var pendingFindMatchIndex: Int? = nil
    /// When set (e.g. open tabs bar), which `OpenNoteTab` row to restore scroll for.
    var openTabId: String? = nil
    /// When `true` (default), the **last active** open tab (or a chosen row) is retargeted to the note you navigated to from the tree, search, etc. Set `false` for pushed in-note link destinations so the tab strip is not remapped.
    var retargetActiveOpenTab: Bool = true
    /// Share-import file attachment to insert once the rich-text editor is ready (toolbar-equivalent chip).
    var attachmentIdToInsert: String? = nil
    var attachmentTitleToInsert: String? = nil
    /// Set only for the root note of the iPad note pane, which has nothing to go back to: closing asks the
    /// pane to show another note (the parent after a delete) or none. Otherwise the note dismisses itself.
    var onClose: ((NoteRoute?) -> Void)? = nil

    init(
        noteId: String,
        title: String,
        seedChildSummaries: [ChildNoteSummary]? = nil,
        startInEditMode: Bool = false,
        pendingFindQuery: String? = nil,
        pendingFindMatchIndex: Int? = nil,
        openTabId: String? = nil,
        retargetActiveOpenTab: Bool = true,
        attachmentIdToInsert: String? = nil,
        attachmentTitleToInsert: String? = nil,
        siblingParentNoteId: String? = nil,
        onClose: ((NoteRoute?) -> Void)? = nil
    ) {
        self.noteId = noteId
        self.title = title
        self.seedChildSummaries = seedChildSummaries
        self.startInEditMode = startInEditMode
        self.pendingFindQuery = pendingFindQuery
        self.pendingFindMatchIndex = pendingFindMatchIndex
        self.openTabId = openTabId
        self.retargetActiveOpenTab = retargetActiveOpenTab
        self.attachmentIdToInsert = attachmentIdToInsert
        self.attachmentTitleToInsert = attachmentTitleToInsert
        self.onClose = onClose
        _activeNoteId = State(initialValue: noteId)
        _activeOpenTabId = State(initialValue: openTabId)
        _siblingParentNoteId = State(initialValue: siblingParentNoteId)

        if let aid = attachmentIdToInsert, !aid.isEmpty {
            let titleForInsert = (attachmentTitleToInsert?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? attachmentTitleToInsert!
                : "attachment"
            _attachmentToInsert = State(initialValue: EditorAttachmentInsert(
                noteId: noteId,
                attachmentId: aid,
                title: titleForInsert
            ))
        }

        // Seed scroll restoration before the first read-only render (avoids top-then-jump on launch / tab bar).
        if let id = openTabId, let f = OpenTabSessionStore.readReadScrollFraction(for: id) {
            let offset = OpenTabSessionStore.readReadScrollOffset(for: id)
            _scrollTracking = State(initialValue: ReadOnlyScrollTracking(fraction: f, offset: offset))
            _readOnlyScrollFractionPendingRestore = State(initialValue: f)
            _readOnlyScrollOffsetPendingRestore = State(initialValue: offset.map { PendingReadScrollOffset(fraction: f, offset: $0) })
            _isReadOnlyScrollRevealPending = State(initialValue: f > Self.readOnlyScrollRevealMaskThreshold)
            _lastAppliedReadScrollTabId = State(initialValue: id)
        } else {
            _lastAppliedReadScrollTabId = State(initialValue: openTabId)
        }
    }

    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.noteWorkspace) private var noteWorkspace
    @Environment(\.opensNotesOnNotesTab) private var opensNotesOnNotesTab
    @State private var activeNoteId: String
    @State private var viewModel: NoteDetailViewModel?
    @State private var navigateToNoteId: String?
    /// The AI chat sheet of a text or code note (toolbar sparkles, ⋯ → Chat with AI).
    @State private var showNoteAIChat = false
    @State private var navigateToNoteForEdit: NoteEditTarget?

    // Inline image insertion state
    @State private var showEditorImageSourceDialog = false
    @State private var editorFullscreenCover: EditorFullscreenCover?
    @State private var showEditorFilePicker = false
    @State private var imageToInsert: String?
    @State private var attachmentToInsert: EditorAttachmentInsert?
    @State private var attachmentRenameContext: EditorAttachmentRenameContext?
    /// Edit States from a to-do item's state menu.
    @State private var showTaskStatesSettings = false
    @State private var attachmentRenameBasename = ""
    @State private var pendingAttachmentUpload: PendingAttachmentUpload?
    @State private var pendingAttachmentUploadBasename = ""
    @State private var showDeleteAllAttachmentsConfirm = false
    @State private var protectedDocumentPassword = ""
    @State private var favoriteNoteIds: Set<String> = []
    @State private var findControl = FindOnPageControl()
    @State private var findDeepLinkConsumed = false
    @State private var noteDetailShareURLSheetItem: NoteDetailShareURLSheetItem?
    /// The refused-upload notice beside the title (issue #48).
    @State private var showUploadRefusal = false
    @State private var showMoveParentPicker = false
    @State private var showAppearancePicker = false
    @State private var showNoteTypePicker = false
    @State private var showConvertToHandwritingConfirm = false
    /// How many elements the canvas just converted to handwriting left out, when any were.
    @State private var handwritingConversionSkipped: Int?
    /// Protect (true) or Unprotect (false) Subtree waiting for confirmation in its alert.
    @State private var pendingSubtreeProtection: Bool?
    /// A delete waiting for protected notes to be unlocked (issue #44).
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?
    /// The document password typed in that alert while the protected session is closed.
    @State private var subtreeProtectionPassword = ""
    @State private var attributesSheet: AttributesSheetKind?
    @State private var showShareLocally = false
    @State private var showCopyToInstance = false
    @State private var duplicateNoteRequest: DuplicateNoteRequest?
    @State private var showNoteOverflowMenu = false
    @State private var showCalendarJournalSettings = false
    @State private var eraseNotesOnDelete = false
    @State private var moveNoteDetailConfirm: MoveNoteDetailConfirm?
    /// Last note menu action repeated on the trailing toolbar (persists across notes and launches).
    @AppStorage("noteDetailLastToolbarMenuAction") private var lastToolbarQuickActionRaw: String = NoteDetailToolbarQuickAction.noteDetails.rawValue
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
    @AppStorage("useCustomTreeColors") private var useCustomTreeColors: Bool = false
    @AppStorage("useTriliumNoteColors") private var useTriliumNoteColors: Bool = true
    @AppStorage("treeLightTextColor") private var treeLightTextColor: String = "#1c1c1e"
    @AppStorage("treeDarkTextColor") private var treeDarkTextColor: String = "#e5e5e7"
    /// When `true`, hide the floating edit FAB and instead require a 1.5-second hold on the read-only view to start editing. Mirrors `SettingsView`'s toggle of the same key.
    @AppStorage("noteEditorLongPressToEdit") private var noteEditorLongPressToEdit: Bool = false
    /// When `true`, Image–Code block tools appear in a top toolbar below the nav header instead of the bottom bar.
    @AppStorage("noteEditorInsertToolsAtTop") private var noteEditorInsertToolsAtTop: Bool = true
    @AppStorage("markdownEditorViewMode") private var markdownEditorModeRaw = MarkdownViewMode.source.rawValue
    @AppStorage(NoteContentWidth.storageKey) private var noteMaxContentWidth: Int = 0
    /// Journal day notes: “Notes edited on that day” pill row starts collapsed.
    @AppStorage("journalNotesEditedOnDayExpanded") private var notesEditedOnDayExpanded: Bool = false
    @State private var activeOpenTabId: String?
    @State private var openNoteTabListNonEmpty: Bool = false
    /// Identifies this screen as `NoteWorkspace.visibleNoteInstanceId` so iPad keyboard commands reach
    /// only the note on screen.
    @State private var paneInstanceId = UUID()
    /// iPad note inspector (Trilium's right pane). Stays open across notes and launches, like Trilium's.
    @AppStorage("noteInspectorVisible") private var showsNoteInspector = false
    @AppStorage("noteInspectorTab") private var noteInspectorTabRaw = NoteInspectorTab.contents.rawValue
    /// Headings of the note on screen, for the inspector's table of contents.
    @State private var tocHeadings: [NoteHeading] = []
    @State private var showTableOfContents = false
    /// A file is being dragged over the note (iPad layout); dropping it adds an attachment.
    @State private var isFileDropTargeted = false
    @State private var isTabBarReordering = false
    /// The handwriting shown for reading is zoomed in.
    @State private var isHandwritingZoomed = false

    private var persistedLastActiveOpenTabId: String {
        LastActiveOpenTabStore.get(profileId: appState.activeProfile?.id)
    }

    /// Aligns “Copy share link” / “Share link…” with the Share/Sharing title (after `scale.3d` column).
    private static let sharingSubmenuTitleLeadingInset: CGFloat = 36

    /// Floating Edit chip: shown when opening an editable note; hides on scroll **up**, shows on scroll **down**.
    @State private var showFloatingEditButton = false
    /// Previous/Next Note Buttons (issue #12): the folder the arrows step through, from the tree row that opened
    /// the note, else the note's first parent once it has loaded. Kept while stepping, so a clone stays in its folder.
    @State private var siblingParentNoteId: String?
    /// That folder's notes in tree order, and the folder they were loaded for.
    @State private var siblingNoteIds: [String] = []
    @State private var siblingNoteIdsParent: String?
    @AppStorage(NoteFloatingButtons.siblingArrowsKey) private var siblingArrowsEnabled = NoteFloatingButtons.siblingArrowsDefault
    @AppStorage(NoteFloatingButtons.siblingArrowsWrapKey) private var siblingArrowsWrap = NoteFloatingButtons.siblingArrowsWrapDefault
    @AppStorage(NoteFloatingButtons.alwaysVisibleKey) private var floatingButtonsAlwaysVisible = NoteFloatingButtons.alwaysVisibleDefault
    /// Values the read-only scroll updates every frame. A plain reference so writing them doesn't
    /// invalidate this view while scrolling; nothing on screen reads them.
    @State private var scrollTracking = ReadOnlyScrollTracking()
    /// Cached copy of the note for the bar title until its view model has loaded (see `barTitleNote`).
    @State private var barTitlePlaceholder = NoteBarTitlePlaceholder()
    @State private var floatingEditScrollBaselineReady = false
    /// While true, ignore scroll-direction hide/show (layout + scroll restoration during note open).
    @State private var floatingEditIgnoreDirectionalScroll = true
    @State private var floatingEditSettlingEndWorkItem: DispatchWorkItem?
    /// After save leaves the rich-text editor, applied once to the read-only `ScrollView` (same fraction as the web editor).
    @State private var readOnlyScrollFractionPendingRestore: CGFloat?
    /// The pending restore's position in points, tagged with the fraction it was saved with so a later fraction-only
    /// restore (after leaving the editor) never picks it up.
    @State private var readOnlyScrollOffsetPendingRestore: PendingReadScrollOffset?
    /// Hides read-only content until tab scroll restoration settles (avoids top-then-jump).
    @State private var isReadOnlyScrollRevealPending = false
    /// Dedupes `applyReadScrollStateFromStoreForOpenTabId` when the same tab is applied twice after load.
    @State private var lastAppliedReadScrollTabId: String?

    /// Saved scroll fractions at or below this count as "top of note" and skip the reveal mask.
    private static let readOnlyScrollRevealMaskThreshold: CGFloat = 0.01

    /// Save/cancel chip while editing: hide on scroll up, show on scroll down (same rules as read-mode edit FAB).
    @State private var showEditorSaveCancelChip = true
    @State private var lastEditorScrollOffsetY: CGFloat = 0
    @State private var editorSaveCancelScrollBaselineReady = false
    /// True while the table context toolbar is visible in the editor.
    @State private var editorTableToolsVisible = false
    /// The text editor has the on-screen keyboard (it says so; a hardware keyboard doesn't count).
    @State private var richTextEditorHoldsKeyboard = false
    /// The on-screen keyboard is up while a Code or Markdown note is being edited.
    @State private var codeEditorKeyboardRaised = false
    @FocusState private var codeEditorFocused: Bool
    /// After typing activity, show the save chip again after this delay (unless scroll/table logic overrides).
    @State private var editorSaveChipIdleWorkItem: DispatchWorkItem?
    /// Ignore `editorTypingActivity` until this time (avoids hiding the chip from ProseMirror init updates).
    @State private var editorSaveChipIgnoreTypingUntil: Date = .distantPast
    /// Latest editor scroll `y` / `scrollTop` (for gating typing-hide vs. “at top, always show”).
    @State private var lastSaveChipEditorScrollY: CGFloat = 0
    @State private var lastSaveChipEditorVerticallyScrollable: Bool = true
    /// Reference to the rich-text editor WKWebView so the save button can call JS `getContent()`.
    @State private var editorWebView: WKWebView?

    // Autosave and Back saving (issue #26); see `NoteEditorSaving`.
    @AppStorage(NoteEditorSaving.autosaveKey) private var noteEditorAutosave = false
    @AppStorage(NoteEditorSaving.autosaveDelayKey) private var noteEditorAutosaveDelay = NoteEditorSaving.defaultAutosaveDelay
    @AppStorage(NoteEditorSaving.hideSaveButtonKey) private var noteEditorHideSaveButton = false
    @AppStorage(NoteEditorSaving.backButtonSavesKey) private var noteEditorBackButtonSaves = false
    /// The pending autosave; every edit restarts it.
    @State private var autosaveTask: Task<Void, Never>?
    /// Back is saving before it leaves; blocks another tap.
    @State private var isLeavingEditor = false
    /// Back (or Reading View) was tapped while photos were uploading; leave once they're in.
    @State private var leaveEditorAfterMediaUpload: EditorExit?

    // Open Notes in the Editor; see `OpenInEditor`.
    @AppStorage(ImportExportMenus.enabledKey) private var showsImportExport = ImportExportMenus.enabledDefault
    @AppStorage(OpenInEditor.enabledKey) private var opensNotesInEditor = OpenInEditor.enabledDefault
    @AppStorage(OpenInEditor.allNotesKey) private var opensAllNotesInEditor = OpenInEditor.allNotesDefault
    @State private var editorOpening = EditorOpening.none
    /// The ‹ › buttons brought this note: it opens for reading, where they are.
    @State private var steppedToSibling = false
    /// The on-screen keyboard is up while a note is being edited; the open-tabs bar makes room for it.
    @State private var editorKeyboardRaised = false
    /// Rename in the ⋯ menu while editing asks in an alert, as the title's own field is in the reading view.
    @State private var showRenameAlert = false
    /// Cancel Editing would put back the note from before editing (an autosave already saved part of it).
    @State private var showCancelEditingConfirm = false
    /// The same question over the iPhone spreadsheet editor, which is a full-screen cover.
    @State private var showSpreadsheetCancelEditingConfirm = false
    @State private var showIncludeNotePicker = false
    /// The attachments section's "Made by Trilium" group is open.
    @State private var showAttachmentsMadeByTrilium = false
    /// The Include picker's "Only Part of the Note" switch: the picked note's headings and paragraphs come next, and
    /// the one picked is embedded as an excerpt. Off each time the picker opens.
    @State private var includesOnlyPartOfNote = false
    /// The note the Include picker chose while that switch was on; its block picker opens once the picker is gone.
    @State private var pendingExcerptNote: (noteId: String, title: String)?
    /// The note the block picker opens on, if it was chosen already.
    @State private var blockReferenceStartNote: (noteId: String, title: String)?
    @State private var blockReferenceKind: BlockReferenceSheet.Kind?
    @State private var showMediaURLPrompt = false
    @State private var mediaURLDraft = ""
    @State private var showInlineIconPicker = false
    @State private var codeBlockSheet: CodeBlockSheetRequest?

    /// Bridge to communicate with the canvas editor WKWebView (call getSceneData on save).
    @StateObject private var canvasEditorBridge = CanvasEditorBridge()
    @State private var canvasHasUnsavedChanges = false

    /// Bridge to communicate with the spreadsheet editor WKWebView (call getWorkbook on save).
    @StateObject private var spreadsheetEditorBridge = SpreadsheetEditorBridge()
    @State private var spreadsheetHasUnsavedChanges = false
    @State private var isExportingSpreadsheetXlsx = false
    @State private var spreadsheetXlsxExportError: String?

    /// Bridge to communicate with the mind map editor WKWebView (call getMapData on save).
    @StateObject private var mindMapEditorBridge = MindMapEditorBridge()
    @State private var mindMapHasUnsavedChanges = false

    /// Bridge to communicate with the geo map editor WKWebView.
    @StateObject private var geoMapEditorBridge = GeoMapEditorBridge()
    @State private var geoMapPins: [GeoMapPin] = []
    @State private var geoMapTracks: [GeoMapTrack] = []
    @State private var geoMapShapes: [GeoMapShape] = []
    @State private var geoMapDisplaySettings = GeoMapDisplaySettings()
    @State private var geoMapCachedSettingsJSON = GeoMapDisplaySettings().bridgeJSON()
    /// The picture of the image map last looked up, and what it was looked up for.
    @State private var geoMapImageLoaded: GeoMapImageLoaded?
    @State private var geoMapInitialViewportJSON = ""
    @State private var geoMapViewportSaveTask: Task<Void, Never>?
    @State private var geoMapSelection: GeoMapSelection?
    @State private var geoMapShowSettings = false
    @State private var geoMapShowGpxImporter = false
    @State private var geoMapLocator = GeoMapLocator()
    /// Why the Locate button could not show a position (`nil` while there is nothing to say).
    @State private var geoMapLocateFailure: GeoMapLocator.Failure?
    /// The place search sheet, with the area the map showed when it opened.
    @State private var geoMapDetailHTML: String?
    @State private var geoMapDetailGPXStats: GeoMapGPXParser.Stats?
    @State private var geoMapFocusedMarkId: String?
    @State private var geoMapLastScrolledMarkId: String?
    @State private var geoMapLastFeatureSelectTime: Date?
    @State private var geoMapLastLoadNoteId: String?
    @State private var geoMapLastLoadAt = Date.distantPast
    /// The refresh button over the map is reloading it from the server.
    @State private var geoMapRefreshing = false
    /// Bumped whenever the map's layers are read again, so the sub-note tree re-reads its deeper levels.
    @State private var geoMapLayersRevision = 0
    @State private var geoMapSubnoteTree = GeoMapSubnoteTreeState()

    /// The note the bar title describes: the loaded one, else its cached copy while it loads (opening a note,
    /// switching tabs). Without that the bar showed this view's first title, uncolored, for a moment.
    private var barTitleNote: NoteItem? {
        if let note = viewModel?.note { return note }
        return barTitlePlaceholder.note(for: activeNoteId, serverProfileId: appState.activeProfile?.id)
    }

    private var principalTitleText: String {
        if let n = barTitleNote {
            return n.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
        }
        return title
    }

    private var principalBarTitleForegroundColor: Color {
        guard let note = barTitleNote else { return .primary }
        return noteDetailTitleForegroundColor(for: note)
    }

    private var noteDetailTreeTextColor: Color? {
        guard useCustomTreeColors else { return nil }
        return colorScheme == .dark ? Color(hex: treeDarkTextColor) : Color(hex: treeLightTextColor)
    }

    /// Same rules as `TreeView.resolvedTreeTitleColor`: Trilium `#color`, else custom tree text, else primary.
    private func resolvedNoteDetailTriliumOrThemeTitleColor(for note: NoteItem) -> Color {
        if useTriliumNoteColors, let c = TriliumNoteColorMapper.swiftUIColor(for: note.colorLabelValue) {
            return c
        }
        return noteDetailTreeTextColor ?? .primary
    }

    private func noteDetailTitleForegroundColor(for note: NoteItem) -> Color {
        if note.isProtected, !appState.protectedSessionActive { return .secondary }
        return resolvedNoteDetailTriliumOrThemeTitleColor(for: note)
    }

    private func uiTitle(for note: NoteItem) -> String {
        note.uiTitle(forProtectedSessionActive: appState.protectedSessionActive)
    }

    /// Shown under the note title (replaces duplicate full path).
    private func lastChangedCaption(for note: NoteItem) -> String? {
        guard !note.dateModified.isEmpty else { return nil }
        let formatted: String
        if let d = note.dateModified.triliumDate() {
            formatted = d.shortDisplay
        } else {
            formatted = note.dateModified
        }
        return String(localized: "Last changed \(formatted)", comment: "Subtitle under note title; formatted is date/time")
    }

    @ViewBuilder
    private func lastChangedCaptionRow(note: NoteItem, modified: String, leadingPadding: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(modified)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(String(localized: "Last changed \(modified)", comment: "Accessibility"))
            if note.isCalendarRoot {
                Button {
                    showCalendarJournalSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "Calendar settings", comment: "Opens calendar journal settings"))
            }
        }
        .padding(.leading, leadingPadding)
    }

    /// `contentOffset` / `scrollTop` at or below this (including small negative bounce) counts as “at top of content” — always show the floating edit (read mode) and save (editing) chips; typing does not hide the save chip in this range.
    private static let noteDetailFloatingChipsAtTopY: CGFloat = 8
    /// Delay before treating scroll deltas as user-driven when no read-only scroll restoration runs.
    private static let floatingEditSettlingDuration: TimeInterval = 0.4

    private func floatingEditFABEligible(vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        !noteEditorLongPressToEdit && note.isContentEditable && !vm.needsProtectedSession && !vm.isEditing
    }

    /// The ‹ › arrows show: the setting is on, the note isn't on the Calendar, Today or Pinned Note tab, it isn't
    /// being edited, and its folder holds another note. A locked protected note keeps them, to step past it.
    private func siblingArrowsEligible(vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        siblingArrowsEnabled && !opensNotesOnNotesTab && !vm.isEditing
            && siblingNoteIds.count > 1 && siblingNoteIds.contains(note.noteId)
    }

    /// Any of the reading screen's floating buttons shows: the edit button or the arrows.
    private func floatingChipsEligible(vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        floatingEditFABEligible(vm: vm, note: note) || siblingArrowsEligible(vm: vm, note: note)
    }

    /// Always show the edit FAB when a note opens; suppress directional hide until layout / scroll restore settles.
    private func presentFloatingEditOnNoteOpen(vm: NoteDetailViewModel, note: NoteItem) {
        floatingEditSettlingEndWorkItem?.cancel()
        floatingEditSettlingEndWorkItem = nil
        floatingEditScrollBaselineReady = false
        scrollTracking.lastContentOffsetY = 0
        floatingEditIgnoreDirectionalScroll = true
        guard floatingChipsEligible(vm: vm, note: note) else {
            if showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = false
                }
            }
            return
        }
        if !showFloatingEditButton {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showFloatingEditButton = true
            }
        }
    }

    private func scheduleFloatingEditScrollSettlingEndIfNeeded() {
        guard readOnlyScrollFractionPendingRestore == nil else { return }
        floatingEditSettlingEndWorkItem?.cancel()
        let work = DispatchWorkItem {
            floatingEditIgnoreDirectionalScroll = false
            floatingEditScrollBaselineReady = false
            floatingEditSettlingEndWorkItem = nil
        }
        floatingEditSettlingEndWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.floatingEditSettlingDuration, execute: work)
    }

    /// Same note, different open tab — `onAppear` does not run; reset FAB like a fresh open.
    private func presentFloatingEditOnOpenTabSwitch() {
        guard let vm = viewModel, let note = vm.note else { return }
        presentFloatingEditOnNoteOpen(vm: vm, note: note)
        scheduleFloatingEditScrollSettlingEndIfNeeded()
    }

    private func finishFloatingEditScrollSettling(vm: NoteDetailViewModel, note: NoteItem) {
        floatingEditSettlingEndWorkItem?.cancel()
        floatingEditSettlingEndWorkItem = nil
        floatingEditIgnoreDirectionalScroll = false
        floatingEditScrollBaselineReady = false
        scrollTracking.lastContentOffsetY = 0
        guard floatingChipsEligible(vm: vm, note: note) else {
            if showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = false
                }
            }
            return
        }
        if !showFloatingEditButton {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showFloatingEditButton = true
            }
        }
    }

    /// Uses `UIScrollView.contentOffset.y` (via `NoteDetailScrollOffsetReader`): increases when scrolling **down**, decreases when scrolling **up**.
    private func updateFloatingEditVisibility(contentOffsetY: CGFloat, vm: NoteDetailViewModel, note: NoteItem) {
        guard floatingChipsEligible(vm: vm, note: note) else {
            if showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = false
                }
            }
            scrollTracking.lastContentOffsetY = contentOffsetY
            floatingEditScrollBaselineReady = false
            floatingEditIgnoreDirectionalScroll = true
            return
        }

        // Keep Floating Buttons Visible: scrolling never hides them.
        if floatingButtonsAlwaysVisible {
            scrollTracking.lastContentOffsetY = contentOffsetY
            if !showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = true
                }
            }
            return
        }

        if floatingEditIgnoreDirectionalScroll {
            if !floatingEditScrollBaselineReady {
                floatingEditScrollBaselineReady = true
            }
            scrollTracking.lastContentOffsetY = contentOffsetY
            if !showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = true
                }
            }
            return
        }

        if contentOffsetY <= Self.noteDetailFloatingChipsAtTopY {
            if !floatingEditScrollBaselineReady {
                floatingEditScrollBaselineReady = true
            }
            scrollTracking.lastContentOffsetY = contentOffsetY
            if !showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = true
                }
            }
            return
        }

        if !floatingEditScrollBaselineReady {
            floatingEditScrollBaselineReady = true
            scrollTracking.lastContentOffsetY = contentOffsetY
            if !showFloatingEditButton {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = true
                }
            }
            return
        }

        let directionalThreshold: CGFloat = 10
        let delta = contentOffsetY - scrollTracking.lastContentOffsetY
        scrollTracking.lastContentOffsetY = contentOffsetY

        let nextVisible: Bool
        if delta < -directionalThreshold {
            // Offset decreased → user scrolled **up** → hide.
            nextVisible = false
        } else if delta > directionalThreshold {
            // User scrolled **down** → show again.
            nextVisible = true
        } else {
            return
        }

        if nextVisible != showFloatingEditButton {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showFloatingEditButton = nextVisible
            }
        }
    }

    /// Save pill: show on scroll-down sooner than hide on scroll-up (asymmetric thresholds).
    /// When `verticallyScrollable` is false, the pill always stays visible (no scroll means no scroll events to recover from a hidden state).
    private func updateEditorSaveCancelChipVisibility(contentOffsetY: CGFloat, verticallyScrollable: Bool = true) {
        lastSaveChipEditorScrollY = contentOffsetY
        lastSaveChipEditorVerticallyScrollable = verticallyScrollable
        // Keep Floating Buttons Visible: scrolling never hides the save button.
        if !verticallyScrollable || floatingButtonsAlwaysVisible {
            lastEditorScrollOffsetY = contentOffsetY
            editorSaveCancelScrollBaselineReady = true
            if !showEditorSaveCancelChip {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    showEditorSaveCancelChip = true
                }
            }
            return
        }

        if contentOffsetY <= Self.noteDetailFloatingChipsAtTopY {
            lastEditorScrollOffsetY = contentOffsetY
            editorSaveCancelScrollBaselineReady = true
            if !showEditorSaveCancelChip {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    showEditorSaveCancelChip = true
                }
            }
            return
        }

        if !editorSaveCancelScrollBaselineReady {
            editorSaveCancelScrollBaselineReady = true
            lastEditorScrollOffsetY = contentOffsetY
            return
        }

        /// Minimum `contentOffset.y` change to count as scrolling **up** (hide pill). Slightly higher avoids jitter.
        let scrollUpThreshold: CGFloat = 10
        /// Lower than `scrollUpThreshold` so a small scroll **down** brings the save pill back quickly.
        let scrollDownThreshold: CGFloat = 3

        let delta = contentOffsetY - lastEditorScrollOffsetY
        lastEditorScrollOffsetY = contentOffsetY

        let nextVisible: Bool
        if delta < -scrollUpThreshold {
            nextVisible = false
        } else if delta > scrollDownThreshold {
            nextVisible = true
        } else {
            return
        }

        if nextVisible != showEditorSaveCancelChip {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                showEditorSaveCancelChip = nextVisible
            }
        }
    }

    /// Delay after last typing activity before the save chip fades back in (shorter = snappier; too low flickers on brief pauses).
    private static let editorSaveChipIdleDelay: TimeInterval = 0.75
    private static let editorSaveChipIgnoreTypingAfterAppear: TimeInterval = 0.5
    /// The save chip hiding once Autosave has saved, and coming back with the next edit.
    private static let editorSaveButtonAnimation: Animation = .spring(response: 0.30, dampingFraction: 0.78)

    private func cancelEditorSaveChipIdleShowTask() {
        editorSaveChipIdleWorkItem?.cancel()
        editorSaveChipIdleWorkItem = nil
    }

    private func handleEditorSaveChipTypingActivity() {
        // Keep Floating Buttons Visible: typing never hides the save button.
        if floatingButtonsAlwaysVisible { return }
        guard Date() >= editorSaveChipIgnoreTypingUntil else { return }
        if !lastSaveChipEditorVerticallyScrollable { return }
        if lastSaveChipEditorScrollY <= Self.noteDetailFloatingChipsAtTopY { return }
        cancelEditorSaveChipIdleShowTask()

        if showEditorSaveCancelChip {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                showEditorSaveCancelChip = false
            }
        }

        let work = DispatchWorkItem {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                showEditorSaveCancelChip = true
            }
        }
        editorSaveChipIdleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.editorSaveChipIdleDelay, execute: work)
    }

    /// Length of the long-press hold (in seconds) that activates editing when the FAB is replaced
    /// by gesture-based editing. Matches the description in `SettingsView`'s footer.
    private static let noteEditorLongPressToEditDuration: TimeInterval = 1.5

    /// Long-press gesture used when `noteEditorLongPressToEdit` is on. Runs as a
    /// `simultaneousGesture` so it doesn't block scrolling, link taps, or the WebView's own
    /// long-press for text selection — pressing-and-holding (without moving) for 1.5s simply
    /// starts editing on top of whatever the underlying view does.
    private func longPressToEditGesture(vm: NoteDetailViewModel, note: NoteItem) -> some Gesture {
        LongPressGesture(minimumDuration: Self.noteEditorLongPressToEditDuration)
            .onEnded { _ in
                guard noteEditorLongPressToEdit,
                      note.isContentEditable,
                      !vm.needsProtectedSession,
                      !vm.isEditing,
                      // The same hold opened a to-do item's state menu.
                      Date.now.timeIntervalSince(vm.taskStateMenuShownAt ?? .distantPast) > 2
                else { return }
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
                vm.startEditing()
            }
    }

    /// Re-evaluates the FAB visibility after the long-press setting toggles or the note's
    /// editability changes. Keeps the FAB in sync when the user flips the toggle while a note
    /// is on screen, without waiting for the next scroll event.
    private func refreshFloatingEditVisibility(vm: NoteDetailViewModel, note: NoteItem) {
        if floatingChipsEligible(vm: vm, note: note) {
            presentFloatingEditOnNoteOpen(vm: vm, note: note)
            scheduleFloatingEditScrollSettlingEndIfNeeded()
        } else if showFloatingEditButton {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showFloatingEditButton = false
            }
            floatingEditScrollBaselineReady = false
            floatingEditIgnoreDirectionalScroll = true
        }
    }

    @ViewBuilder
    private func floatingEditFAB(vm: NoteDetailViewModel) -> some View {
        Button {
            vm.startEditing()
        } label: {
            FloatingCircleButtonLabel {
                Image("EditNoteFloating")
                    .resizable()
                    .renderingMode(.template)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Edit note", comment: "Floating scroll edit button"))
    }

    /// The reading screen's bottom-right buttons: ‹ › (issue #12) left of the edit button, each when eligible.
    private func floatingButtonRow(vm: NoteDetailViewModel, note: NoteItem) -> some View {
        HStack(spacing: 12) {
            if siblingArrowsEligible(vm: vm, note: note) {
                let neighbours = SiblingNoteOrder.neighbours(of: note.noteId, in: siblingNoteIds, wraps: siblingArrowsWrap)
                SiblingNoteArrowButtons(previous: siblingStep(neighbours.previous), next: siblingStep(neighbours.next))
            }
            if floatingEditFABEligible(vm: vm, note: note) {
                floatingEditFAB(vm: vm)
            }
        }
    }

    private func siblingStep(_ noteId: String?) -> (() -> Void)? {
        guard let noteId else { return nil }
        return { stepToSibling(noteId) }
    }

    /// Shows `noteId` in place of the note on screen, like switching open tabs, keeping the folder. The open tab
    /// follows it as it does any note opened here, and the note opens at its top.
    private func stepToSibling(_ noteId: String) {
        guard noteId != activeNoteId, viewModel?.isEditing != true else { return }
        if siblingParentNoteId == nil { siblingParentNoteId = siblingNoteIdsParent }
        scrollTracking.fraction = 0
        scrollTracking.offset = nil
        readOnlyScrollFractionPendingRestore = nil
        readOnlyScrollOffsetPendingRestore = nil
        isReadOnlyScrollRevealPending = false
        lastAppliedReadScrollTabId = nil
        viewModel = nil
        // The next note mustn't save through this one's editor.
        editorWebView = nil
        steppedToSibling = true
        activeNoteId = noteId
    }

    private struct SiblingLoadKey: Hashable {
        let enabled: Bool
        let parentNoteId: String?
        let noteId: String
    }

    private var siblingLoadKey: SiblingLoadKey {
        SiblingLoadKey(
            enabled: siblingArrowsEnabled && !opensNotesOnNotesTab,
            parentNoteId: siblingParentNoteId ?? viewModel?.note?.parentNoteIds.first,
            noteId: activeNoteId
        )
    }

    /// Loads the folder's notes for the arrows: again when the folder changes or the note isn't in the list.
    private func loadSiblingNotes(_ key: SiblingLoadKey) async {
        guard key.enabled, let parent = key.parentNoteId, parent != "none" else {
            if !siblingNoteIds.isEmpty { siblingNoteIds = [] }
            siblingNoteIdsParent = nil
            return
        }
        guard siblingNoteIdsParent != parent || !siblingNoteIds.contains(key.noteId) else { return }
        let ids = await SiblingNoteOrder.load(parentNoteId: parent, appState: appState)
        guard !Task.isCancelled else { return }
        let wasEligible = viewModel.flatMap { vm in vm.note.map { floatingChipsEligible(vm: vm, note: $0) } }
        siblingNoteIds = ids
        siblingNoteIdsParent = parent
        if let vm = viewModel, let note = vm.note, floatingChipsEligible(vm: vm, note: note) != wasEligible {
            refreshFloatingEditVisibility(vm: vm, note: note)
        }
    }

    private static let richTextEditorScrollFractionScript = """
    (function(){
      try { return window.editorBridge.getScrollFraction(); } catch (e) { return 0; }
    })();
    """

    /// Fetches HTML + scroll fraction from `editor.html` in one round-trip (see `getScrollFraction` / `scrollToFraction`).
    /// Gives no HTML while a page reloaded after its process ended hasn't been re-seeded yet, so the save falls back
    /// to the last body the editor sent instead of saving the empty page over the note.
    private static let richTextEditorSavePayloadScript = """
    (function(){
      try {
        var b = window.editorBridge;
        if (typeof b.hasLoadedContent === 'function' && !b.hasLoadedContent()) {
          return JSON.stringify({ html: null, f: null });
        }
        window.editorBridge.flushExcerptEdits();
        var html = window.editorBridge.getContent();
        var f = window.editorBridge.getScrollFraction();
        return JSON.stringify({ html: html, f: f });
      } catch (e) {
        return JSON.stringify({ html: null, f: 0 });
      }
    })();
    """

    /// WKWebView may return `JSON.stringify` as a `String` or as a bridged dictionary; the latter used to force a
    /// `saveContent()` fallback without `freshHTML`, losing editor-only state (e.g. math restored by undo).
    private static func parseRichTextEditorSavePayload(_ result: Any?) -> (html: String?, scrollFraction: CGFloat?) {
        if let obj = javaScriptResultAsStringKeyedDictionary(result) {
            return parseRichTextSavePayloadFromDictionary(obj)
        }
        guard let s = result as? String, !s.isEmpty else { return (nil, nil) }
        guard s.first == "{",
              let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (s, nil)
        }
        return parseRichTextSavePayloadFromDictionary(obj)
    }

    private static func javaScriptResultAsStringKeyedDictionary(_ result: Any?) -> [String: Any]? {
        if let d = result as? [String: Any] { return d }
        guard let raw = result as? [AnyHashable: Any] else { return nil }
        var out: [String: Any] = [:]
        for (k, v) in raw {
            if let ks = k as? String { out[ks] = v }
            else if let ks = k as? NSString { out[ks as String] = v }
        }
        return out.isEmpty ? nil : out
    }

    private static func parseRichTextSavePayloadFromDictionary(_ obj: [String: Any]) -> (html: String?, scrollFraction: CGFloat?) {
        let html: String?
        switch obj["html"] {
        case is NSNull, nil:
            html = nil
        case let str as String:
            html = str
        case let ns as NSString:
            html = ns as String
        default:
            html = nil
        }
        let f: CGFloat?
        if let n = obj["f"] as? NSNumber {
            f = CGFloat(truncating: n)
        } else if let d = obj["f"] as? Double {
            f = CGFloat(d)
        } else {
            f = nil
        }
        return (html, f)
    }

    private static func parseRichTextEditorScrollFraction(_ result: Any?) -> CGFloat? {
        if let n = result as? NSNumber { return CGFloat(truncating: n) }
        if let d = result as? Double { return CGFloat(d) }
        if let s = result as? String, let d = Double(s) { return CGFloat(d) }
        return nil
    }

    private func queueReadOnlyScrollRestoreAfterRichTextSave(fraction: CGFloat) {
        let f = min(max(fraction, 0), 1)
        scrollTracking.fraction = f
        scrollTracking.offset = nil
        readOnlyScrollFractionPendingRestore = f
        readOnlyScrollOffsetPendingRestore = nil
        isReadOnlyScrollRevealPending = f > Self.readOnlyScrollRevealMaskThreshold
    }

    /// Escape for use inside a JS template literal (same pattern as `RichTextEditorView.setContent`).
    private static func javaScriptTemplateLiteralContent(_ string: String) -> String {
        string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "${", with: "\\${")
    }

    /// The open note's headings and paragraphs as the editor has them now, unsaved edits included.
    @MainActor
    private static func editorBlockOutline(webView: WKWebView?) async -> [NoteBlock] {
        guard let webView,
              let json = (try? await webView.evaluateJavaScript("window.editorBridge.blockOutlineJSON()")) as? String else { return [] }
        return (try? JSONDecoder().decode([NoteBlock].self, from: Data(json.utf8))) ?? []
    }

    /// The open note's named anchors as the editor has them now.
    @MainActor
    private static func editorAnchorNames(webView: WKWebView?) async -> [String] {
        guard let webView,
              let json = (try? await webView.evaluateJavaScript("window.editorBridge.anchorNamesJSON()")) as? String else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    @MainActor
    private static func assignEditorBlockId(webView: WKWebView?, block: NoteBlock) async -> String? {
        guard let webView,
              let id = (try? await webView.evaluateJavaScript("window.editorBridge.assignBlockId(\(block.id))")) as? String,
              !id.isEmpty else { return nil }
        return id
    }

    private static func insertBlockReference(_ pick: BlockReferenceSheet.Pick, webView: WKWebView?) {
        guard let webView else { return }
        switch pick.kind {
        case .link:
            // A block, an anchor or a PDF page: the link carries whichever parameter points at it.
            callEditorBridge(webView: webView, "insertPlaceLink", arguments: [
                pick.noteId, pick.linkParams, "\(pick.noteTitle) - \(pick.excerpt)",
            ])
        case .excerpt:
            let noteId = javaScriptTemplateLiteralContent(pick.noteId)
            let blockId = javaScriptTemplateLiteralContent(pick.blockId)
            let title = javaScriptTemplateLiteralContent(pick.noteTitle)
            webView.evaluateJavaScript("window.editorBridge.insertBlockExcerpt(`\(noteId)`, `\(blockId)`, `\(title)`);", completionHandler: nil)
        }
    }

    private static func insertMediaEmbed(webView: WKWebView?, url: String) {
        guard let webView else { return }
        let escaped = javaScriptTemplateLiteralContent(url)
        webView.evaluateJavaScript("window.editorBridge.insertMediaEmbed(`\(escaped)`);", completionHandler: nil)
    }

    private static func insertIncludeNoteInEditor(webView: WKWebView?, noteId: String, title: String, boxSize: String) {
        guard let webView else { return }
        let idEsc = javaScriptTemplateLiteralContent(noteId)
        let titleEsc = javaScriptTemplateLiteralContent(title)
        let boxEsc = javaScriptTemplateLiteralContent(boxSize)
        let script = "window.editorBridge.insertIncludeNote(`\(idEsc)`, `\(boxEsc)`, `\(titleEsc)`);"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    /// The menu of an aside's ⋯ button: where the box sits, its background colour, or taking it out.
    private func showAsideMenu(pos: Int, position: String, color: String, rect: CGRect) {
        guard let webView = editorWebView else { return }
        AsideMenuPresenter.present(position: position, color: color, from: webView, rect: rect) { action in
            switch action {
            case .position(let value):
                Self.callEditorBridge(webView: webView, "setAsidePosition", arguments: [pos, value])
            case .color(let value):
                Self.callEditorBridge(webView: webView, "setAsideColor", arguments: [pos, value])
            case .remove:
                Self.callEditorBridge(webView: webView, "removeAside", arguments: [pos])
            }
        }
    }

    /// Inserts a Trilium inline icon at the editor's frozen caret, with that glyph's CSS (the editor only styles the icons
    /// the note had when it loaded).
    private static func insertInlineIconInEditor(webView: WKWebView?, iconClass: String) {
        guard let webView else { return }
        let classEsc = javaScriptTemplateLiteralContent(iconClass)
        let css = TriliumInlineIconStyles.css(forHTML: "<span class=\"tn-icon \(iconClass)\"></span>")
        let cssEsc = javaScriptTemplateLiteralContent(css)
        webView.evaluateJavaScript("window.editorBridge.insertInlineIcon(`\(classEsc)`, `\(cssEsc)`);", completionHandler: nil)
    }

    private static func pushIncludeNoteTitleToEditor(webView: WKWebView?, noteId: String, title: String) {
        guard let webView else { return }
        let idEsc = javaScriptTemplateLiteralContent(noteId)
        let titleEsc = javaScriptTemplateLiteralContent(title)
        webView.evaluateJavaScript("window.editorBridge.setIncludeNoteTitle(`\(idEsc)`, `\(titleEsc)`);", completionHandler: nil)
    }

    private static func pushExcerptContent(webView: WKWebView?, requestId: String, html: String?) {
        callEditorBridge(webView: webView, "applyExcerptContent", arguments: [requestId, html ?? NSNull()])
    }

    /// Calls `window.editorBridge[method]`, its arguments going across as JSON.
    private static func callEditorBridge(webView: WKWebView?, _ method: String, arguments: [Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: arguments),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.editorBridge.\(method).apply(window.editorBridge, \(json));", completionHandler: nil)
    }

    private static func pushIncludeNotePreviewToEditor(webView: WKWebView?, previewId: String, html: String) {
        guard let webView else { return }
        let payload: [String: String] = ["previewId": previewId, "html": html]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let escaped = javaScriptTemplateLiteralContent(json)
        webView.evaluateJavaScript("window.editorBridge.applyIncludeNotePreviewJSON(`\(escaped)`);", completionHandler: nil)
    }

    /// Answers the editor's `linkPreview` request with the page's details, and why there are none.
    private static func pushLinkPreviewToEditor(
        webView: WKWebView?,
        requestId: String,
        answer: LinkPreviewAnswer,
        explicit: Bool
    ) {
        guard let webView else { return }
        var payload: [String: Any] = ["requestId": requestId, "metadata": NSNull()]
        if let problem = answer.problem {
            payload["problem"] = problem.code
            if let message = problem.message(explicit: explicit) { payload["message"] = message }
        }
        if let metadata = answer.metadata,
           let data = try? JSONEncoder().encode(metadata),
           let object = try? JSONSerialization.jsonObject(with: data) {
            payload["metadata"] = object
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let escaped = javaScriptTemplateLiteralContent(json)
        webView.evaluateJavaScript("window.editorBridge.applyLinkPreviewJSON(`\(escaped)`);", completionHandler: nil)
    }

    private static func insertAttachmentLinkInEditor(webView: WKWebView?, noteId: String, attachmentId: String, title: String) {
        guard let webView else { return }
        guard let noteIdData = try? JSONSerialization.data(withJSONObject: noteId, options: [.fragmentsAllowed]),
              let attachmentIdData = try? JSONSerialization.data(withJSONObject: attachmentId, options: [.fragmentsAllowed]),
              let titleData = try? JSONSerialization.data(withJSONObject: title, options: [.fragmentsAllowed]),
              let noteIdJSON = String(data: noteIdData, encoding: .utf8),
              let attachmentIdJSON = String(data: attachmentIdData, encoding: .utf8),
              let titleJSON = String(data: titleData, encoding: .utf8) else { return }
        webView.evaluateJavaScript(
            "window.editorBridge.insertAttachmentLink(\(noteIdJSON), \(attachmentIdJSON), \(titleJSON));",
            completionHandler: nil
        )
    }

    /// The note a picture or file added at the insert point belongs to, when that's an excerpt being edited. Its text
    /// is saved to that note, so anything uploaded for it goes there too.
    @MainActor
    private static func excerptNoteAtInsertPoint(webView: WKWebView?) async -> String? {
        guard let webView,
              let noteId = try? await webView.evaluateJavaScript("window.editorBridge.excerptNoteAtInsertPoint()") as? String,
              !noteId.isEmpty else { return nil }
        return noteId
    }

    private static func beginEditorImageBatch(webView: WKWebView?, count: Int) {
        webView?.evaluateJavaScript(
            "try{window.editorBridge.beginImageBatch(\(count))}catch(e){}",
            completionHandler: nil
        )
    }

    private static func insertBatchImageInEditor(webView: WKWebView?, insert: EditorImageInsert) {
        guard let webView else { return }
        var item = ["src": insert.src]
        if let originalSrc = insert.originalSrc {
            item["originalSrc"] = originalSrc
        }
        guard let data = try? JSONSerialization.data(withJSONObject: item),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.editorBridge.insertBatchImage(\(json));", completionHandler: nil)
    }

    private static func endEditorImageBatch(webView: WKWebView?) {
        webView?.evaluateJavaScript(
            "try{window.editorBridge.endImageBatch()}catch(e){}",
            completionHandler: nil
        )
    }

    private static func updateAttachmentReferenceTitleInEditor(webView: WKWebView?, pos: Int, title: String) {
        guard let webView else { return }
        guard let titleData = try? JSONSerialization.data(withJSONObject: title, options: [.fragmentsAllowed]),
              let titleJSON = String(data: titleData, encoding: .utf8) else { return }
        webView.evaluateJavaScript(
            "window.editorBridge.updateAttachmentReferenceTitle(\(pos), \(titleJSON));",
            completionHandler: nil
        )
    }

    private func applyAttachmentRename() {
        guard let ctx = attachmentRenameContext else { return }
        let trimmed = attachmentRenameBasename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let newTitle = AttachmentFilename.join(basename: trimmed, ext: ctx.fileExtension)
        attachmentRenameContext = nil
        Self.updateAttachmentReferenceTitleInEditor(webView: editorWebView, pos: ctx.nodePos, title: newTitle)
        Task { @MainActor in
            guard let vm = viewModel else { return }
            await vm.renameAttachmentTitle(attachmentId: ctx.attachmentId, title: newTitle)
        }
    }

    private func presentAttachmentUploadNamePrompt(data: Data, mime: String, filename: String) {
        let pending = PendingAttachmentUpload(data: data, mime: mime, filename: filename)
        pendingAttachmentUploadBasename = pending.suggestedBasename
        pendingAttachmentUpload = pending
    }

    private func confirmPendingAttachmentUpload(
        _ item: PendingAttachmentUpload,
        basename: String,
        vm: NoteDetailViewModel
    ) async {
        let filename = item.resolvedFilename(basename: basename)
        let excerptNoteId = await Self.excerptNoteAtInsertPoint(webView: editorWebView)
        if let attachment = await vm.uploadAttachment(data: item.data, filename: filename, mime: item.mime, ownerNoteId: excerptNoteId) {
            Self.insertAttachmentLinkInEditor(
                webView: editorWebView,
                noteId: excerptNoteId ?? vm.noteId,
                attachmentId: attachment.attachmentId,
                title: attachment.title
            )
        }
    }

    /// Leaves the rich-text editor and restores read-only scroll to the editor's current position.
    private func cancelRichTextEditing(vm: NoteDetailViewModel) {
        if let wv = editorWebView {
            wv.evaluateJavaScript(Self.richTextEditorScrollFractionScript) { result, _ in
                DispatchQueue.main.async {
                    let frac = Self.parseRichTextEditorScrollFraction(result) ?? scrollTracking.fraction
                    queueReadOnlyScrollRestoreAfterRichTextSave(fraction: frac)
                    vm.cancelEditing()
                }
            }
        } else {
            vm.cancelEditing()
        }
    }

    /// Cancel Editing. After an autosave this puts back the note from before editing, so it asks first.
    private func cancelNoteEditing(vm: NoteDetailViewModel, note: NoteItem) {
        if vm.cancelEditingNeedsConfirmation {
            showCancelEditingConfirm = true
            return
        }
        discardNoteEditing(vm: vm, note: note)
    }

    private func discardNoteEditing(vm: NoteDetailViewModel, note: NoteItem) {
        cancelScheduledAutosave()
        if note.type == .spreadsheet { spreadsheetHasUnsavedChanges = false }
        if vm.isEditing && note.type == .text {
            cancelRichTextEditing(vm: vm)
        } else {
            vm.cancelEditing()
        }
    }

    /// Fetches the latest HTML from the rich-text editor (including non-ProseMirror state like
    /// table captions) and then saves. Code, Markdown and Mermaid notes (and a text editor that
    /// isn't up yet) save `editableContent` directly.
    /// - Parameter completion: Gets whether the editor closed, i.e. the save worked.
    private func saveRichTextContent(vm: NoteDetailViewModel, completion: ((Bool) -> Void)? = nil) {
        // Only a text note's editor is TipTap; `editorWebView` can outlive the editor it came from.
        if vm.note?.type == .text, let wv = editorWebView {
            wv.evaluateJavaScript(Self.richTextEditorSavePayloadScript) { result, _ in
                DispatchQueue.main.async {
                    let (html, frac) = Self.parseRichTextEditorSavePayload(result)
                    if let frac {
                        queueReadOnlyScrollRestoreAfterRichTextSave(fraction: frac)
                    }
                    // Until the page has reported how it writes the note, its HTML can't be told from an edit.
                    if let html, vm.isEditorContentUp {
                        vm.saveContent(freshHTML: html)
                    } else {
                        vm.saveContent()
                    }
                    completion?(!vm.isEditing)
                }
            }
        } else {
            vm.saveContent()
            completion?(!vm.isEditing)
        }
    }

    /// Save-only floating chip (cancel is in the note toolbar menu / quick action while editing).
    @ViewBuilder
    private func editorSaveChip(vm: NoteDetailViewModel) -> some View {
        Button {
            saveFromSaveButton(vm: vm)
        } label: {
            ZStack {
                if vm.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image("SaveNoteFloating")
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(vm.isSaving)
        .accessibilityLabel(String(localized: "Save", comment: "Editor save chip"))
    }

    /// With Autosave on, or in an editor that is its note's screen, only while there are unsaved changes (see
    /// `NoteEditorSaving.showsSaveButton`).
    private func showsEditorSaveButton(_ vm: NoteDetailViewModel) -> Bool {
        NoteEditorSaving.showsSaveButton(
            autosave: saveKeepsEditorOpen(vm),
            hideSaveButton: noteEditorAutosave && noteEditorHideSaveButton,
            status: vm.autosaveStatus
        )
    }

    /// The editor's save button. Where saving keeps the editor open it saves right away (Back closes the editor);
    /// otherwise it saves and closes the editor.
    private func saveFromSaveButton(vm: NoteDetailViewModel) {
        guard let note = vm.note else { return }
        if saveKeepsEditorOpen(vm) {
            cancelScheduledAutosave()
            autosaveEditedContent(vm: vm, userRequested: true)
        } else {
            saveEditedContent(vm: vm, note: note)
        }
    }

    /// With Autosave on, and in an editor that is its note's screen, saving is a stop along the way.
    private func saveKeepsEditorOpen(_ vm: NoteDetailViewModel) -> Bool {
        noteEditorAutosave || editorIsNoteScreen(vm)
    }

    private func savesWhenLeavingEditor(_ vm: NoteDetailViewModel) -> Bool {
        editorIsNoteScreen(vm)
            || NoteEditorSaving.savesWhenLeaving(autosave: noteEditorAutosave, backButtonSaves: noteEditorBackButtonSaves)
    }

    // MARK: - Open Notes in the Editor

    /// The note has a reading view its editor can stand in for. Maps, boards, calendars and other collections are
    /// edited where they are shown.
    private func hasEditorAndReadingView(_ vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        note.isContentEditable && note.type != .noteMap && !note.isCalendarRoot
            && !isPresentationNote(note) && !isKanbanNote(note) && !isEventCalendar(note, vm: vm)
            && !isGeoMapNote(note, contentString: vm.contentString, vm: vm)
    }

    /// Whether this note opens in its editor: the setting, All Notes, and the note's own choice.
    private func opensInEditor(_ vm: NoteDetailViewModel) -> Bool {
        guard opensNotesInEditor, let note = vm.note, hasEditorAndReadingView(vm, note: note) else { return false }
        return OpenInEditor.opensInEditor(
            enabled: opensNotesInEditor,
            allNotes: opensAllNotesInEditor,
            choice: OpenInEditorChoices.shared.choice(noteId: note.noteId, profileId: appState.activeProfile?.id),
            readsByDefault: OpenInEditor.readsByDefault(note)
        )
    }

    /// The open editor is what this note opens in: Back leaves the note, everything is saved on the way, and Reading
    /// View in the top bar shows the note with its images, attachments and sub-notes.
    private func editorIsNoteScreen(_ vm: NoteDetailViewModel) -> Bool {
        vm.isEditing && opensInEditor(vm)
    }

    /// Such an editor of text keeps what the reading view has around it: the tab bar, the open-tabs bar, and Back with
    /// its swipe.
    private func editorKeepsNoteChrome(_ vm: NoteDetailViewModel) -> Bool {
        guard editorIsNoteScreen(vm), let type = vm.note?.type else { return false }
        return OpenInEditor.keepsNoteChrome(type)
    }

    /// An open editor takes the tab bar's place, unless it stands in for the reading view.
    private var editorHidesTabBar: Bool {
        guard let vm = viewModel, vm.isEditing else { return false }
        return !editorKeepsNoteChrome(vm)
    }

    /// The open-tabs bar shows under the reading view, and under an editor that stands in for it while nothing is being
    /// typed. Not while photos upload: they go into the editor that a tab switch would close.
    private var showsOpenTabsBar: Bool {
        guard let vm = viewModel, vm.isEditing else { return true }
        return editorKeepsNoteChrome(vm) && !editorKeyboardRaised && vm.mediaUploadStatus == nil
    }

    /// The same for the iPad's tab strip, which sits above the note.
    private var editorKeepsTabsOnPad: Bool {
        guard let vm = viewModel, vm.isEditing else { return false }
        return editorKeepsNoteChrome(vm) && vm.mediaUploadStatus == nil
    }

    /// Typing hides the tab bar and the open-tabs bar, so an editor that stands in for the reading view offers Hide
    /// Keyboard, as every editor does sideways. The iPad's keyboard has a key for it.
    private func editorOffersHideKeyboard(_ vm: NoteDetailViewModel) -> Bool {
        if isLandscapeTyping { return true }
        return editorKeyboardRaised && editorKeepsNoteChrome(vm) && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// The editor has a Back of its own, which saves (or keeps a draft) before anything closes. An editor that stands in
    /// for the reading view has the ordinary one, and saves as the screen goes away (`onDisappear`), except while photos
    /// are uploading into it.
    private var usesEditorBackButton: Bool {
        guard let vm = viewModel, vm.isEditing else { return false }
        guard editorKeepsNoteChrome(vm) else { return true }
        return !opensNotesOnNotesTab && (vm.mediaUploadStatus != nil || leaveEditorAfterMediaUpload != nil)
    }

    /// A note that opens in its editor waits for it from here, before anything of it is drawn.
    private func beginOpeningInEditor(_ vm: NoteDetailViewModel) {
        editorOpening = .none
        let stepped = steppedToSibling
        steppedToSibling = false
        // A search match, a link into the note and the ‹ › buttons are for reading.
        guard opensNotesInEditor, !stepped, !(startInEditMode && activeNoteId == noteId),
              !(opensAtFindMatch && activeNoteId == noteId), appState.pendingNoteJump?.noteId != activeNoteId
        else { return }
        editorOpening = .waiting
        vm.showCachedNoteForEditor()
        openEditorIfWaiting(vm)
    }

    /// Opens the editor of a note that waits for it, once the note and its content are here.
    private func openEditorIfWaiting(_ vm: NoteDetailViewModel) {
        guard editorOpening == .waiting, viewModel == nil || viewModel === vm, !vm.isEditing,
              let note = vm.note, !vm.needsProtectedSession,
              !note.isProtected || appState.protectedSessionActive,
              !vm.isLoadingContent, opensInEditor(vm), vm.isBodyKnown
        else { return }
        editorOpening = .none
        // The reading view has more to say first: a draft the note has moved on from, or content its editor can't open.
        guard vm.isBodyForEditor, !vm.hasDraft || vm.draftFollowsSavedNote else { return }
        // The editor goes to the open tab's place itself.
        readOnlyScrollFractionPendingRestore = nil
        readOnlyScrollOffsetPendingRestore = nil
        isReadOnlyScrollRevealPending = false
        editorOpening = .opened
        vm.startEditing()
    }

    /// The note has loaded. A locked note goes on waiting for its password.
    private func finishOpeningInEditor(_ vm: NoteDetailViewModel) {
        // Another tab's note may be on screen by now.
        guard viewModel === vm else { return }
        openEditorIfWaiting(vm)
        if editorOpening == .opened, vm.isEditing, !opensInEditor(vm), vm.autosaveStatus == .idle, !vm.editSessionStartedFromDraft {
            // The server's answer made it a note for reading (read-only through a parent, say), and nobody has typed yet.
            vm.closeEditorKeepingDraft()
        }
        if editorOpening == .opened || !vm.needsProtectedSession { editorOpening = .none }
    }

    /// A protected note was locked under its open editor: the password prompt takes its place. What was typed stays as
    /// a draft, and the note opens again once unlocked.
    private func closeEditorOfLockedNote(_ vm: NoteDetailViewModel) {
        guard vm.isEditing else { return }
        let reopens = opensInEditor(vm)
        vm.closeEditorKeepingDraft()
        if reopens { editorOpening = .waiting }
    }

    /// The note changed outside its open editor (a sync brought another device's version, or a widget or Shortcut
    /// changed it here): the editor shows that version, unless something was typed or the keyboard is up.
    private func takeOutsideChange(_ vm: NoteDetailViewModel) {
        guard viewModel === vm, vm.hasOutsideChangeForEditor, !editorKeyboardRaised, !isLeavingEditor else { return }
        guard vm.note?.type == .text else {
            Task { await vm.takeOutsideChangeIntoEditor() }
            return
        }
        guard vm.isEditorContentUp, let wv = editorWebView else { return }
        // The page may hold a keystroke it hasn't reported yet.
        wv.evaluateJavaScript(Self.richTextEditorSavePayloadScript) { result, _ in
            DispatchQueue.main.async {
                guard viewModel === vm else { return }
                if let html = Self.parseRichTextEditorSavePayload(result).html { vm.receiveEditorUpdate(html) }
                Task { await vm.takeOutsideChangeIntoEditor() }
            }
        }
    }

    /// Where the open text editor is scrolled to becomes the reading view's place, and the open tab's.
    private func rememberEditorScroll(_ fraction: CGFloat, vm: NoteDetailViewModel, tabId: String?) {
        let place = min(max(fraction, 0), 1)
        if viewModel === vm {
            scrollTracking.fraction = place
            scrollTracking.offset = nil
        }
        if let tabId {
            OpenTabSessionStore.saveReadScrollFraction(place, for: tabId)
            OpenTabSessionStore.saveReadScrollOffset(nil, for: tabId)
        }
    }

    /// Always Open in Editor in the ⋯ menu. A choice that matches All Notes is dropped, so the note follows it again.
    private func setOpensInEditor(_ opens: Bool, note: NoteItem) {
        guard let profileId = appState.activeProfile?.id else { return }
        let noteDefault = OpenInEditor.noteDefault(
            allNotes: opensAllNotesInEditor,
            readsByDefault: OpenInEditor.readsByDefault(note)
        )
        OpenInEditorChoices.shared.setChoice(opens == noteDefault ? nil : opens, noteId: note.noteId, profileId: profileId)
    }

    /// Typing sideways on an iPhone with the on-screen keyboard up, in the text, Code or Markdown editor: the note's
    /// top bar is hidden (the keyboard leaves only a strip of note above it) until the keyboard goes down.
    private var isLandscapeTyping: Bool {
        guard LandscapeTyping.appliesTo(verticalSizeClass: verticalSizeClass),
              let vm = viewModel, vm.isEditing, !vm.needsProtectedSession, let note = vm.note else { return false }
        switch note.type {
        case .text: return richTextEditorHoldsKeyboard
        case .code, .markdown: return codeEditorFocused && codeEditorKeyboardRaised
        default: return false
        }
    }

    /// Interactive back-swipe fights pan/zoom on full-bleed canvases (mind map, geo map) and edit surfaces.
    private var shouldBlockNavigationPopGesture: Bool {
        if isTabBarReordering { return true }
        if viewModel?.isEditing == true { return true }
        if isGeoMapNote(viewModel?.note, contentString: viewModel?.contentString, vm: viewModel) { return true }
        // Mind map (read or edit): edge swipes are used to pan the diagram.
        if viewModel?.note?.type == .mindMap { return true }
        // Handwriting zoomed in: a finger moves the page sideways too.
        if isHandwritingZoomed { return true }
        return false
    }

    var body: some View {
        bodyWithLifecycle
            .fullScreenCover(item: $editorFullscreenCover, onDismiss: {
                EditorCameraCapture.endPortraitSession()
            }) { cover in
                editorFullscreenCoverContent(cover)
            }
    }

    @ViewBuilder
    private func editorFullscreenCoverContent(_ cover: EditorFullscreenCover) -> some View {
        switch cover {
        case .photoLibrary:
            PhotoLibraryPickerView { images in
                editorFullscreenCover = nil
                Task { await handleEditorPhotoPicks(images) }
            } onCancel: {
                editorFullscreenCover = nil
                editorWebView?.evaluateJavaScript(
                    "try{window.editorBridge.clearPendingMediaInsert()}catch(e){}",
                    completionHandler: nil
                )
            }
        case .camera:
            CameraPickerView(imageToInsert: $imageToInsert) {
                editorFullscreenCover = nil
            }
            .ignoresSafeArea()
        }
    }

    /// The note and its content are on screen (or the reason they can't be), with the saved scroll position back.
    private var isReadyForLaunchCurtain: Bool {
        guard let vm = viewModel else { return false }
        guard vm.note != nil else { return vm.error != nil && !vm.isLoading }
        if vm.isEditing { return vm.isEditorContentUp }
        // About to open in its editor.
        if editorOpening == .waiting, !vm.needsProtectedSession { return false }
        return !vm.isLoadingContent && !isReadOnlyScrollRevealPending
    }

    private var bodyWithLifecycle: some View {
        bodyCore
            // Full-size clear host — zero-frame backgrounds often never attach under NavigationStack.
            .background {
                NavigationPopGestureBlocker(
                    blocked: shouldBlockNavigationPopGesture,
                    keepsEdgeSwipe: (isHandwritingZoomed || viewModel?.isEditing == true && !usesEditorBackButton)
                        && !isTabBarReordering
                )
            }
            .background {
                TabBarHiddenEnforcer(hidden: editorHidesTabBar)
            }
            .background {
                // At cold start: tells the launch cover once this note is drawn, so it lifts onto the note itself.
                if LaunchCurtain.shared.isUp {
                    LaunchCurtainNoteProbe(noteId: activeNoteId, isContentReady: isReadyForLaunchCurtain)
                }
            }
            .task(id: activeNoteId) { await initialLoad() }
            .task(id: siblingLoadKey) { await loadSiblingNotes(siblingLoadKey) }
            // Tab switches swap the note in place, so report on change as well as on (re)appear.
            .onChange(of: activeNoteId, initial: true) { _, id in noteWorkspace?.visibleNoteId = id }
            .navigationDestination(item: $navigateToNoteId) { linkedNoteId in
                NoteDetailView(noteId: linkedNoteId, title: "", startInEditMode: false)
            }
            .navigationDestination(item: $navigateToNoteForEdit) { target in
                NoteDetailView(noteId: target.noteId, title: target.title, startInEditMode: true)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Not on a tab that keeps one note (Pinned Note, Calendar, Today): open tabs belong to Notes there.
                if noteWorkspace == nil, !opensNotesOnNotesTab, showNoteTabsBar, openNoteTabListNonEmpty, showsOpenTabsBar {
                    NoteTabsBar(
                        currentOpenTabId: activeOpenTabId,
                        onSelect: { selectOpenNoteTab($0) },
                        onOpenTabRemoved: { handleOpenTabRemoved($0) },
                        onTabsBecameEmpty: {
                            LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
                        },
                        onReorderActiveChanged: { isTabBarReordering = $0 }
                    )
                    .transition(.move(edge: .bottom))
                }
            }
            .toolbar(editorHidesTabBar ? .hidden : .visible, for: .tabBar)
            .onChange(of: viewModel?.isEditing == true, initial: true) { _, editing in
                noteWorkspace?.isEditingNote = editing
                if editing {
                    // A restored draft isn't saved yet, so autosave it like an edit.
                    if let vm = viewModel, vm.editSessionStartedFromDraft { scheduleAutosave(vm: vm) }
                } else {
                    cancelScheduledAutosave()
                    leaveEditorAfterMediaUpload = nil
                    // The editor is gone; a later save mustn't read its web view.
                    editorWebView = nil
                }
            }
            .onChange(of: noteEditorAutosave) { _, on in
                if !on { cancelScheduledAutosave() }
            }
            .onChange(of: viewModel?.mediaUploadStatus == nil) { _, uploadsDone in
                guard uploadsDone, let vm = viewModel, vm.isEditing else { return }
                if let exit = leaveEditorAfterMediaUpload {
                    leaveEditorAfterMediaUpload = nil
                    leaveEditor(vm: vm, to: exit)
                } else if vm.autosaveStatus == .edited {
                    // Autosave waits while photos upload.
                    scheduleAutosave(vm: vm)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel?.isEditing == true)
            .onChange(of: editorKeepsTabsOnPad, initial: true) { _, keeps in noteWorkspace?.editorKeepsTabs = keeps }
            .onChange(of: viewModel?.note?.noteId) { _, _ in refreshOpenNoteTabListNonEmpty() }
            .onChange(of: viewModel?.shouldDismissAfterServerDeletion) { _, shouldDismiss in
                if shouldDismiss == true { closeNote() }
            }
            .onChange(of: showNoteTabsBar) { _, _ in refreshOpenNoteTabListNonEmpty() }
            .onChange(of: activeOpenTabId) { _, newTab in
                if let newTab {
                    LastActiveOpenTabStore.set(newTab, profileId: appState.activeProfile?.id)
                } else {
                    LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openNoteTabsChanged)) { _ in
                refreshOpenNoteTabListNonEmpty()
                validateOrphanedActiveOpenTabId()
            }
            .onAppear {
                noteWorkspace?.visibleNoteId = activeNoteId
                noteWorkspace?.visibleNoteInstanceId = paneInstanceId
                // Leaving a linked note that was mid-edit doesn't change this note's own value.
                noteWorkspace?.isEditingNote = viewModel?.isEditing == true
                noteWorkspace?.editorKeepsTabs = editorKeepsTabsOnPad
                refreshOpenNoteTabListNonEmpty()
                if showNoteTabsBar, let t = activeOpenTabId { LastActiveOpenTabStore.set(t, profileId: appState.activeProfile?.id) }
                if showNoteTabsBar, retargetActiveOpenTab { restoreActiveOpenTabToCurrentNoteIfDrifted() }
            }
            .onDisappear {
                persistReadScrollFractionForActiveOpenTab()
                viewModel?.persistEditingDraftIfNeeded()
                if let vm = viewModel { autosaveNow(vm: vm) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background || phase == .inactive {
                    persistReadScrollFractionForActiveOpenTab()
                    viewModel?.persistEditingDraftIfNeeded()
                    if let vm = viewModel { autosaveNow(vm: vm) }
                } else if phase == .active, let vm = viewModel {
                    // A widget or Shortcut may have changed the note meanwhile.
                    takeOutsideChange(vm)
                }
            }
            .onChange(of: appState.activeProfile?.id) { _, _ in
                closeNote()
            }
            .onChange(of: navigateToNoteId) { oldValue, newValue in
                guard oldValue != nil, newValue == nil else { return }
                if showNoteTabsBar, retargetActiveOpenTab { restoreActiveOpenTabToCurrentNoteIfDrifted() }
            }
            .overlay { bodyChangeListeners }
    }

    /// Saves whichever editor is open, fetching the latest state from its web view first.
    /// - Parameter completion: `true` once the note is saved, or when there was nothing to save because the
    ///   editor hadn't loaded, so it's fine to leave; `false` when saving failed and the editor stays open.
    private func saveEditedContent(vm: NoteDetailViewModel, note: NoteItem, completion: ((Bool) -> Void)? = nil) {
        switch note.type {
        case .canvas:
            saveCanvasContent(vm: vm, completion: completion)
        case .spreadsheet:
            saveSpreadsheetContent(vm: vm, completion: completion)
        case .mindMap:
            saveMindMapContent(vm: vm, completion: completion)
        default:
            saveRichTextContent(vm: vm, completion: completion)
        }
    }

    // MARK: - Autosave and Back saving (issue #26)

    /// Restarts the countdown after an edit: the note saves once editing pauses for the chosen delay.
    private func scheduleAutosave(vm: NoteDetailViewModel) {
        guard noteEditorAutosave, vm.isEditing else { return }
        autosaveTask?.cancel()
        let delay = NoteEditorSaving.autosaveDelay(forStored: noteEditorAutosaveDelay)
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            autosaveEditedContent(vm: vm)
        }
    }

    private func cancelScheduledAutosave() {
        autosaveTask?.cancel()
        autosaveTask = nil
    }

    /// Reads the open editor's latest content and saves it without leaving the editor.
    private func autosaveEditedContent(vm: NoteDetailViewModel, userRequested: Bool = false) {
        guard vm.isEditing, let note = vm.note else { return }
        switch note.type {
        case .text:
            guard let wv = editorWebView else {
                vm.autosaveRichText(freshHTML: nil, userRequested: userRequested)
                return
            }
            let tabId = editorIsNoteScreen(vm) ? openTabShowingThisNote : nil
            wv.evaluateJavaScript(Self.richTextEditorSavePayloadScript) { result, _ in
                DispatchQueue.main.async {
                    // The editor may be gone by now (Back, another tab): its page has to last until it answered.
                    withExtendedLifetime(wv) {
                        let (html, fraction) = Self.parseRichTextEditorSavePayload(result)
                        // Until the page has reported how it writes the note, its HTML can't be told from an edit.
                        vm.autosaveRichText(freshHTML: vm.isEditorContentUp ? html : nil, userRequested: userRequested)
                        if html != nil, let fraction { rememberEditorScroll(fraction, vm: vm, tabId: tabId) }
                    }
                }
            }
        case .canvas:
            // The SVG preview uploads when the editor closes, not on every autosave.
            canvasEditorBridge.getSceneData { json, _ in
                DispatchQueue.main.async { vm.autosaveCanvas(json: json) }
            }
        case .mindMap:
            mindMapEditorBridge.getMapData { json in
                DispatchQueue.main.async { vm.autosaveMindMap(json: json) }
            }
        case .spreadsheet:
            spreadsheetEditorBridge.getWorkbook { json in
                DispatchQueue.main.async { vm.autosaveSpreadsheet(json: json) }
            }
        default:
            vm.autosaveEditedBody(vm.editableContent, userRequested: userRequested)
        }
    }

    /// The editor may be going away (or the app leaving the foreground): save now instead of waiting.
    private func autosaveNow(vm: NoteDetailViewModel) {
        guard vm.isEditing, saveKeepsEditorOpen(vm) else { return }
        cancelScheduledAutosave()
        // Reading an untouched drawing back would upload it for nothing (see `isDrawingEditor`).
        guard !vm.isDrawingEditor || vm.autosaveStatus == .edited else { return }
        // A draft the note opened with by itself goes up too; the reading view's banner never asked about it.
        let savesDraft = editorIsNoteScreen(vm)
        vm.autosaveLatestKnownContent(userRequested: savesDraft)
        autosaveEditedContent(vm: vm, userRequested: savesDraft)
    }

    /// Leaves the editor. Back (or ⌘[) shows the note, or leaves it when the editor is what it opens in. With Autosave
    /// or Back Button Saves on, and always in such an editor, it saves first, so the note shows the edit straight away;
    /// otherwise what was typed stays as a draft.
    /// - Parameter exit: Where to; `nil` for where Back leads.
    private func leaveEditor(vm: NoteDetailViewModel, to exit: EditorExit? = nil) {
        guard vm.isEditing else {
            dismiss()
            return
        }
        // A tab's own note and the iPad pane have nothing to go back to.
        let exit = exit ?? (editorIsNoteScreen(vm) && !opensNotesOnNotesTab && onClose == nil ? .note : .readingView)
        if editorIsNoteScreen(vm), vm.isDrawingEditor, vm.autosaveStatus == .idle, !vm.editSessionStartedFromDraft {
            // Nothing was drawn (see `isDrawingEditor`).
            if exit == .note { dismiss() } else { vm.closeEditorKeepingDraft() }
            return
        }
        guard savesWhenLeavingEditor(vm), !vm.resumedDraftIsUnchanged || editorIsNoteScreen(vm), let note = vm.note else {
            closeEditorKeepingDraft(vm: vm)
            return
        }
        guard !isLeavingEditor else { return }
        if vm.mediaUploadStatus != nil {
            // Saving now would miss the photos still uploading.
            leaveEditorAfterMediaUpload = exit
            return
        }
        cancelScheduledAutosave()
        isLeavingEditor = true
        // A failed save leaves the editor open, with the error showing.
        saveEditedContent(vm: vm, note: note) { left in
            isLeavingEditor = false
            if left, exit == .note { dismiss() }
        }
    }

    private func closeEditorKeepingDraft(vm: NoteDetailViewModel) {
        guard vm.note?.type == .text, let wv = editorWebView else {
            vm.closeEditorKeepingDraft()
            return
        }
        // The editor's last keystrokes may not have been reported yet.
        wv.evaluateJavaScript(Self.richTextEditorSavePayloadScript) { result, _ in
            DispatchQueue.main.async {
                let (html, fraction) = Self.parseRichTextEditorSavePayload(result)
                if let fraction {
                    queueReadOnlyScrollRestoreAfterRichTextSave(fraction: fraction)
                }
                vm.closeEditorKeepingDraft(freshHTML: html)
            }
        }
    }

    /// iPad: another note was picked in the sidebar while this one is being edited
    /// (`WorkspaceCommand.saveBeforeLeaving`). Saves first when Autosave or Back Button Saves is on.
    private func saveBeforeLeavingPane() {
        guard let noteWorkspace else { return }
        guard let vm = viewModel, vm.isEditing, savesWhenLeavingEditor(vm),
              !vm.resumedDraftIsUnchanged || editorIsNoteScreen(vm), let note = vm.note,
              !(editorIsNoteScreen(vm) && hasNothingToSaveYet(vm)),
              vm.mediaUploadStatus == nil, !isLeavingEditor
        else {
            // Nothing to save here, or photos still uploading: leave as before, keeping a draft.
            noteWorkspace.finishLeavingEditor()
            return
        }
        cancelScheduledAutosave()
        isLeavingEditor = true
        saveEditedContent(vm: vm, note: note) { canLeave in
            isLeavingEditor = false
            if canLeave {
                noteWorkspace.finishLeavingEditor()
            } else {
                noteWorkspace.stayInEditor()
            }
        }
    }

    /// The open editor can't hold an edit: a drawing nobody touched (see `isDrawingEditor`), or a page still loading.
    private func hasNothingToSaveYet(_ vm: NoteDetailViewModel) -> Bool {
        guard vm.autosaveStatus == .idle, !vm.editSessionStartedFromDraft else { return false }
        return vm.isDrawingEditor || !vm.isEditorContentUp
    }

    /// Under the title while editing with Autosave on, or in an editor that is its note's screen.
    private func autosaveStatusText(_ vm: NoteDetailViewModel) -> String? {
        guard vm.isEditing, saveKeepsEditorOpen(vm) else { return nil }
        switch vm.autosaveStatus {
        case .idle:
            return nil
        case .edited:
            return String(localized: "Edited", comment: "Editor status under the note title: changes not autosaved yet")
        case .saved:
            return vm.isOnline
                ? String(localized: "Saved", comment: "Editor status under the note title: changes autosaved")
                : String(localized: "Saved on this device", comment: "Editor status under the note title: autosaved while offline; uploads when back online")
        }
    }

    /// iPad keyboard / menu-bar commands for the note on screen (see `TrinoteCommands`). Commands that
    /// don't apply right now (Save while reading, Edit while editing…) do nothing.
    private func handleWorkspaceCommand(_ command: WorkspaceCommand) {
        if command == .saveBeforeLeaving {
            saveBeforeLeavingPane()
            return
        }
        guard let vm = viewModel, let note = vm.note else { return }
        switch command {
        case .newNote:
            guard !vm.isEditing || editorIsNoteScreen(vm) else { return }
            vm.showCreateChild = true
        case .editNote:
            guard !vm.isEditing, note.isContentEditable, !vm.needsProtectedSession else { return }
            vm.startEditing()
        case .saveNote:
            guard vm.isEditing, !vm.isSaving else { return }
            if editorIsNoteScreen(vm) {
                saveFromSaveButton(vm: vm)
            } else {
                saveEditedContent(vm: vm, note: note)
            }
        case .findInNote:
            guard !vm.isEditing, note.type.supportsReadOnlyOnPageFind else { return }
            findControl.isPresented = true
        case .changeNoteType:
            guard !vm.isEditing, vm.canChangeNoteType, canEditOnServer(vm) else { return }
            showNoteTypePicker = true
        case .editAttributes:
            guard !vm.isEditing, !vm.needsProtectedSession else { return }
            attributesSheet = .attributes
        case .back:
            // Only a linked note pushed inside the pane has somewhere to go back to.
            guard onClose == nil else { return }
            if vm.isEditing {
                leaveEditor(vm: vm)
            } else {
                dismiss()
            }
        case .saveBeforeLeaving, .jumpToNote, .showSection, .focusSearch, .toggleSidebar, .nextTab, .previousTab, .closeTab:
            break
        }
    }

    /// Leaves this note: the iPad pane root asks the pane to show `next` (or nothing); anywhere else the
    /// note is popped or dismissed.
    private func closeNote(showing next: NoteRoute? = nil) {
        if let onClose {
            onClose(next)
        } else {
            dismiss()
        }
    }

    /// The parent to show in the iPad pane after deleting this note, as Trilium does. `nil` at top level.
    private func parentRouteForClose(_ vm: NoteDetailViewModel) -> NoteRoute? {
        guard onClose != nil else { return nil }
        let crumbs = vm.breadcrumbs
        guard let index = crumbs.firstIndex(where: { $0.noteId == vm.noteId }), index > 0 else { return nil }
        let parent = crumbs[index - 1]
        guard parent.noteId != "root" else { return nil }
        return NoteRoute(noteId: parent.noteId, title: parent.title)
    }

    private func refreshOpenNoteTabListNonEmpty() {
        guard let p = appState.activeProfile?.id else {
            openNoteTabListNonEmpty = false
            return
        }
        let n = PersistenceManager.shared.openNoteTabCount(serverProfileId: p)
        openNoteTabListNonEmpty = n > 0
    }

    /// Type-erased so the lifecycle modifiers and covers above it build on a short type (see the note above
    /// `noteContentBase`).
    private var bodyCore: AnyView {
        AnyView(bodyCoreContent)
    }

    @ViewBuilder
    private var bodyCoreContent: some View {
        Group {
            if let viewModel {
                noteContent(viewModel)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationBarBackButtonHidden(usesEditorBackButton)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isLandscapeTyping ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            if usesEditorBackButton, onClose == nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if let vm = viewModel {
                            leaveEditor(vm: vm)
                        } else {
                            dismiss()
                        }
                    } label: {
                        if isLeavingEditor || leaveEditorAfterMediaUpload != nil {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(String(localized: "Back", comment: "Back from note detail"), systemImage: "chevron.left")
                                .labelStyle(.iconOnly)
                        }
                    }
                    .disabled(isLeavingEditor || leaveEditorAfterMediaUpload != nil)
                    .accessibilityLabel(String(localized: "Back", comment: "Back button on note detail"))
                }
            }
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        // Only once the server check is done: while it's still running the note isn't offline.
                        if let vm = viewModel, !vm.serverVerified, vm.serverCheckFinished, vm.note != nil {
                            Image(systemName: "icloud.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let vm = viewModel, let refusal = vm.uploadRefusal {
                            uploadRefusalButton(vm: vm, refusal: refusal)
                        }
                        Text(principalTitleText)
                            .font(.headline)
                            .lineLimit(1)
                            .foregroundStyle(principalBarTitleForegroundColor)
                    }
                    if let vm = viewModel, let status = autosaveStatusText(vm) {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .sheet(item: $noteDetailShareURLSheetItem) { item in
            ShareSheet(items: [item.url])
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Shown while the server refuses this note's saved changes: they stay on the device and go up at every sync.
    private func uploadRefusalButton(vm: NoteDetailViewModel, refusal: String) -> some View {
        Button {
            showUploadRefusal = true
        } label: {
            Image(systemName: "exclamationmark.icloud")
                .font(.caption)
                .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Changes not saved on the server", comment: "VoiceOver: note whose saved changes the server refused"))
        .popover(isPresented: $showUploadRefusal) {
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "Not Saved on the Server", comment: "Title: the server refused a note's saved changes"))
                    .font(.headline)
                Text(String(
                    localized: "Your changes to this note are kept on this device, but the server refused them. Trinote tries again at every sync.",
                    comment: "The server refused a note's saved changes"
                ))
                .font(.subheadline)
                Text(refusal)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack {
                    Spacer()
                    Button(String(localized: "Try Again", comment: "Retry uploading a note's refused changes")) {
                        showUploadRefusal = false
                        Task { await vm.retryRefusedUpload() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(idealWidth: 340, maxWidth: 380)
            .padding()
            .presentationCompactAdaptation(.popover)
        }
    }

    private func initialLoad() async {
        if viewModel == nil {
            // Mask before the first content paint whenever we already know a mid-note scroll
            // restore is coming — otherwise cached HTML flashes, then the spinner covers it.
            seedReadScrollRevealBeforeContentPaint(for: activeNoteId)
            let vm = NoteDetailViewModel(noteId: activeNoteId, appState: appState, seedChildSummaries: seedChildSummaries)
            beginOpeningInEditor(vm)
            viewModel = vm
            if showNoteTabsBar, retargetActiveOpenTab { eagerRetargetActiveOpenTabFromCache() }
            async let loadTask: () = vm.load()
            async let contentTask: () = vm.loadContent()
            async let attachTask: () = vm.loadAttachments()
            async let childTask: () = vm.loadChildNotes()
            await loadTask
            // Flip into edit mode as soon as `note` is available so SwiftUI never renders the read
            // layout for a frame before the editor takes over. Only the new-note flow sets
            // `startInEditMode` (TreeView.noteEditDestination), so `editableContent` being empty at
            // this point is correct — there's no existing content to wait on. A tab switch in this view shows another note.
            if startInEditMode, activeNoteId == noteId, vm.note != nil {
                vm.startEditing()
            }
            openEditorIfWaiting(vm)
            await contentTask
            finishOpeningInEditor(vm)
            takeOutsideChange(vm)
            _ = await (attachTask, childTask)
            await vm.prefetchChildNotesForGeoMapBookIfNeeded()
        }
        if showNoteTabsBar { reconcileOpenTabsAfterLoad() }
    }

    /// Resolves the open-tab scroll fraction for `noteId` and arms the reveal mask *before*
    /// `viewModel` publishes body HTML, so the first frame never paints mid-restore content.
    private func seedReadScrollRevealBeforeContentPaint(for noteId: String) {
        guard showNoteTabsBar, let p = appState.activeProfile?.id else { return }
        let pm = PersistenceManager.shared
        // A tab's saved position belongs to the note it shows. The last active tab usually shows the
        // previous note (it's retargeted to this one after load), so borrowing its position would mask
        // this note until the restore gave up.
        func tabShowingThisNote(_ id: String) -> String? {
            guard let tab = try? pm.fetchOpenNoteTab(id: id, serverProfileId: p) else { return nil }
            guard tab.noteId == noteId else { return nil }
            return id
        }
        let tabId: String? = {
            if let t = activeOpenTabId ?? openTabId, let id = tabShowingThisNote(t) {
                return id
            }
            if !persistedLastActiveOpenTabId.isEmpty, let id = tabShowingThisNote(persistedLastActiveOpenTabId) {
                return id
            }
            return try? pm.findPreferredOpenTabId(for: noteId, serverProfileId: p)
        }()
        guard let tabId else { return }
        applyReadScrollStateFromStoreForOpenTabId(tabId)
    }

    /// Synchronously retargets the active open tab to `activeNoteId` using cached metadata, so the tab strip updates immediately when navigating instead of waiting for the destination note's network/file load.
    private func eagerRetargetActiveOpenTabFromCache() {
        guard let p = appState.activeProfile?.id else { return }
        let pm = PersistenceManager.shared
        guard pm.openNoteTabCount(serverProfileId: p) > 0 else { return }

        var tabId: String? = activeOpenTabId
        if tabId == nil, let o = self.openTabId,
           (try? pm.fetchOpenNoteTab(id: o, serverProfileId: p)) != nil {
            tabId = o
        }
        if tabId == nil, !persistedLastActiveOpenTabId.isEmpty,
           (try? pm.fetchOpenNoteTab(id: persistedLastActiveOpenTabId, serverProfileId: p)) != nil {
            tabId = persistedLastActiveOpenTabId
        }
        if tabId == nil, let m = try? pm.mostRecentlyAddedOpenNoteTabId(serverProfileId: p) {
            tabId = m
        }

        guard let t = tabId,
              let row = try? pm.fetchOpenNoteTab(id: t, serverProfileId: p),
              row.noteId != activeNoteId else { return }

        let cached = try? pm.fetchCachedNote(id: activeNoteId, serverProfileId: p)
        let resolvedTitle: String = {
            if let c = cached, !c.readableTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return c.readableTitle }
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? row.title : title
        }()
        let resolvedType = cached?.noteType ?? row.noteType

        do {
            try pm.retargetOpenNoteTab(
                id: t,
                to: activeNoteId,
                title: resolvedTitle,
                noteType: resolvedType,
                serverProfileId: p
            )
            // The saved position was the previous note's; applied after load it would open this note partway down
            // (or under the reveal cover until the restore gave up, when this note is shorter).
            OpenTabSessionStore.clearReadScrollState(for: t)
        } catch {}
        if activeOpenTabId == nil { activeOpenTabId = t }
    }

    private func reconcileOpenTabsAfterLoad() {
        guard showNoteTabsBar, let p = appState.activeProfile?.id, let n = viewModel?.note else { return }
        let pm = PersistenceManager.shared
        let count = pm.openNoteTabCount(serverProfileId: p)
        refreshOpenNoteTabListNonEmpty()

        if !retargetActiveOpenTab {
            if count == 0 {
                if let newId = try? pm.ensureFirstOpenNoteTabIfEmpty(
                    noteId: n.noteId, title: n.title, noteType: n.type.rawValue, serverProfileId: p
                ) { activeOpenTabId = newId }
            } else {
                if activeOpenTabId == nil, !persistedLastActiveOpenTabId.isEmpty,
                   (try? pm.fetchOpenNoteTab(id: persistedLastActiveOpenTabId, serverProfileId: p)) != nil {
                    activeOpenTabId = persistedLastActiveOpenTabId
                }
                if activeOpenTabId == nil, let t = try? pm.findPreferredOpenTabId(
                    for: n.noteId, serverProfileId: p
                ) { activeOpenTabId = t }
            }
            if let t = activeOpenTabId { applyReadScrollStateFromStoreForOpenTabId(t) }
            return
        }

        if count == 0 {
            if let newId = try? pm.ensureFirstOpenNoteTabIfEmpty(
                noteId: n.noteId, title: n.title, noteType: n.type.rawValue, serverProfileId: p
            ) { activeOpenTabId = newId }
            if let t = activeOpenTabId { applyReadScrollStateFromStoreForOpenTabId(t) }
            return
        }

        if let cur = activeOpenTabId, (try? pm.fetchOpenNoteTab(id: cur, serverProfileId: p)) != nil {
            resolveRetargetToCurrentNote(pm: pm, p: p, n: n, tabId: cur)
            return
        }

        if let o = self.openTabId, (try? pm.fetchOpenNoteTab(id: o, serverProfileId: p)) != nil {
            activeOpenTabId = o
            resolveRetargetToCurrentNote(pm: pm, p: p, n: n, tabId: o)
            return
        }

        if !persistedLastActiveOpenTabId.isEmpty,
           (try? pm.fetchOpenNoteTab(id: persistedLastActiveOpenTabId, serverProfileId: p)) != nil {
            activeOpenTabId = persistedLastActiveOpenTabId
        }
        if activeOpenTabId == nil, let m = try? pm.mostRecentlyAddedOpenNoteTabId(serverProfileId: p) {
            activeOpenTabId = m
        }
        if let t = activeOpenTabId { resolveRetargetToCurrentNote(pm: pm, p: p, n: n, tabId: t) }
    }

    /// Re-runs after popping back from a pushed sub-note so the active tab points at *this* view's note again. Skips work if the tab already matches; never moves this view's scroll position.
    private func restoreActiveOpenTabToCurrentNoteIfDrifted() {
        guard let p = appState.activeProfile?.id,
              let n = viewModel?.note,
              let t = activeOpenTabId else { return }
        let pm = PersistenceManager.shared
        guard let row = try? pm.fetchOpenNoteTab(id: t, serverProfileId: p) else { return }
        if row.noteId == n.noteId { return }
        do {
            try pm.retargetOpenNoteTab(
                id: t,
                to: n.noteId,
                title: n.title,
                noteType: n.type.rawValue,
                serverProfileId: p
            )
            // The tab still holds the pushed note's position; this view kept its own, so store that.
            persistReadScrollPosition(for: t)
        } catch {}
    }

    private func resolveRetargetToCurrentNote(
        pm: PersistenceManager, p: String, n: NoteItem, tabId: String
    ) {
        guard let row = try? pm.fetchOpenNoteTab(id: tabId, serverProfileId: p) else { return }
        if row.noteId == n.noteId {
            applyReadScrollStateFromStoreForOpenTabId(tabId)
            return
        }
        do {
            try pm.retargetOpenNoteTab(
                id: tabId,
                to: n.noteId,
                title: n.title,
                noteType: n.type.rawValue,
                serverProfileId: p
            )
        } catch {}
        OpenTabSessionStore.clearReadScrollState(for: tabId)
        scrollTracking.fraction = 0
        readOnlyScrollFractionPendingRestore = nil
        isReadOnlyScrollRevealPending = false
        lastAppliedReadScrollTabId = tabId
    }

    /// Opens a note from this screen: pushed here, or on the Notes tab when this screen is a tab's fixed root
    /// (Pinned Note, Calendar), so that tab keeps showing its own note.
    /// A link pointing inside a note: this note scrolls to the place, another opens at it.
    private func openNoteJump(noteId: String, target: NoteJumpTarget, vm: NoteDetailViewModel) {
        if noteId == vm.noteId {
            findControl.jump(to: target)
            return
        }
        appState.pendingNoteJump = PendingNoteJump(noteId: noteId, target: target)
        openLinkedNote(noteId)
    }

    /// Lands on the place a link was pointing at once this note can show it.
    private func consumePendingNoteJumpIfNeeded() {
        if let vm = viewModel, vm.note != nil, !vm.isLoading, !vm.needsProtectedSession, let attachmentId = vm.consumePendingAttachmentLink() {
            Task { await presentLinkedAttachment(attachmentId, vm: vm) }
            return
        }
        // A Markdown note's preview carries the ids of Trilium's block markers, so a link lands there too.
        guard let vm = viewModel, let note = vm.note, note.type == .text || note.isMarkdown,
              !vm.isEditing, !vm.needsProtectedSession, !vm.isLoadingContent, vm.contentString != nil,
              let target = vm.consumePendingNoteJump()
        else { return }
        // The link decides where the note scrolls, not the open tab's saved position.
        if readOnlyScrollFractionPendingRestore != nil || isReadOnlyScrollRevealPending {
            readOnlyScrollFractionPendingRestore = nil
            isReadOnlyScrollRevealPending = false
            finishFloatingEditScrollSettling(vm: vm, note: note)
        }
        findControl.jump(to: target)
    }

    /// The attachment a `trilium://` link names, over its note.
    private func presentLinkedAttachment(_ attachmentId: String, vm: NoteDetailViewModel) async {
        guard let item = await vm.prepareAttachmentPreview(attachmentId: attachmentId),
              let presenter = NavigationControllerFinder.topViewController() else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(AttachmentPreviewView(item: item) { [weak host] in host?.dismiss(animated: true) }.environment(appState))
        host.modalPresentationStyle = .fullScreen
        presenter.present(host, animated: true)
    }

    private func openLinkedNote(_ noteId: String) {
        if opensNotesOnNotesTab {
            appState.pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: ""))
        } else {
            navigateToNoteId = noteId
        }
    }

    /// Opens a note this screen just created in the editor (same routing as `openLinkedNote`).
    private func openCreatedNoteForEdit(noteId: String, title: String) {
        if opensNotesOnNotesTab {
            appState.pendingExternalOpen = .edit(NoteNavItem(noteId: noteId, title: title))
        } else {
            navigateToNoteForEdit = NoteEditTarget(noteId: noteId, title: title)
        }
    }

    /// A tab's saved position belongs to the note it shows. Opening a note from the tree keeps the last active
    /// tab selected while it still shows the previous note, so its position must neither be applied to this
    /// note nor overwritten by it.
    private func openTab(_ id: String, shows noteId: String) -> Bool {
        guard let p = appState.activeProfile?.id,
              let tab = try? PersistenceManager.shared.fetchOpenNoteTab(id: id, serverProfileId: p)
        else { return false }
        return tab.noteId == noteId
    }

    /// - Parameter expectedNoteId: The note the tab should show; defaults to the note on screen.
    private func applyReadScrollStateFromStoreForOpenTabId(_ id: String, showing expectedNoteId: String? = nil) {
        if lastAppliedReadScrollTabId == id { return }
        guard openTab(id, shows: expectedNoteId ?? activeNoteId) else { return }

        // Opened from a search match: the tab's saved position would scroll away from it.
        let skipsRestore = opensAtFindMatch && activeNoteId == noteId
        if !skipsRestore, let f = OpenTabSessionStore.readReadScrollFraction(for: id) {
            let offset = OpenTabSessionStore.readReadScrollOffset(for: id)
            scrollTracking.fraction = f
            scrollTracking.offset = offset
            readOnlyScrollFractionPendingRestore = f
            readOnlyScrollOffsetPendingRestore = offset.map { PendingReadScrollOffset(fraction: f, offset: $0) }
            isReadOnlyScrollRevealPending = f > Self.readOnlyScrollRevealMaskThreshold
        } else {
            scrollTracking.fraction = 0
            scrollTracking.offset = nil
            readOnlyScrollFractionPendingRestore = nil
            readOnlyScrollOffsetPendingRestore = nil
            isReadOnlyScrollRevealPending = false
        }
        lastAppliedReadScrollTabId = id
    }

    /// Fraction to persist: target restore position while layout is settling, else live scroll.
    private var readOnlyScrollFractionToPersist: CGFloat {
        readOnlyScrollFractionPendingRestore ?? scrollTracking.fraction
    }

    /// The pending restore's position in points, when it has one.
    private var pendingRestoreOffset: ReadScrollOffset? {
        guard let pending = readOnlyScrollOffsetPendingRestore,
              pending.fraction == readOnlyScrollFractionPendingRestore else { return nil }
        return pending.offset
    }

    /// Position in points to persist alongside `readOnlyScrollFractionToPersist` (same rule).
    private var readOnlyScrollOffsetToPersist: ReadScrollOffset? {
        readOnlyScrollFractionPendingRestore != nil ? pendingRestoreOffset : scrollTracking.offset
    }

    private func persistReadScrollPosition(for tabId: String) {
        OpenTabSessionStore.saveReadScrollFraction(readOnlyScrollFractionToPersist, for: tabId)
        OpenTabSessionStore.saveReadScrollOffset(readOnlyScrollOffsetToPersist, for: tabId)
    }

    /// Writes the current read-only scroll fraction for the active open tab (same store as tab switches).
    private func persistReadScrollFractionForActiveOpenTab() {
        guard let tabId = openTabShowingThisNote else { return }
        persistReadScrollPosition(for: tabId)
    }

    /// The open tab this note is shown in, if any.
    private var openTabShowingThisNote: String? {
        guard let tabId = activeOpenTabId ?? openTabId, openTab(tabId, shows: activeNoteId) else { return nil }
        return tabId
    }

    private func selectOpenNoteTab(_ tab: OpenNoteTabItem) {
        guard appState.activeProfile?.id == tab.serverProfileId else { return }
        if tab.noteId != activeNoteId, let vm = viewModel, vm.isEditing {
            // The editor goes with its note.
            vm.persistEditingDraftIfNeeded()
            autosaveNow(vm: vm)
        }
        // A tab's fixed root keeps its note: the open tab shows on the Notes tab instead of swapping in here.
        if opensNotesOnNotesTab, tab.noteId != activeNoteId {
            appState.pendingExternalOpen = .note(NoteNavItem(noteId: tab.noteId, title: tab.title, openTabId: tab.id))
            return
        }
        if let prev = activeOpenTabId, prev != tab.id {
            if openTab(prev, shows: activeNoteId) {
                persistReadScrollPosition(for: prev)
            }
            lastAppliedReadScrollTabId = prev
        }
        if tab.noteId == activeNoteId {
            if tab.id == activeOpenTabId { return }
            activeOpenTabId = tab.id
            applyReadScrollStateFromStoreForOpenTabId(tab.id)
            presentFloatingEditOnOpenTabSwitch()
            return
        }
        activeOpenTabId = tab.id
        applyReadScrollStateFromStoreForOpenTabId(tab.id, showing: tab.noteId)
        viewModel = nil
        // The next note mustn't save through this one's editor.
        editorWebView = nil
        activeNoteId = tab.noteId
    }

    private func handleOpenTabRemoved(_ removed: OpenNoteTabItem) {
        OpenTabSessionStore.clearReadScrollState(for: removed.id)
        guard removed.id == activeOpenTabId, let p = appState.activeProfile?.id else { return }
        activeOpenTabId = nil
        let all = (try? PersistenceManager.shared.fetchOpenNoteTabs(serverProfileId: p)) ?? []
        if all.isEmpty {
            LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
        } else if let n = viewModel?.note, let m = all.filter({ $0.noteId == n.noteId }).max(by: { $0.addedAt < $1.addedAt }) {
            selectOpenNoteTab(m)
        } else if let a = all.max(by: { $0.addedAt < $1.addedAt }) {
            selectOpenNoteTab(a)
        }
    }

    private func validateOrphanedActiveOpenTabId() {
        guard let p = appState.activeProfile?.id else { return }
        if PersistenceManager.shared.openNoteTabCount(serverProfileId: p) == 0 {
            activeOpenTabId = nil
            LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
            return
        }
        guard let t = activeOpenTabId else { return }
        if (try? PersistenceManager.shared.fetchOpenNoteTab(id: t, serverProfileId: p)) != nil { return }
        activeOpenTabId = nil
        guard let n = viewModel?.note else { return }
        if let u = try? PersistenceManager.shared.findPreferredOpenTabId(
            for: n.noteId, serverProfileId: p
        ), let row = try? PersistenceManager.shared.fetchOpenNoteTab(id: u, serverProfileId: p) {
            selectOpenNoteTab(row)
        } else {
            LastActiveOpenTabStore.set("", profileId: appState.activeProfile?.id)
        }
    }

    @ViewBuilder
    private var bodyChangeListeners: some View {
        let needsProtected: Bool? = viewModel?.needsProtectedSession
        let protectedActive: Bool = appState.protectedSessionActive
        let content: String? = viewModel?.contentString
        let loading: Bool? = viewModel?.isLoadingContent
        let editing: Bool? = viewModel?.isEditing

        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: noteWorkspace?.commandRequest) { _, request in
                guard let request, noteWorkspace?.visibleNoteInstanceId == paneInstanceId else { return }
                handleWorkspaceCommand(request.command)
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteOfflineNoteIdReplaced)) { notification in
                guard let from = notification.userInfo?["from"] as? String,
                      let to = notification.userInfo?["to"] as? String,
                      from == activeNoteId
                else { return }
                // Migrate the existing view model in place rather than tearing it down. Rebuilding
                // would unmount the (possibly already open) editor and re-run `initialLoad`, producing
                // the "detail → editor → detail → editor" flash users see right after creating a note.
                viewModel?.migrateAfterOfflineIdReplacement(to: to)
                activeNoteId = to
            }
            .onChange(of: needsProtected) { _, needs in
                if needs == false { protectedDocumentPassword = "" }
                if let vm = viewModel {
                    if needs == true { closeEditorOfLockedNote(vm) } else { openEditorIfWaiting(vm) }
                }
                if needs == false, pendingFindQuery != nil {
                    findDeepLinkConsumed = false
                    consumeFindDeepLinkIfNeeded()
                }
            }
            .onChange(of: protectedActive) { _, active in
                guard let vm = viewModel else { return }
                Task {
                    // Opened from another note, or reopened after a relaunch: this note's overlay goes too.
                    if active, vm.needsProtectedSession {
                        vm.needsProtectedSession = false
                        await vm.loadContent()
                    }
                    await vm.resyncNoteTitlesWithProtectedSession()
                }
            }
            .onChange(of: content) { _, _ in
                if let vm = viewModel { openEditorIfWaiting(vm) }
                consumeFindDeepLinkIfNeeded()
                consumePendingNoteJumpIfNeeded()
            }
            .onChange(of: loading) { _, isLoading in
                if isLoading == false {
                    if let vm = viewModel { openEditorIfWaiting(vm) }
                    consumeFindDeepLinkIfNeeded()
                    consumePendingNoteJumpIfNeeded()
                }
            }
            .onChange(of: editing) { _, isEditing in
                if isEditing == true {
                    findDeepLinkConsumed = true
                }
            }
            .onChange(of: appState.syncManager.phase) { _, phase in
                guard phase == .done else { return }
                guard let vm = viewModel else { return }
                takeOutsideChange(vm)
                Task {
                    await vm.loadChildNotes()
                    guard let n = vm.note,
                          isGeoMapNote(n, contentString: vm.contentString, vm: vm) else { return }
                    loadGeoMapPins(vm: vm, note: n)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteTreeShouldRefresh)) { notification in
                guard let vm = viewModel, let n = vm.note,
                      isGeoMapNote(n, contentString: vm.contentString, vm: vm) else { return }
                if let rid = notification.userInfo?["noteId"] as? String {
                    guard rid == n.noteId || vm.childNotes.contains(where: { $0.noteId == rid }) else { return }
                } else {
                    return
                }
                Task {
                    loadGeoMapPins(vm: vm, note: n)
                }
            }

        if let vm = viewModel {
            OpenEditorListeners(
                viewModel: vm,
                keyboardRaised: $editorKeyboardRaised,
                asksForTitle: $showRenameAlert,
                onOutsideChange: { takeOutsideChange(vm) },
                onLeavingServer: { autosaveNow(vm: vm) }
            )
        }
    }

    /// Opens the find bar and jumps to a match after the note body is available (search → note deep link).
    private func consumeFindDeepLinkIfNeeded() {
        guard !findDeepLinkConsumed else { return }
        guard let q = pendingFindQuery, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let idx = pendingFindMatchIndex, idx >= 1,
              let vm = viewModel, let note = vm.note,
              note.type.supportsReadOnlyOnPageFind,
              !vm.isEditing,
              !vm.needsProtectedSession,
              !vm.isLoadingContent,
              vm.contentString != nil
        else { return }
        findDeepLinkConsumed = true
        // The match decides where the note scrolls, not the open tab's saved position.
        if readOnlyScrollFractionPendingRestore != nil || isReadOnlyScrollRevealPending {
            readOnlyScrollFractionPendingRestore = nil
            isReadOnlyScrollRevealPending = false
            finishFloatingEditScrollSettling(vm: vm, note: note)
        }
        findControl.prepareFindDeepLink(findQuery: q, matchIndex1Based: idx)
    }

    /// Opened from a search match (see `consumeFindDeepLinkIfNeeded`).
    private var opensAtFindMatch: Bool {
        pendingFindQuery != nil && pendingFindMatchIndex != nil
    }

    private var fileDropHint: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                Label(
                    String(localized: "Drop to Attach to This Note", comment: "iPad: file dragged over a note"),
                    systemImage: "paperclip"
                )
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
            }
            .padding(8)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// Maximum Content Width setting (iPad); the note column is centered within it.
    private var contentWidthLimit: CGFloat {
        NoteContentWidth.limit(forStored: noteMaxContentWidth)
    }

    @ViewBuilder
    private func readOnlyNoteSurface(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    editorStatusBanner(vm)
                    draftBanner(vm)
                    breadcrumbsBar(vm)
                    titleSection(vm, note: note)
                    // Trilium's promoted attributes sit under the title.
                    PromotedAttributesSection(viewModel: vm)
                    Divider()
                    notesEditedOnDaySection(vm)
                    noteBody(vm, note: note, findControl: findControl)
                    // A grid, list or dashboard draws the children itself.
                    if collectionViewToRender(note, vm: vm) == nil {
                        childNotesSection(vm)
                    }

                    if vm.showDetails, !usesNoteInspector {
                        attachmentsSection(vm)
                        metadataSection(note, vm: vm)
                    }

                    if readingClearanceShown(vm, note: note) {
                        // Under a code body that fills the screen, the clearance carries on its background.
                        Color.clear
                            .frame(height: readingClearance)
                            .background {
                                if codeBodyFillReserve(vm, note: note) != nil {
                                    CodeBodyClearance(mime: note.mime, isIconPack: note.isIconPackNote)
                                }
                            }
                    }
                }
                .background(
                    ZStack {
                        NoteDetailScrollOffsetReader { y, _, fraction, width in
                            if readOnlyScrollFractionPendingRestore == nil {
                                scrollTracking.fraction = fraction
                                scrollTracking.offset = ReadScrollOffset(offsetY: y, layoutWidth: width)
                            }
                            updateFloatingEditVisibility(
                                contentOffsetY: y,
                                vm: vm,
                                note: note
                            )
                        }
                        NoteDetailReadOnlyScrollRestoration(
                            fraction: readOnlyScrollFractionPendingRestore,
                            offset: pendingRestoreOffset
                        ) { outcome in
                            // Where the note actually is: a restore that gave up must not save its target back
                            // to the tab, or the next open waits under the cover again.
                            if let position = outcome.reachedFraction ?? readOnlyScrollFractionPendingRestore {
                                scrollTracking.fraction = position
                            }
                            scrollTracking.offset = outcome.reachedOffset ?? pendingRestoreOffset
                            readOnlyScrollFractionPendingRestore = nil
                            readOnlyScrollOffsetPendingRestore = nil
                            if isReadOnlyScrollRevealPending {
                                if outcome.immediate {
                                    // Already at the saved position on the note's first layout: show it as is.
                                    isReadOnlyScrollRevealPending = false
                                } else {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        isReadOnlyScrollRevealPending = false
                                    }
                                }
                            }
                            finishFloatingEditScrollSettling(vm: vm, note: note)
                        }
                    }
                    .frame(width: 0, height: 0)
                )
                .frame(maxWidth: contentWidthLimit)
                .frame(maxWidth: .infinity)
            }
            .simultaneousGesture(longPressToEditGesture(vm: vm, note: note))
            .opacity(isReadOnlyScrollRevealPending ? 0 : 1)

            if showFloatingEditButton && !isReadOnlyScrollRevealPending {
                floatingButtonRow(vm: vm, note: note)
                    .padding(.trailing, 16)
                    .padding(.bottom, findControl.isPresented ? 56 : 12)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .overlay {
            // Solid cover only — a ProgressView made opens feel like flash → spinner → content.
            if isReadOnlyScrollRevealPending {
                Color(uiColor: .systemBackground)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(
            of: [.data],
            delegate: NoteFileDropDelegate(
                isEnabled: noteWorkspace != nil && !vm.needsProtectedSession,
                isTargeted: $isFileDropTargeted,
                onFile: { data, mime, filename in
                    presentAttachmentUploadNamePrompt(data: data, mime: mime, filename: filename)
                }
            )
        )
        .overlay {
            if isFileDropTargeted {
                fileDropHint
            }
        }
        .animation(.easeInOut(duration: 0.22), value: findControl.isPresented)
        .refreshable { await vm.refreshFromPull() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if findControl.isPresented {
                FindOnPageBar(control: findControl)
            }
        }
        .onAppear {
            presentFloatingEditOnNoteOpen(vm: vm, note: note)
            scheduleFloatingEditScrollSettlingEndIfNeeded()
        }
        .onChange(of: note.noteId) { _, _ in
            presentFloatingEditOnNoteOpen(vm: vm, note: note)
            scheduleFloatingEditScrollSettlingEndIfNeeded()
        }
        .onChange(of: vm.isEditing) { _, editing in
            if editing {
                readOnlyScrollFractionPendingRestore = nil
                isReadOnlyScrollRevealPending = false
                findControl.close()
                floatingEditSettlingEndWorkItem?.cancel()
                floatingEditSettlingEndWorkItem = nil
                floatingEditScrollBaselineReady = false
                floatingEditIgnoreDirectionalScroll = true
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = false
                }
            } else if floatingChipsEligible(vm: vm, note: note) {
                presentFloatingEditOnNoteOpen(vm: vm, note: note)
                scheduleFloatingEditScrollSettlingEndIfNeeded()
            }
        }
        .onChange(of: vm.needsProtectedSession) { _, _ in
            // Locked, the edit button hides; the arrows stay to step past the note.
            refreshFloatingEditVisibility(vm: vm, note: note)
        }
        .onChange(of: noteEditorLongPressToEdit) { _, _ in
            refreshFloatingEditVisibility(vm: vm, note: note)
        }
        .onDisappear {
            findControl.unregisterAll()
        }
    }

    @ViewBuilder
    private func noteContent(_ vm: NoteDetailViewModel) -> some View {
        @Bindable var vm = vm
        if vm.isLoading && vm.note == nil {
            ProgressView(String(localized: "Loading note…", comment: "Note detail loading"))
        } else if let error = vm.error, vm.note == nil {
            ContentUnavailableView {
                Label(String(localized: "Error", comment: "Generic error title"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(String(localized: "Retry", comment: "Retry load")) { Task { await vm.load() } }
                    .buttonStyle(.bordered)
            }
        } else if let note = vm.note {
            noteContentDialogs(vm, note: note)
        }
    }

    // The loaded note screen is built in three type-erased layers: the body with its toolbar and first alerts, then
    // the sheets, then the confirmation dialogs. As one modifier chain, Debug builds copied the whole chain's view
    // value through every generic SwiftUI initializer on the way to the title, using about 1 MB of the iPhone's 1 MB
    // main-thread stack at launch (measured 2026-10-22: ~1,005 KB at titleSection as one chain, ~490 KB split). The
    // simulator's 8 MB stack never shows it. Add new modifiers to the layer they belong to, not to a longer chain.

    private func noteContentBase(_ vm: NoteDetailViewModel, note: NoteItem) -> AnyView {
        @Bindable var vm = vm
        _ = vm.geoMapDetectionTick
        return AnyView(
            VStack(spacing: 0) {
                // Each branch is type-erased: without AnyView the runtime has to demangle
                // every note mode's view type as one nested generic, which overflows the
                // main thread stack while instantiating the metadata.
                if vm.needsProtectedSession {
                    AnyView(protectedNoteOverlay(vm, note: note))
                } else if note.isCalendarRoot {
                    AnyView(calendarDetailView(vm, note: note))
                } else if isPresentationNote(note) {
                    // Check presentation before kanban: both are book collections; viewType must win.
                    AnyView(presentationDetailView(vm, note: note))
                } else if isKanbanNote(note) {
                    AnyView(kanbanDetailView(vm, note: note))
                } else if isGeoMapNote(note, contentString: vm.contentString, vm: vm) {
                    AnyView(geoMapDetailView(vm, note: note))
                } else if isEventCalendar(note, vm: vm) {
                    AnyView(eventCalendarDetailView(vm, note: note))
                } else if note.type == .noteMap {
                    AnyView(noteMapDetailView(vm, note: note))
                } else if vm.isEditing && note.type == .text {
                    AnyView(
                        VStack(spacing: 0) {
                            editorStatusBanner(vm)
                            notesEditedOnDaySection(vm, compact: true)
                            richTextEditingView(vm)
                                .id(vm.editorIdentity.opening)
                                .frame(maxWidth: contentWidthLimit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                        .background(Color(uiColor: .trinoteEditorCanvas).ignoresSafeArea(edges: [.bottom, .horizontal]))
                    )
                } else if vm.isEditing && (note.type == .code || note.type == .markdown) {
                    AnyView(
                        VStack(spacing: 0) {
                            editorStatusBanner(vm)
                            notesEditedOnDaySection(vm, compact: true)
                            codeEditingView(vm)
                                .id(vm.editorIdentity.opening)
                                .frame(maxWidth: contentWidthLimit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                        // As in reading: the controls on the page's background, the code on its own.
                        .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: [.bottom, .horizontal]))
                    )
                } else if vm.isEditing && note.type == .mermaid {
                    AnyView(mermaidEditingView(vm).id(vm.editorIdentity.opening))
                } else if vm.isEditing && note.type == .mindMap {
                    AnyView(mindMapEditingView(vm))
                } else if vm.isEditing && note.type == .canvas {
                    AnyView(canvasEditingView(vm).lightPaper(note.isAlwaysLight))
                } else if vm.isEditing && note.type == .spreadsheet && horizontalSizeClass == .regular {
                    AnyView(spreadsheetEditingView(vm).lightPaper(note.isAlwaysLight))
                } else if note.type == .llmChat {
                    AnyView(chatDetailView(vm, note: note))
                } else if note.type == .mindMap {
                    AnyView(mindMapReadOnlyView(vm, note: note))
                } else {
                    AnyView(readOnlyNoteSurface(vm, note: note))
                }
            }
            .toolbar { noteToolbar(vm, note: note) }
            // Only the iPad split layout shows the panel. Anywhere else `.inspector` would still wrap the note,
            // and its container keeps the open-note tabs bar's `safeAreaInset` from reaching it, which put the
            // floating edit button behind that bar.
            .notePanelInspector(enabled: noteWorkspace != nil, isPresented: noteInspectorBinding) {
                noteInspector(vm, note: note)
                    .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
            }
            .onAppear { loadFavoriteNoteIds() }
            .onChange(of: appState.activeProfile?.id) { _, _ in loadFavoriteNoteIds() }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteTreeShouldRefresh)) { _ in
                guard let vm = viewModel else { return }
                Task {
                    await vm.refreshDirectChildrenMetadataFromServer()
                    guard let n = vm.note else { return }
                    if isGeoMapNote(n, contentString: vm.contentString, vm: vm) {
                        loadGeoMapPins(vm: vm, note: n)
                    }
                }
            }
            .alert(String(localized: "Error", comment: "Save error alert"), isPresented: $vm.showSaveError) {
                Button(String(localized: "OK", comment: "Alert dismiss")) { vm.showSaveError = false }
            } message: {
                Text(vm.saveError ?? String(localized: "An unknown error occurred.", comment: "Generic error"))
            }
            .cancelEditingConfirmation(isPresented: $showCancelEditingConfirm) {
                discardNoteEditing(vm: vm, note: note)
            }
            .alert(
                String(localized: "Export Failed", comment: "Spreadsheet .xlsx export error title"),
                isPresented: Binding(
                    get: { spreadsheetXlsxExportError != nil },
                    set: { if !$0 { spreadsheetXlsxExportError = nil } }
                )
            ) {
                Button(String(localized: "OK", comment: "Alert dismiss")) { spreadsheetXlsxExportError = nil }
            } message: {
                Text(spreadsheetXlsxExportError ?? "")
            }
            .overlay(alignment: .top) {
                if isExportingSpreadsheetXlsx {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "Exporting to Excel…", comment: "Spreadsheet .xlsx export in progress"))
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .alert(
                String(localized: "Rename Attachment", comment: "Rename attachment alert title"),
                isPresented: Binding(
                    get: { attachmentRenameContext != nil },
                    set: { if !$0 { attachmentRenameContext = nil } }
                )
            ) {
                TextField(
                    String(localized: "Filename", comment: "Attachment rename basename field"),
                    text: $attachmentRenameBasename
                )
                Button(String(localized: "Cancel", comment: "Cancel"), role: .cancel) {
                    attachmentRenameContext = nil
                }
                Button(String(localized: "Rename", comment: "Rename attachment confirm")) {
                    applyAttachmentRename()
                }
                .disabled(attachmentRenameBasename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                if let ext = attachmentRenameContext?.fileExtension, !ext.isEmpty {
                    Text(String(localized: "Extension: .\(ext)", comment: "Attachment rename extension hint"))
                }
            }
            .attachmentUploadNamePrompt(
                pending: $pendingAttachmentUpload,
                basename: $pendingAttachmentUploadBasename
            ) { item, basename in
                guard let vm = viewModel else { return }
                Task { @MainActor in
                    await confirmPendingAttachmentUpload(item, basename: basename, vm: vm)
                }
            }
        )
    }

    /// The Run button's sheet, in its own type-erased layer: each layer of this screen's modifier chain adds to the
    /// main thread's stack in Debug builds (see `noteContentBase`).
    private func noteContentRunSheet(_ vm: NoteDetailViewModel, note: NoteItem) -> AnyView {
        @Bindable var vm = vm
        return AnyView(
            noteContentSheets(vm, note: note)
                .sheet(item: $vm.scriptRunSession) { session in
                    ScriptRunSheet(session: session)
                }
        )
    }

    private func noteContentSheets(_ vm: NoteDetailViewModel, note: NoteItem) -> AnyView {
        @Bindable var vm = vm
        return AnyView(
            noteContentBase(vm, note: note)
            .sheet(isPresented: $vm.showCreateChild) {
                CreateChildNoteSheet(viewModel: vm) { noteId, title in
                    openCreatedNoteForEdit(noteId: noteId, title: title)
                }
            }
            .sheet(isPresented: $showAppearancePicker) {
                NoteAppearancePickerSheet(
                    currentIconClass: note.iconClass,
                    currentColorLabel: note.colorLabelValue,
                    onSelectIcon: { iconClass in
                        Task { await vm.setNoteIconClass(iconClass) }
                    },
                    onSelectColor: { colorLabel in
                        Task { await vm.setNoteColor(colorLabel) }
                    }
                )
            }
            .sheet(isPresented: $showNoteTypePicker) {
                NoteTypePickerSheet(viewModel: vm)
                    .environment(appState)
            }
            .modifier(HandwritingConversionAlerts(
                isConfirming: $showConvertToHandwritingConfirm,
                skipped: $handwritingConversionSkipped,
                onConvert: {
                    Task {
                        if let skipped = await vm.convertToHandwriting(), skipped > 0 { handwritingConversionSkipped = skipped }
                    }
                }
            ))
            .sheet(isPresented: $showNoteAIChat) {
                if let note = vm.note {
                    NoteAIChatSheet(viewModel: vm, note: note) { noteId in
                        Task { @MainActor in
                            // After the sheet has gone, so the push isn't swallowed by its dismissal.
                            try? await Task.sleep(for: .milliseconds(350))
                            if noteId != vm.noteId { openLinkedNote(noteId) }
                        }
                    }
                    .environment(appState)
                }
            }
            .sheet(item: $attributesSheet) { kind in
                Group {
                    switch kind {
                    case .attributes: NoteAttributesSheet(viewModel: vm)
                    case .reminders: NoteRemindersSheet(noteId: vm.noteId, title: vm.note?.title ?? "", openNote: vm)
                    case .export:
                        if let note = vm.note { NoteExportSheet(request: NoteExportRequest(note: note)) }
                    case .map:
                        NoteMapSheet(viewModel: vm) { noteId in
                            Task { @MainActor in
                                // After the sheet has gone, so the push isn't swallowed by its dismissal.
                                try? await Task.sleep(for: .milliseconds(350))
                                openLinkedNote(noteId)
                            }
                        }
                    }
                }
                .environment(appState)
            }
            .sheet(isPresented: $showTaskStatesSettings) {
                NavigationStack {
                    TaskStatesSettingsView(showsDoneButton: true)
                }
                .environment(appState)
            }
            .sheet(isPresented: $showCalendarJournalSettings) {
                CalendarJournalSettingsSheet()
                    .presentationDetents([.medium])
            }
            .fullScreenCover(isPresented: Binding(
                get: { vm.isEditing && note.type == .spreadsheet && horizontalSizeClass != .regular },
                set: { newValue in
                    // Cover dismissal (programmatic only — no swipe-down) returns control
                    // to read-only mode. Cancel/Save buttons inside the cover already
                    // toggle vm.isEditing; this setter mainly catches edge cases.
                    if !newValue && vm.isEditing && note.type == .spreadsheet {
                        spreadsheetHasUnsavedChanges = false
                        vm.cancelEditing()
                    }
                }
            )) {
                spreadsheetEditorCover(vm: vm)
            }
            .sheet(isPresented: $showMoveParentPicker) {
                ParentPickerSheet(
                    navigationTitle: String(localized: "Move to…", comment: "Sheet title: pick parent for move"),
                    instruction: String(
                        localized: "Choose where to move the note. Open folders, then tap a note to select it as the new parent.",
                        comment: "Instructions for move note parent picker"
                    ),
                    topLevelButtonTitle: String(localized: "Top level (under Notes)", comment: "Move under root"),
                    onPick: { parentNoteId, title, parentBranchId in
                        if parentNoteId == activeNoteId {
                            vm.saveError = String(localized: "A note cannot be moved under itself.", comment: "Move validation")
                            vm.showSaveError = true
                            showMoveParentPicker = false
                            return
                        }
                        moveNoteDetailConfirm = MoveNoteDetailConfirm(
                            targetParentNoteId: parentNoteId,
                            targetTitle: title,
                            targetParentBranchId: parentBranchId
                        )
                        showMoveParentPicker = false
                    }
                )
                .environment(appState)
            }
            .sheet(isPresented: $showShareLocally) {
                if let note = vm.note {
                    ShareLocallyView(note: note, client: vm.client)
                        .environment(appState)
                }
            }
            .sheet(isPresented: $showCopyToInstance) {
                if let note = vm.note {
                    CopyToInstanceSheet(note: note, sourceClient: vm.client)
                        .environment(appState)
                }
            }
            .duplicateNoteDialog($duplicateNoteRequest)
            .sheet(isPresented: noteOverflowPresentationBinding(asPopover: false)) {
                noteOverflowActionsSheet(vm: vm, note: note)
            }
            .sheet(isPresented: $showTableOfContents) {
                tableOfContentsSheet(vm)
            }
        )
    }

    private func noteContentDialogs(_ vm: NoteDetailViewModel, note: NoteItem) -> AnyView {
        @Bindable var vm = vm
        return AnyView(
            noteContentRunSheet(vm, note: note)
            .alert(
                String(localized: "Move Note", comment: "Move confirmation title"),
                isPresented: Binding(
                    get: { moveNoteDetailConfirm != nil },
                    set: { if !$0 { moveNoteDetailConfirm = nil } }
                )
            ) {
                Button(String(localized: "Cancel", comment: "Dismiss move confirm"), role: .cancel) {
                    moveNoteDetailConfirm = nil
                }
                Button(String(localized: "Move", comment: "Confirm move note")) {
                    guard let c = moveNoteDetailConfirm else { return }
                    moveNoteDetailConfirm = nil
                    Task {
                        await vm.moveNoteToParent(
                            targetParentNoteId: c.targetParentNoteId,
                            targetParentBranchId: c.targetParentBranchId
                        )
                    }
                }
            } message: {
                if let c = moveNoteDetailConfirm {
                    Text(
                        String(
                            localized: "Move “\(uiTitle(for: note))” under “\(c.targetTitle)”? The note will appear in the new location in the tree.",
                            comment: "Move confirmation from note detail"
                        )
                    )
                }
            }
            .alert(
                pendingSubtreeProtection == false
                    ? SubtreeProtection.confirmationTitle(protect: false)
                    : SubtreeProtection.confirmationTitle(protect: true),
                isPresented: Binding(
                    get: { pendingSubtreeProtection != nil },
                    set: { if !$0 { pendingSubtreeProtection = nil } }
                )
            ) {
                if !appState.protectedSessionActive {
                    SecureField(String(localized: "Document password", comment: "Protected note placeholder"), text: $subtreeProtectionPassword)
                        .textContentType(.password)
                }
                Button(SubtreeProtection.cancelTitle, role: .cancel) {
                    pendingSubtreeProtection = nil
                    subtreeProtectionPassword = ""
                }
                Button(
                    pendingSubtreeProtection == false
                        ? SubtreeProtection.confirmButtonTitle(protect: false)
                        : SubtreeProtection.confirmButtonTitle(protect: true)
                ) {
                    guard let protect = pendingSubtreeProtection else { return }
                    let password = subtreeProtectionPassword
                    pendingSubtreeProtection = nil
                    subtreeProtectionPassword = ""
                    Task { await vm.setSubtreeProtection(protect, documentPassword: password) }
                }
            } message: {
                Text(subtreeProtectionMessage(protect: pendingSubtreeProtection != false))
            }
            .overlay {
                if let protect = vm.subtreeProtectionInProgress {
                    subtreeProtectionProgress(protect: protect)
                }
            }
            .noteDeleteConfirmationAlert(
                isPresented: $vm.showDeleteConfirm,
                title: String(localized: "Delete Note?", comment: "Delete confirm title"),
                message: NoteDeleteConfirmationCopy.singleNoteMessage(title: uiTitle(for: note)),
                erasePermanently: $eraseNotesOnDelete,
                onConfirm: {
                    let erase = eraseNotesOnDelete
                    Task {
                        let parent = parentRouteForClose(vm)
                        if await vm.deleteNote(eraseNotes: erase) { closeNote(showing: parent) }
                    }
                },
                onCancel: { eraseNotesOnDelete = false }
            )
            .protectedDeleteUnlockPrompt($protectedDeleteRequest)
            .confirmationDialog(String(localized: "Unsaved Draft", comment: "Draft dialog title"), isPresented: $vm.showDiscardDraft) {
                Button(String(localized: "Restore Draft", comment: "Draft dialog")) { vm.restoreDraft() }
                Button(String(localized: "Discard Draft", comment: "Draft dialog"), role: .destructive) { vm.discardDraft() }
                Button(String(localized: "Cancel", comment: "Draft dialog"), role: .cancel) {}
            } message: {
                if vm.draftMayLackEmbeddedContent {
                    Text(String(localized: "This draft doesn't have some embedded notes, files or block links that are in the saved note. Saving it would remove them from the note.", comment: "Draft dialog message when the draft lacks embedded content"))
                } else {
                    Text(String(localized: "You have an unsaved draft for this note. Would you like to restore it?", comment: "Draft dialog message"))
                }
            }
        )
    }

    /// What Protect/Unprotect Subtree will do, and that the password is needed while the protected session is closed.
    private func subtreeProtectionMessage(protect: Bool) -> String {
        SubtreeProtection.confirmationMessage(protect: protect, protectedSessionActive: appState.protectedSessionActive)
    }

    /// Covers the note while the server (un)protects the subtree, which can take a while for a large one.
    private func subtreeProtectionProgress(protect: Bool) -> some View {
        SubtreeProtectionProgressView(protect: protect)
    }

    @ViewBuilder
    private func protectedNoteOverlay(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "lock.shield")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)

            Text(String(localized: "Protected Note", comment: "Protected note gate title"))
                .font(.title2.bold())

            Text(String(localized: "Enter the same document password you use in Trilium for protected notes. It stays active until you sign out or the server ends the session.", comment: "Protected note gate"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            SecureField(String(localized: "Document password", comment: "Protected note placeholder"), text: $protectedDocumentPassword)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 32)

            if let err = vm.protectedUnlockError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Button {
                let pwd = protectedDocumentPassword
                Task { await vm.unlockProtectedNote(documentPassword: pwd) }
            } label: {
                Group {
                    if vm.isUnlockingProtected {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Text(String(localized: "Unlock", comment: "Protected note button"))
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: 280)
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isUnlockingProtected)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func editorStatusBanner(_ vm: NoteDetailViewModel) -> some View {
        if let msg = vm.mediaUploadStatus ?? vm.transientEditorMessage {
            HStack(spacing: 8) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.caption)
                Text(msg)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func draftBanner(_ vm: NoteDetailViewModel) -> some View {
        if vm.hasDraft && !vm.isEditing {
            HStack(spacing: 8) {
                Image(systemName: "doc.badge.clock")
                    .font(.caption)
                Text(vm.draftMayLackEmbeddedContent
                    ? String(localized: "Unsaved draft is missing embedded items", comment: "Draft banner when the draft lacks embedded content")
                    : String(localized: "Unsaved draft available", comment: "Draft banner"))
                    .font(.caption.weight(.medium))
                Spacer()
                Button(String(localized: "Restore", comment: "Draft banner")) { vm.restoreDraft() }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button(String(localized: "Discard", comment: "Draft banner")) { vm.discardDraft() }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.red)
            }
            .foregroundStyle(.blue)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.blue.opacity(0.08))
        }
    }

    /// The note's path above its title. Each ancestor opens that note, like a link; the note itself is the last crumb.
    @ViewBuilder
    private func breadcrumbsBar(_ vm: NoteDetailViewModel) -> some View {
        // Drop synthetic "Root" — it’s on every note. Hide entirely for top-level notes (only self left).
        let crumbs = vm.breadcrumbs.filter { $0.noteId != "root" }
        if crumbs.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(crumbs) { crumb in
                        if crumb.noteId != vm.noteId {
                            Button {
                                openLinkedNote(crumb.noteId)
                            } label: {
                                Text(crumb.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    // The bar's full height (and a little to each side) takes the tap, not just the text.
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 2)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.quaternary)
                                .accessibilityHidden(true)
                        } else {
                            Text(crumb.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.horizontal)
            }
            .background(.bar)
        }
    }

    @ViewBuilder
    private func noteTitleIconButton(vm: NoteDetailViewModel, note: NoteItem, width: CGFloat) -> some View {
        let canChange = canChangeNoteAppearance(note)
        Button {
            showAppearancePicker = true
        } label: {
            NoteIconView(
                iconClass: vm.effectiveIconClass(for: note),
                fallbackNoteType: note.iconFallbackNoteType,
                size: .title,
                foregroundStyle: noteDetailTitleForegroundColor(for: note)
            )
            .frame(width: width, alignment: .center)
        }
        .buttonStyle(.plain)
        .disabled(!canChange || vm.isSaving)
        .accessibilityLabel(String(localized: "Change note appearance", comment: "VoiceOver"))
        .accessibilityHidden(!canChange)
    }

    /// Type, attribute and promoted-field changes go straight to the server (they aren't queued offline).
    private func canEditOnServer(_ vm: NoteDetailViewModel) -> Bool {
        vm.isOnline && vm.client != nil
    }

    private func canChangeNoteAppearance(_ note: NoteItem) -> Bool {
        guard note.noteId != TriliumTreeConstants.rootNoteId else { return false }
        if note.isProtected, !appState.protectedSessionActive { return false }
        return true
    }

    @ViewBuilder
    private func titleSection(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        @Bindable var vm = vm
        VStack(alignment: .leading, spacing: 4) {
            /// Keeps the path aligned with the title text (same inset as the note icon column).
            let titleIconColumnWidth: CGFloat = 24
            let titleIconSpacing: CGFloat = 8

            if vm.editingTitle {
                HStack(alignment: .top, spacing: titleIconSpacing) {
                    Color.clear
                        .frame(width: titleIconColumnWidth)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(String(localized: "Title", comment: "Note title field"), text: $vm.editedTitle)
                                .font(.title2.bold())
                                .foregroundStyle(noteDetailTitleForegroundColor(for: note))
                                .textFieldStyle(.roundedBorder)
                            Button(String(localized: "Save", comment: "Save title")) {
                                Task { await vm.renameNote() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isSaving)
                            Button(String(localized: "Cancel", comment: "Cancel title edit")) { vm.editingTitle = false }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if let modified = lastChangedCaption(for: note) {
                            lastChangedCaptionRow(note: note, modified: modified, leadingPadding: 0)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        let titleRow = HStack(alignment: .firstTextBaseline, spacing: titleIconSpacing) {
                            noteTitleIconButton(vm: vm, note: note, width: titleIconColumnWidth)
                            Text(uiTitle(for: note))
                                .font(.title2.bold())
                                .foregroundStyle(noteDetailTitleForegroundColor(for: note))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if note.isCalendarRoot {
                            titleRow.onTapGesture {
                                vm.editedTitle = note.title
                                vm.editingTitle = true
                            }
                        } else {
                            titleRow
                        }
                        if let modified = lastChangedCaption(for: note) {
                            lastChangedCaptionRow(
                                note: note,
                                modified: modified,
                                leadingPadding: titleIconColumnWidth + titleIconSpacing
                            )
                        }
                    }
                    Spacer(minLength: 0)
                }
                .if(!note.isCalendarRoot && note.isContentWritable) { view in
                    view.onTapGesture {
                        vm.editedTitle = note.title
                        vm.editingTitle = true
                    }
                }
                .accessibilityLabel(String(localized: "Note title: \(uiTitle(for: note)). Tap to edit.", comment: "VoiceOver note title"))
            }

            HStack(spacing: 12) {
                // Label(note.type.displayName, systemImage: note.type.iconName)
                //     .font(.caption)
                //     .foregroundStyle(.secondary)

                if note.isSharedWithMultipleTreePlacements {
                    Label(String(localized: "Sharing", comment: "Note badge"), systemImage: "scale.3d")
                        .font(.caption)
                        .foregroundStyle(Color.green)
                    Label(String(localized: "Cloned (\(note.parentNoteIds.count) parents)", comment: "Note badge clone count"), systemImage: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if note.showsSharingBadge {
                    Label(String(localized: "Sharing", comment: "Note badge"), systemImage: "scale.3d")
                        .font(.caption)
                        .foregroundStyle(Color.green)
                } else if note.showsMultiCloneBadge {
                    Label(String(localized: "Cloned (\(note.parentNoteIds.count) parents)", comment: "Note badge clone count"), systemImage: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if note.isProtected {
                    Label(String(localized: "Protected", comment: "Note badge"), systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
            .padding(.leading, titleIconColumnWidth + titleIconSpacing)
        }
        .padding()
    }

    /// The space kept under the reading page's content so the floating buttons don't cover its end.
    private var readingClearance: CGFloat {
        NoteDetailFloatingChipLayout.scrollClearance(findBarPresented: findControl.isPresented, editing: false)
    }

    private func readingClearanceShown(_ vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        (note.isContentEditable && !vm.needsProtectedSession && !noteEditorLongPressToEdit)
            || siblingArrowsEligible(vm: vm, note: note)
    }

    /// A code or Markdown note's body reaches the bottom of the screen when nothing follows it on the page (no
    /// sub-notes or details): this is the space still to come after it, the floating buttons' clearance. Nil when
    /// something follows, so sub-notes (a script's modules, say) stay in view.
    private func codeBodyFillReserve(_ vm: NoteDetailViewModel, note: NoteItem) -> CGFloat? {
        guard note.type == .code || note.type == .markdown, !note.isHandwriting,
              vm.childNotes.isEmpty, !(vm.showDetails && !usesNoteInspector)
        else { return nil }
        return readingClearanceShown(vm, note: note) ? readingClearance : 0
    }

    /// An icon pack note's prefix and how to get its font, for its preview.
    private func iconPackInfo(for note: NoteItem, vm: NoteDetailViewModel) -> IconPackNoteInfo {
        let noteId = note.noteId
        return IconPackNoteInfo(prefix: note.iconPackPrefix) {
            await appState.iconPacks.previewFont(noteId: noteId, client: appState.isOnline ? vm.client : nil)
        }
    }

    @ViewBuilder
    private func noteBody(_ vm: NoteDetailViewModel, note: NoteItem, findControl: FindOnPageControl) -> some View {
        if vm.isLoadingContent {
            ProgressView(String(localized: "Loading content…", comment: "Note body loading"))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            readingView(vm, note: note, findControl: findControl)
        }
    }

    /// The note's body for its type. Returns `AnyView` on purpose: a `@ViewBuilder` switch over this many cases
    /// nests one `_ConditionalContent` per case, and instantiating that type's metadata recurses deeply in the Swift
    /// runtime. With sixteen cases it overflowed the main thread's 1 MB stack on iPhone at launch (the simulator's
    /// 8 MB stack hid it). Type-erasing each branch keeps the type flat; the same underlying view type still keeps its
    /// state across updates.
    private func readingView(_ vm: NoteDetailViewModel, note: NoteItem, findControl: FindOnPageControl) -> AnyView {
        switch note.type {
        case .text:
            guard let html = vm.contentString else { return AnyView(EmptyView()) }
            return AnyView(HTMLNoteView(
                html: html,
                baseURL: vm.serverBaseURL,
                checkboxOnlyRevision: vm.checkboxOnlyContentRevision,
                onNoteLinkTapped: { linkedNoteId in
                    openLinkedNote(linkedNoteId)
                },
                onNoteJumpLinkTapped: { linkedNoteId, target in
                    openNoteJump(noteId: linkedNoteId, target: target, vm: vm)
                },
                onTaskStateSet: { index, stateName in
                    vm.setTaskState(index: index, stateName: stateName)
                },
                onEditTaskStates: {
                    showTaskStatesSettings = true
                },
                onTaskStateMenuShown: {
                    vm.taskStateMenuShownAt = .now
                },
                onCheckboxReordered: { fromIndex, beforeIndex in
                    vm.reorderListItem(fromIndex: fromIndex, beforeIndex: beforeIndex)
                },
                onCollapsibleReordered: { fromIndex, beforeChildIndex in
                    vm.reorderCollapsible(fromIndex: fromIndex, beforeChildIndex: beforeChildIndex)
                },
                onCollapsibleToggled: { index, open in
                    vm.setCollapsibleOpen(index: index, open: open)
                },
                loadAttachmentPreview: { attachmentId in
                    if let attachment = vm.attachments.first(where: { $0.attachmentId == attachmentId }) {
                        return await vm.prepareAttachmentPreview(for: attachment)
                    }
                    return await vm.prepareAttachmentPreview(attachmentId: attachmentId)
                },
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                findControl: findControl,
                taskStates: TaskStateWebConfig.forNote(store: appState.taskStates, isMarkdown: false),
                layoutCacheKey: vm.serverProfileId.map { "\($0)/\(note.noteId)" },
                detectsData: true
            ))
        case .mermaid:
            guard let source = vm.contentString else { return AnyView(EmptyView()) }
            return AnyView(MermaidNoteView(source: source))
        case .code, .markdown:
            // A handwriting note is a code note by type; its JSON of pen strokes is never shown as code.
            if note.isHandwriting {
                return AnyView(HandwritingNoteView(
                    note: note,
                    json: vm.contentString,
                    attachments: vm.attachments,
                    attachmentsLoaded: vm.attachmentsLoaded,
                    client: vm.client,
                    viewModel: vm,
                    onZoomedChanged: { isHandwritingZoomed = $0 }
                )
                .lightPaper(note.isAlwaysLight))
            }
            guard let code = vm.contentString else { return AnyView(EmptyView()) }
            return AnyView(CodeNoteView(
                content: code,
                mime: note.mime,
                baseURL: vm.serverBaseURL,
                findControl: findControl,
                onNoteLinkTapped: { linkedNoteId in
                    openLinkedNote(linkedNoteId)
                },
                onNoteJumpLinkTapped: { linkedNoteId, target in
                    openNoteJump(noteId: linkedNoteId, target: target, vm: vm)
                },
                loadAttachmentPreview: { attachmentId in
                    if let attachment = vm.attachments.first(where: { $0.attachmentId == attachmentId }) {
                        return await vm.prepareAttachmentPreview(for: attachment)
                    }
                    return await vm.prepareAttachmentPreview(attachmentId: attachmentId)
                },
                onMimeSelected: { mime in
                    Task { await vm.updateCodeNoteMime(mime) }
                },
                onTaskStateSet: { index, stateName in
                    vm.setMarkdownTaskState(index: index, stateName: stateName)
                },
                onEditTaskStates: {
                    showTaskStatesSettings = true
                },
                onTaskStateMenuShown: {
                    vm.taskStateMenuShownAt = .now
                },
                taskStates: TaskStateWebConfig.forNote(store: appState.taskStates, isMarkdown: true),
                checkboxOnlyRevision: vm.checkboxOnlyContentRevision,
                runTitle: vm.scriptRunKind == nil ? nil : ScriptRunKind.runTitle(for: note),
                onRun: vm.scriptRunKind == nil ? nil : { runScript(vm) },
                fillReserve: codeBodyFillReserve(vm, note: note),
                iconPack: note.isIconPackNote ? iconPackInfo(for: note, vm: vm) : nil
            ))
        case .image:
            guard let data = vm.content else { return AnyView(EmptyView()) }
            return AnyView(ImageNoteView(data: data, title: uiTitle(for: note)))
        case .file where note.isIconPackNote:
            // Trilium's official icon packs are JSON file notes: shown as their icons, like Trilium does.
            return AnyView(IconPackFileNoteView(
                mime: note.mime,
                info: iconPackInfo(for: note, vm: vm),
                findControl: findControl,
                loadContent: { await vm.iconPackManifestText() }
            ))
        case .file:
            return AnyView(FileNoteView(note: note, attachments: vm.attachments, viewModel: vm) { noteId, _ in
                openLinkedNote(noteId)
            })
        case .canvas:
            return AnyView(CanvasNoteView(
                noteId: note.noteId,
                attachments: vm.attachments,
                attachmentsLoaded: vm.attachmentsLoaded,
                client: vm.client,
                excalidrawJSON: vm.contentString,
                savedPreview: vm.savedCanvasPreview,
                loadPictures: { await vm.loadCanvasPictures($0) },
                notes: canvasNotes(vm) { openLinkedNote($0) }
            )
            .lightPaper(note.isAlwaysLight))
        case .mindMap:
            guard let json = vm.contentString else { return AnyView(EmptyView()) }
            return AnyView(MindMapNoteView(
                json: json,
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                openNote: { openLinkedNote($0) }
            ))
        case .spreadsheet:
            return AnyView(SpreadsheetNoteView(
                json: vm.contentString,
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                }
            )
            .lightPaper(note.isAlwaysLight))
        case .llmChat:
            return AnyView(LlmChatNoteView(viewModel: vm, note: note, onOpenNote: { openLinkedNote($0) }))
        case .geoMap:
            return AnyView(geoMapReadingView(vm, note: note))
        case .kanban:
            return AnyView(KanbanBoardView(viewModel: vm, note: note) { openLinkedNote($0) }
                .frame(minHeight: 420))
        case .presentation:
            return AnyView(PresentationNoteView(viewModel: vm, note: note) { openLinkedNote($0) }
                .frame(minHeight: 420))
        case .book, .collection:
            if isGeoMapNote(note, contentString: vm.contentString, vm: vm) {
                return AnyView(geoMapReadingView(vm, note: note))
            } else if isPresentationNote(note) {
                return AnyView(PresentationNoteView(viewModel: vm, note: note) { openLinkedNote($0) }
                    .frame(minHeight: 420))
            } else if isKanbanNote(note) {
                return AnyView(KanbanBoardView(viewModel: vm, note: note) { openLinkedNote($0) }
                    .frame(minHeight: 420))
            } else if collectionViewToRender(note, vm: vm) == .tasks {
                return AnyView(TaskListView(viewModel: vm, note: note, appState: appState) { openLinkedNote($0) })
            } else if let view = collectionViewToRender(note, vm: vm) {
                return AnyView(CollectionNoteView(viewModel: vm, note: note, view: view, findControl: findControl) {
                    openLinkedNote($0)
                })
            } else {
                // Calendar collections (journal calendars are routed above).
                return AnyView(EventCalendarView(viewModel: vm, note: note, appState: appState) { openLinkedNote($0) }
                    .frame(minHeight: 420))
            }
        case .noteMap:
            return AnyView(NoteMapView(viewModel: vm, appState: appState) { openLinkedNote($0) }.frame(minHeight: 420))
        case .search:
            return AnyView(SavedSearchNoteView(viewModel: vm, note: note) { openLinkedNote($0) })
        case .unsupported where note.isPluginNote:
            return AnyView(PluginNoteView(
                note: note,
                attachments: vm.attachments,
                attachmentsLoaded: vm.attachmentsLoaded,
                serverURL: appState.activeProfile?.normalizedBaseURL,
                loadPicture: { await vm.loadImageBytes(routeType: "attachments", entityId: $0) }
            ))
        default:
            return AnyView(UnsupportedNoteView(note: note, serverURL: appState.activeProfile?.normalizedBaseURL))
        }
    }

    /// The ⋮ menu of an excerpt or included note in the editor, as a popover at the button. The included note's type
    /// decides what it offers (an excerpt is always of a text note).
    private func showExcerptMenu(
        vm: NoteDetailViewModel, pos: Int, noteId: String, title: String, raw: String, canEdit: Bool, isExcerpt: Bool, rect: CGRect
    ) {
        guard let webView = editorWebView else { return }
        Task { @MainActor in
            let noteType = isExcerpt ? "text" : (await vm.includedNoteType(noteId) ?? "")
            var model = IncludeEmbedMenuModel(
                state: ContentEmbedEdit.state(ofEmbedAt: 0, in: raw),
                noteType: noteType,
                canChange: true,
                canOpenInNewTab: noteWorkspace != nil && showNoteTabsBar
            )
            // Editing in place needs the server and a text note (the editor here is the text editor), and a note can't
            // edit an embed of itself inside itself. Turning it off always works.
            model.offersEditable = model.isEditable || (noteType == "text" && canEdit && vm.isOnline && noteId != vm.noteId)

            func change(_ change: ContentEmbedEdit.Change) {
                switch change {
                case .editable(let isOn):
                    // Stored Editable first (an older `<section>` becomes a figure); the editor takes it back if the
                    // note can't be fetched.
                    if isOn, let html = ContentEmbedEdit.applying(.editable(true), toEmbedAt: 0, in: raw) {
                        Self.callEditorBridge(webView: webView, "setIncludeEmbedRaw", arguments: [pos, html])
                    }
                    Self.callEditorBridge(webView: webView, "setExcerptEditing", arguments: [pos, isOn])
                case .delete:
                    Self.callEditorBridge(webView: webView, "replaceIncludeEmbed", arguments: [pos, ""])
                case .convertToLink:
                    // A title not loaded yet would leave an empty link nobody could see or tap.
                    let label = title.isEmpty ? noteId : title
                    guard let html = ContentEmbedEdit.applying(.convertToLink(title: label), toEmbedAt: 0, in: raw) else { return }
                    Self.callEditorBridge(webView: webView, "replaceIncludeEmbed", arguments: [pos, html])
                default:
                    guard let html = ContentEmbedEdit.applying(change, toEmbedAt: 0, in: raw) else { return }
                    Self.callEditorBridge(webView: webView, "setIncludeEmbedRaw", arguments: [pos, html])
                }
            }

            IncludeEmbedMenuPresenter.present(
                model: model,
                from: webView,
                rect: rect,
                onDismiss: { Self.callEditorBridge(webView: webView, "embedMenuClosed", arguments: []) }
            ) { action in
                switch action {
                case .open:
                    openLinkedNote(noteId)
                case .openInNewTab:
                    openIncludedNoteInNewTab(noteId: noteId, title: title, noteType: noteType.isEmpty ? "text" : noteType)
                case .askForCaption:
                    IncludeEmbedMenuPresenter.askForCaption { change(.caption($0)) }
                case .change(let requested):
                    change(requested)
                }
            }
        }
    }

    private func openIncludedNoteInNewTab(noteId: String, title: String, noteType: String) {
        guard let noteWorkspace, let profileId = appState.activeProfile?.id,
              let tabId = try? PersistenceManager.shared.addOpenNoteTab(
                  noteId: noteId,
                  title: title,
                  noteType: noteType,
                  serverProfileId: profileId
              )
        else { return }
        LastActiveOpenTabStore.set(tabId, profileId: profileId)
        noteWorkspace.open(NoteRoute(noteId: noteId, title: title, openTabId: tabId))
    }

    /// A geo map note (or a collection shown as one), loading its pins when it appears.
    private func geoMapReadingView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        Group {
            switch geoMapImageState(for: note) {
            case .loading:
                geoMapImageLoadingView
            case .unavailable(let isSVG):
                geoMapImageUnavailableView(isSVG: isSVG)
            case .geo:
                geoMapViewer(vm, image: nil)
            case .image(let image):
                geoMapViewer(vm, image: image)
                    .id(image.key)
            }
        }
        .onAppear { loadGeoMapData(vm: vm, note: note) }
    }

    private func geoMapViewer(_ vm: NoteDetailViewModel, image: GeoMapImage?) -> some View {
        GeoMapNoteView(
            viewportJSON: image.map { GeoMapViewConfig.savedImageView(in: vm.contentString) ?? $0.defaultViewportJSON }
                ?? (geoMapInitialViewportJSON.isEmpty
                    ? effectiveGeoMapViewportJSONForDisplay(vm.contentString)
                    : geoMapInitialViewportJSON),
            markers: geoMapPins,
            tracks: geoMapTracks,
            shapes: geoMapShapes,
            settingsJSON: geoMapCachedSettingsJSON,
            imageJSON: image?.bridgeJSON(fit: true) ?? "null",
            onOpenPinNote: { openLinkedNote($0) }
        )
    }

    private var geoMapImageLoadingView: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func geoMapImageUnavailableView(isSVG: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "photo")
                .font(.title)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(isSVG
                ? String(localized: "SVG images can’t be used as a map. Convert the image to PNG, JPEG or WebP.", comment: "Image map: the chosen image is an SVG")
                : String(localized: "This map’s image couldn’t be loaded.", comment: "Image map: the picture failed to load"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What this map note is drawn over, as far as it's known yet. An image that hasn't been looked up is still loading.
    private func geoMapImageState(for note: NoteItem) -> GeoMapImageState {
        guard let request = GeoMapImageRequest(note: note) else { return .geo }
        guard let loaded = geoMapImageLoaded, loaded.request == request else { return .loading }
        return loaded.state
    }

    private func geoMapSpace(for note: NoteItem) -> GeoMapSpace {
        if case .image(let image) = geoMapImageState(for: note) { return .image(image.space) }
        return .geo
    }

    @ViewBuilder
    private func notesEditedOnDaySection(_ vm: NoteDetailViewModel, compact: Bool = false) -> some View {
        if !vm.notesEditedOnDay.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        notesEditedOnDayExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(notesEditedOnDayExpanded ? 90 : 0))
                        Text(String(localized: "Notes edited on that day", comment: "Journal day note: notes last modified on this calendar day"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if !notesEditedOnDayExpanded {
                            Text("\(vm.notesEditedOnDay.count)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Notes edited on that day", comment: "Journal day note: notes last modified on this calendar day"))
                .accessibilityValue(
                    notesEditedOnDayExpanded
                        ? String(localized: "Expanded", comment: "Journal edited-notes section is expanded")
                        : String(localized: "Collapsed", comment: "Journal edited-notes section is collapsed")
                )
                .accessibilityHint(
                    notesEditedOnDayExpanded
                        ? String(localized: "Collapses the list", comment: "Journal edited-notes section collapse hint")
                        : String(localized: "Expands the list", comment: "Journal edited-notes section expand hint")
                )

                if notesEditedOnDayExpanded {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(vm.notesEditedOnDay) { edited in
                                Button {
                                    openLinkedNote(edited.noteId)
                                } label: {
                                    Text(
                                        NoteItem.maskedStoredTitle(
                                            edited.title,
                                            isProtected: edited.isProtected,
                                            protectedSessionActive: appState.protectedSessionActive
                                        )
                                    )
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    NoteItem.maskedStoredTitle(
                                        edited.title,
                                        isProtected: edited.isProtected,
                                        protectedSessionActive: appState.protectedSessionActive
                                    )
                                )
                                .accessibilityHint(String(localized: "Opens this note", comment: "Journal day edited-note pill hint"))
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
            .padding(.top, compact ? 8 : 12)
            .padding(.bottom, compact ? 8 : 10)

            if notesEditedOnDayExpanded {
                Divider()
            }
        }
    }

    /// - Parameters:
    ///   - mapFeature: Under a geo map, what each child is on the map (nil when it isn't). Those rows end in a pin
    ///     that moves the map to it (`onShowOnMap`) instead of a chevron; the rest of the row still opens the note.
    @ViewBuilder
    private func childNotesSection(
        _ vm: NoteDetailViewModel,
        mapFeature: ((String) -> GeoMapFeatureKind?)? = nil,
        onShowOnMap: ((String, GeoMapFeatureKind) -> Void)? = nil
    ) -> some View {
        if !vm.childNotes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Text(String(localized: "Sub-notes", comment: "Child notes section header"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 12)
                    .padding(.bottom, 4)

                ForEach(vm.childNotes) { child in
                    let feature = mapFeature?(child.noteId)
                    HStack(spacing: 0) {
                        Button {
                            openLinkedNote(child.noteId)
                        } label: {
                            HStack(spacing: 10) {
                                NoteIconView(
                                    iconClass: child.iconClass,
                                    fallbackNoteType: child.iconFallbackNoteType,
                                    size: .regular,
                                    foregroundStyle: .secondary
                                )
                                .frame(width: 22)
                                Text(NoteItem.maskedStoredTitle(child.title, isProtected: child.isProtected, protectedSessionActive: appState.protectedSessionActive))
                                    .font(.body)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                if child.childCount > 0 {
                                    Text("\(child.childCount)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if feature == nil {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.leading)
                            .padding(.trailing, feature == nil ? 16 : 4)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if let feature, let onShowOnMap {
                            Button {
                                onShowOnMap(child.noteId, feature)
                            } label: {
                                Image(systemName: "mappin.circle")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 8)
                            .accessibilityLabel(String(localized: "Show on map", comment: "Geo map sub-note row: move the map to this note's location"))
                        }
                    }

                    if child.id != vm.childNotes.last?.id {
                        Divider().padding(.leading, 48)
                    }
                }
            }
            .padding(.bottom, 8)
        } else if vm.isLoadingChildren {
            HStack {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Spacer()
            }
            .padding()
        }
    }

    @ViewBuilder
    private func richTextEditingView(_ vm: NoteDetailViewModel) -> some View {
        // `editorDisplayContent` is the decorated copy of `editableContent` (image refs → `trinote-img://`,
        // canvas/mermaid imageLinks → include cards), populated asynchronously by `prepareEditorDisplayContent`.
        // While that's in flight we show a brief spinner so the editor never mounts with broken
        // `<img src="api/images/…">` references.
        if let displayHTML = vm.editorDisplayContent {
            richTextEditingViewBody(vm, displayHTML: displayHTML)
        } else {
            ZStack {
                Color(uiColor: .trinoteEditorCanvas).ignoresSafeArea(edges: [.bottom, .horizontal])
                ProgressView()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .task {
                // Defensive: `startEditing` already kicks this off; this `.task` only ever fires if the view appeared
                // before the model could schedule the prep (e.g. state restoration paths).
                await vm.prepareEditorDisplayContent()
            }
        }
    }

    @ViewBuilder
    private func richTextEditingViewBody(_ vm: NoteDetailViewModel, displayHTML: String) -> some View {
        ZStack(alignment: .bottomTrailing) {
            RichTextEditorView(
                initialHTML: displayHTML,
                contentIdentity: vm.editorIdentity,
                onContentChanged: { html in
                    if vm.receiveEditorUpdate(html) { scheduleAutosave(vm: vm) }
                },
                onPickImage: { showEditorImageSourceDialog = true },
                onEditorScroll: { y, verticallyScrollable in
                    updateEditorSaveCancelChipVisibility(contentOffsetY: y, verticallyScrollable: verticallyScrollable)
                },
                onTypingActivity: {
                    handleEditorSaveChipTypingActivity()
                },
                onTableToolsVisibilityChanged: { visible in
                    editorTableToolsVisible = visible
                    if visible {
                        cancelEditorSaveChipIdleShowTask()
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                            showEditorSaveCancelChip = true
                        }
                    }
                },
                onRequestSave: { html, scrollFraction in
                    if saveKeepsEditorOpen(vm) {
                        // Like the floating save button: saves now and keeps the editor open.
                        cancelScheduledAutosave()
                        vm.autosaveRichText(freshHTML: html, userRequested: true)
                        return
                    }
                    queueReadOnlyScrollRestoreAfterRichTextSave(fraction: scrollFraction)
                    if let html {
                        vm.saveContent(freshHTML: html)
                    } else {
                        vm.saveContent()
                    }
                },
                onEditorBridgeRequest: { req in
                    switch req {
                    case .pickIncludeNote:
                        includesOnlyPartOfNote = false
                        showIncludeNotePicker = true
                    case .asideMenu(let pos, let position, let color, let rect):
                        showAsideMenu(pos: pos, position: position, color: color, rect: rect)
                    case .pickBlockReference(let excerpt):
                        blockReferenceStartNote = nil
                        blockReferenceKind = excerpt ? .excerpt : .link
                    case .pickMediaURL:
                        mediaURLDraft = ""
                        showMediaURLPrompt = true
                    case .pickInlineIcon:
                        showInlineIconPicker = true
                    case .codeBlockMenu(let pos, let language, let text, let settings):
                        codeBlockSheet = CodeBlockSheetRequest(pos: pos, language: language, text: text, settings: settings)
                    case .pasteNoteLink(let nid, let target):
                        Task { @MainActor in
                            let title = await vm.resolveDisplayTitle(forReferencedNoteId: nid)
                            Self.callEditorBridge(webView: editorWebView, "pasteNoteLink", arguments: [TriliumAppLink.noteHref(noteId: nid, target: target), title])
                        }
                    case .resolveNoteTitle(let nid):
                        Task { @MainActor in
                            let t = await vm.resolveDisplayTitle(forReferencedNoteId: nid)
                            Self.pushIncludeNoteTitleToEditor(webView: editorWebView, noteId: nid, title: t)
                        }
                    case .openNote(let nid):
                        openLinkedNote(nid)
                    case .excerptMenu(let pos, let nid, let title, let raw, let canEdit, let isExcerpt, let rect):
                        showExcerptMenu(vm: vm, pos: pos, noteId: nid, title: title, raw: raw, canEdit: canEdit, isExcerpt: isExcerpt, rect: rect)
                    case .excerptLoadFailed:
                        vm.reportExcerptCannotBeEdited()
                    case .noteLinkToEmbed(let from, let href, let nid, let block, let title):
                        Task { @MainActor in
                            // Trilium's default size for the kind of note; an excerpt shows in full.
                            let type = block.isEmpty ? (await vm.includedNoteType(nid) ?? "text") : "text"
                            let html = ContentEmbedEdit.embedHTML(
                                noteId: nid,
                                block: block.isEmpty ? nil : block,
                                boxSize: ContentEmbedEdit.defaultBoxSize(noteType: type, isExcerpt: !block.isEmpty)
                            )
                            Self.callEditorBridge(webView: editorWebView, "convertNoteLinkToEmbed", arguments: [from, href, html, title])
                        }
                    case .excerptLoad(let requestId, let nid, let block):
                        Task { @MainActor in
                            let html = await vm.excerptContentForEditor(noteId: nid, block: block)
                            Self.pushExcerptContent(webView: editorWebView, requestId: requestId, html: html)
                        }
                    case .excerptSave(let key, let nid, let block, let newBlock, let html):
                        Task { @MainActor in
                            let saved = await vm.saveExcerpt(noteId: nid, block: block, newBlock: newBlock, html: html)
                            Self.callEditorBridge(webView: editorWebView, "excerptSaved", arguments: [key, saved, newBlock])
                        }
                    case .includePreview(let previewId, let nid, let box, let rawEmbed):
                        Task { @MainActor in
                            let html = await vm.resolvedIncludePreviewHTML(noteId: nid, boxSize: box, rawEmbed: rawEmbed)
                            Self.pushIncludeNotePreviewToEditor(webView: editorWebView, previewId: previewId, html: html)
                        }
                    case .linkPreview(let requestId, let url, let explicit):
                        Task { @MainActor in
                            let answer = await vm.linkPreviewAnswer(url: url, explicit: explicit)
                            Self.pushLinkPreviewToEditor(
                                webView: editorWebView, requestId: requestId, answer: answer, explicit: explicit
                            )
                        }
                    case .openExternalURL(let url):
                        // A `trilium://` link to a note opens as the editor's own note links do.
                        if case .note(let noteId, let target) = TriliumAppLink(url) {
                            if let target { appState.pendingNoteJump = PendingNoteJump(noteId: noteId, target: target) }
                            openLinkedNote(noteId)
                        } else {
                            ExternalLink.open(url)
                        }
                    case .editTaskStates:
                        showTaskStatesSettings = true
                    case .renameAttachment(let attachmentId, _, let title, let pos):
                        let split = AttachmentFilename.split(title)
                        attachmentRenameBasename = split.basename
                        attachmentRenameContext = EditorAttachmentRenameContext(
                            attachmentId: attachmentId,
                            nodePos: pos,
                            fileExtension: split.ext
                        )
                    }
                },
                onPasteFile: { data, filename, mime in
                    presentAttachmentUploadNamePrompt(data: data, mime: mime, filename: filename)
                },
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                imageToInsert: $imageToInsert,
                attachmentToInsert: $attachmentToInsert,
                webViewBinding: $editorWebView,
                initialScrollFraction: scrollTracking.fraction,
                insertToolsAtTop: noteEditorInsertToolsAtTop,
                onInsertToolsAtTopChanged: { noteEditorInsertToolsAtTop = $0 },
                onContentLoaded: { vm.setAutosaveBaselineFromEditor($0) },
                hidesSaveButton: !showsEditorSaveButton(vm),
                linkPreviews: vm.linkPreviewSupport,
                contentBlocks: TriliumServerCompatibility.supportsContentBlocks(appState.serverAppInfo),
                asides: TriliumServerCompatibility.supportsAsides(appState.serverAppInfo),
                taskStates: TaskStateWebConfig.forNote(store: appState.taskStates, isMarkdown: false),
                landscapeTyping: isLandscapeTyping,
                offersHideKeyboard: editorOffersHideKeyboard(vm),
                onHoldsKeyboardChanged: { holds in
                    withAnimation(.easeInOut(duration: 0.25)) { richTextEditorHoldsKeyboard = holds }
                }
            )
            // Fill remaining height so the WKWebView isn’t vertically compressed in a way that clips
            // the HTML toolbar when the keyboard steals space (minHeight: 400 overflowed the layout).
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            .sheet(item: $codeBlockSheet) { request in
                CodeBlockSettingsSheet(
                    request: request,
                    supportsDisplaySettings: appState.serverIsV0109,
                    onLanguage: { Self.callEditorBridge(webView: editorWebView, "setCodeBlockLanguage", arguments: [request.pos, $0]) },
                    onSettings: { Self.callEditorBridge(webView: editorWebView, "setCodeBlockSettings", arguments: [request.pos, $0.editorValues]) }
                )
            }

            if showEditorSaveCancelChip && !editorTableToolsVisible && showsEditorSaveButton(vm) {
                editorSaveChip(vm: vm)
                    .padding(.trailing, 16)
                    .padding(.bottom, 62)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }

            if showEditorImageSourceDialog {
                EditorInsertMediaDialog(
                    showsCamera: UIImagePickerController.isSourceTypeAvailable(.camera),
                    onPhotoLibrary: {
                        showEditorImageSourceDialog = false
                        editorFullscreenCover = .photoLibrary
                    },
                    onCamera: {
                        showEditorImageSourceDialog = false
                        // Lock portrait first so the system camera gets upright bounds; present
                        // via fullScreenCover (not UIKit present) so note @State survives.
                        EditorCameraCapture.preparePortraitSession {
                            editorFullscreenCover = .camera
                        }
                    },
                    onChooseFile: {
                        showEditorImageSourceDialog = false
                        showEditorFilePicker = true
                    },
                    onCancel: {
                        showEditorImageSourceDialog = false
                        editorWebView?.evaluateJavaScript(
                            "try{window.editorBridge.clearPendingMediaInsert()}catch(e){}",
                            completionHandler: nil
                        )
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(50)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showEditorImageSourceDialog)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .trinoteEditorCanvas).ignoresSafeArea(edges: [.bottom, .horizontal]))
        .animation(.easeInOut(duration: 0.15), value: editorTableToolsVisible)
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
        .onAppear {
            editorSaveCancelScrollBaselineReady = false
            lastEditorScrollOffsetY = 0
            cancelEditorSaveChipIdleShowTask()
            editorSaveChipIgnoreTypingUntil = Date().addingTimeInterval(Self.editorSaveChipIgnoreTypingAfterAppear)
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showEditorSaveCancelChip = true
            }
        }
        .onDisappear {
            cancelEditorSaveChipIdleShowTask()
            // The editor's gone with whatever keyboard it had; the reading view keeps its top bar.
            richTextEditorHoldsKeyboard = false
        }
        .fileImporter(
            isPresented: $showEditorFilePicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleEditorFilePick(result) }
        }
        .sheet(isPresented: $showInlineIconPicker) {
            InlineIconPickerSheet { iconClass in
                Self.insertInlineIconInEditor(webView: editorWebView, iconClass: iconClass)
            }
        }
        .sheet(isPresented: $showIncludeNotePicker, onDismiss: {
            // A sheet can't open while another is closing: the block picker comes once the note picker is gone.
            guard let note = pendingExcerptNote else { return }
            pendingExcerptNote = nil
            blockReferenceStartNote = note
            blockReferenceKind = .excerpt
        }) {
            NotePickerSheet(
                excludeNoteId: activeNoteId,
                navigationTitleOverride: String(
                    localized: "Select a note to link to this note",
                    comment: "Include/link note picker title"
                ),
                hidesEmbeddedTreeToolbar: true,
                hidesEmbeddedTreeRootHeader: true,
                hidesEmbeddedTreeTabsBar: true,
                // Excerpts are a Trilium v0.107 embed: an older server would keep the whole note.
                optionToggle: TriliumServerCompatibility.supportsContentBlocks(appState.serverAppInfo)
                    ? NotePickerSheet.OptionToggle(
                        title: String(localized: "Only Part of the Note", comment: "Include note picker: embed one heading or paragraph of the note"),
                        footnote: String(
                            localized: "After you choose the note, pick the heading or paragraph to show. Only that part appears here, and it stays up to date with the note.",
                            comment: "Include note picker: what Only Part of the Note does"
                        ),
                        isOn: $includesOnlyPartOfNote
                    )
                    : nil
            ) { pickedId, pickedTitle in
                if includesOnlyPartOfNote {
                    pendingExcerptNote = (pickedId, pickedTitle)
                } else {
                    Self.insertIncludeNoteInEditor(webView: editorWebView, noteId: pickedId, title: pickedTitle, boxSize: "medium")
                }
            }
            .environment(appState)
        }
        .sheet(item: $blockReferenceKind) { kind in
            BlockReferenceSheet(
                kind: kind,
                currentNoteId: activeNoteId,
                currentNoteTitle: vm.note?.title ?? "",
                viewModel: vm,
                readEditorBlocks: { await Self.editorBlockOutline(webView: editorWebView) },
                readEditorAnchors: { await Self.editorAnchorNames(webView: editorWebView) },
                assignEditorBlockId: { await Self.assignEditorBlockId(webView: editorWebView, block: $0) },
                startNote: blockReferenceStartNote,
                onPick: { Self.insertBlockReference($0, webView: editorWebView) }
            )
            .environment(appState)
        }
        .alert(String(localized: "Add Video or Audio", comment: "Editor: insert a media link"), isPresented: $showMediaURLPrompt) {
            TextField("https://", text: $mediaURLDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button(String(localized: "Cancel", comment: "Close the media link prompt"), role: .cancel) {}
            Button(String(localized: "Add", comment: "Insert the media link")) {
                Self.insertMediaEmbed(webView: editorWebView, url: mediaURLDraft)
            }
        } message: {
            Text(String(localized: "Paste a link to a YouTube video, or to a video or audio file.", comment: "Editor: insert a media link"))
        }
    }

    // MARK: - Mermaid editing

    @ViewBuilder
    private func mermaidEditingView(_ vm: NoteDetailViewModel) -> some View {
        @Bindable var vm = vm
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            MermaidEditorView(
                editableContent: $vm.editableContent,
                onSave: { saveFromSaveButton(vm: vm) },
                isSaving: vm.isSaving,
                showsSaveButton: showsEditorSaveButton(vm),
                offersHideKeyboard: editorOffersHideKeyboard(vm)
            )
        }
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
        .onChange(of: vm.editableContent) { _, body in
            if vm.noteEditedBody(body) { scheduleAutosave(vm: vm) }
        }
    }

    // MARK: - Canvas editing

    @ViewBuilder
    private func canvasEditingView(_ vm: NoteDetailViewModel) -> some View {
        ZStack(alignment: .bottomTrailing) {
            CanvasEditorView(
                initialJSON: vm.editableContent,
                bridge: canvasEditorBridge,
                onSceneChanged: {
                    canvasHasUnsavedChanges = true
                    vm.noteEditorChanged()
                    scheduleAutosave(vm: vm)
                },
                currentJSON: { vm.editableContent },
                loadPictures: { await vm.loadCanvasPictures($0) },
                notes: canvasNotes(vm) { openNoteFromCanvasEditor($0, vm: vm) }
            )
            .id(vm.editorIdentity)
            .modifier(CanvasEditorSheets(
                bridge: canvasEditorBridge,
                library: canvasEditorBridge.library,
                noteId: vm.noteId,
                picture: { await vm.canvasPicture(ofNote: $0) }
            ))
            .onAppear {
                canvasHasUnsavedChanges = false
                canvasEditorBridge.library.connect(noteId: vm.noteId) { [weak vm] in vm?.isOnline == true ? vm?.client : nil }
            }

            if showsEditorSaveButton(vm) {
                canvasSaveChip(vm: vm)
                    .padding(.trailing, 16)
                    .padding(.bottom, 72)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .trinoteCanvasBackground).ignoresSafeArea(edges: [.bottom, .horizontal]))
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
    }

    private func canvasNotes(_ vm: NoteDetailViewModel, openNote: @escaping (String) -> Void) -> CanvasNotes {
        CanvasNotes(
            cards: { await vm.canvasNoteCards($0) },
            imageBytes: { await vm.loadImageBytes(routeType: $0, entityId: $1) },
            openNote: openNote
        )
    }

    /// The editor stays open under the note. What is drawn so far is taken over first, as only its page has it.
    private func openNoteFromCanvasEditor(_ noteId: String, vm: NoteDetailViewModel) {
        guard noteId != vm.noteId else { return }
        canvasEditorBridge.getSceneData { json, _ in
            DispatchQueue.main.async {
                if canvasHasUnsavedChanges, NoteEditorSaving.isUsableCanvasJSON(json) { vm.editableContent = json }
                openLinkedNote(noteId)
            }
        }
    }

    @ViewBuilder
    private func canvasSaveChip(vm: NoteDetailViewModel) -> some View {
        Button {
            saveFromSaveButton(vm: vm)
        } label: {
            ZStack {
                if vm.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image("SaveNoteFloating")
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(vm.isSaving)
        .accessibilityLabel(String(localized: "Save", comment: "Canvas save chip"))
    }

    private func saveCanvasContent(vm: NoteDetailViewModel, completion: ((Bool) -> Void)? = nil) {
        canvasEditorBridge.getSceneData { json, svg in
            DispatchQueue.main.async {
                // `{}` means the canvas hasn't loaded: nothing to save (and saving it would erase the drawing).
                guard NoteEditorSaving.isUsableCanvasJSON(json) else {
                    completion?(true)
                    return
                }
                vm.saveCanvasContent(json: json, svg: svg)
                canvasHasUnsavedChanges = false
                completion?(!vm.isEditing)
            }
        }
    }

    // MARK: - Spreadsheet editing

    /// iPad/regular-size-class inline editor. Mirrors `canvasEditingView` so the
    /// floating save chip + WKWebView host fill the note pane.
    @ViewBuilder
    private func spreadsheetEditingView(_ vm: NoteDetailViewModel) -> some View {
        ZStack(alignment: .bottomTrailing) {
            SpreadsheetEditorWithCellBar(
                initialJSON: vm.editableContent,
                bridge: spreadsheetEditorBridge,
                colorScheme: vm.note?.isAlwaysLight == true ? .light : colorScheme,
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                onWorkbookChanged: {
                    spreadsheetHasUnsavedChanges = true
                    vm.noteEditorChanged()
                    scheduleAutosave(vm: vm)
                },
                currentJSON: { vm.editableContent }
            )
            .id(vm.editorIdentity)
            .onAppear {
                spreadsheetHasUnsavedChanges = false
            }

            if showsEditorSaveButton(vm) {
                spreadsheetSaveChip(vm: vm)
                    .padding(.trailing, 16)
                    .padding(.bottom, 72)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .trinoteSpreadsheetBackground).ignoresSafeArea(edges: [.bottom, .horizontal]))
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
    }

    @ViewBuilder
    private func spreadsheetSaveChip(vm: NoteDetailViewModel) -> some View {
        Button {
            saveFromSaveButton(vm: vm)
        } label: {
            ZStack {
                if vm.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image("SaveNoteFloating")
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(vm.isSaving)
        .accessibilityLabel(String(localized: "Save", comment: "Spreadsheet save chip"))
    }

    /// Saves an open edit first (Trilium exports the stored workbook), then shares the downloaded file.
    private func exportSpreadsheetToXlsx(vm: NoteDetailViewModel) {
        guard !isExportingSpreadsheetXlsx else { return }
        withAnimation { isExportingSpreadsheetXlsx = true }
        Task {
            defer { withAnimation { isExportingSpreadsheetXlsx = false } }
            if vm.isEditing, spreadsheetHasUnsavedChanges {
                let json = await withCheckedContinuation { continuation in
                    spreadsheetEditorBridge.getWorkbook { continuation.resume(returning: $0) }
                }
                vm.saveSpreadsheetContent(json: json)
                spreadsheetHasUnsavedChanges = false
                // The save explains its own failure.
                guard !vm.showSaveError else { return }
            }
            do {
                let url = try await vm.exportSpreadsheetToXlsx()
                scheduleNoteDetailShareURLSheet(url: url)
            } catch {
                spreadsheetXlsxExportError = error.localizedDescription
            }
        }
    }

    private func saveSpreadsheetContent(vm: NoteDetailViewModel, completion: ((Bool) -> Void)? = nil) {
        spreadsheetEditorBridge.getWorkbook { json in
            DispatchQueue.main.async {
                // Leaving before the sheet loaded: nothing to save. (Save itself says the editor wasn't ready.)
                if completion != nil, !NoteEditorSaving.isUsableSpreadsheetJSON(json) {
                    completion?(true)
                    return
                }
                vm.saveSpreadsheetContent(json: json)
                spreadsheetHasUnsavedChanges = false
                completion?(!vm.isEditing)
            }
        }
    }

    /// iPhone/compact-size-class modal editor — Univer's chrome (formula bar +
    /// toolbar) is cramped at 390 pt inline, so we present it full-screen with a
    /// native nav bar that hosts Cancel/Save.
    @ViewBuilder
    private func spreadsheetEditorCover(vm: NoteDetailViewModel) -> some View {
        NavigationStack {
            SpreadsheetEditorWithCellBar(
                initialJSON: vm.editableContent,
                bridge: spreadsheetEditorBridge,
                colorScheme: vm.note?.isAlwaysLight == true ? .light : colorScheme,
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                onWorkbookChanged: {
                    spreadsheetHasUnsavedChanges = true
                    vm.noteEditorChanged()
                    scheduleAutosave(vm: vm)
                },
                currentJSON: { vm.editableContent }
            )
            .id(vm.editorIdentity)
            .lightPaper(vm.note?.isAlwaysLight == true)
            .navigationTitle(vm.note?.uiTitle(forProtectedSessionActive: appState.protectedSessionActive) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .cancelEditingConfirmation(isPresented: $showSpreadsheetCancelEditingConfirm) {
                if let note = vm.note { discardNoteEditing(vm: vm, note: note) }
            }
            .toolbar {
                if let status = autosaveStatusText(vm) {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(vm.note?.uiTitle(forProtectedSessionActive: appState.protectedSessionActive) ?? "")
                                .font(.headline)
                                .lineLimit(1)
                            Text(status)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if vm.cancelEditingNeedsConfirmation {
                            showSpreadsheetCancelEditingConfirm = true
                        } else if let note = vm.note {
                            discardNoteEditing(vm: vm, note: note)
                        }
                    } label: {
                        Text(String(localized: "Cancel", comment: "Spreadsheet editor cancel button"))
                    }
                    .disabled(vm.isSaving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        saveSpreadsheetContent(vm: vm)
                    } label: {
                        if vm.isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(String(localized: "Save", comment: "Spreadsheet editor save button"))
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(vm.isSaving)
                }
            }
            .onAppear {
                spreadsheetHasUnsavedChanges = false
            }
        }
    }

    // MARK: - Mind Map read-only

    @ViewBuilder
    private func mindMapReadOnlyView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                editorStatusBanner(vm)
                draftBanner(vm)
                breadcrumbsBar(vm)
                titleSection(vm, note: note)
                Divider()

                if let json = vm.contentString, NoteEditorSaving.isUsableMindMapJSON(json) {
                    MindMapNoteView(
                        json: json,
                        imageBytes: { routeType, entityId in
                            await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                        },
                        openNote: { openLinkedNote($0) }
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let json = vm.contentString {
                    // Empty, or another type's content after a type change: editing starts a new map.
                    let isEmpty = json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ContentUnavailableView {
                        Label(
                            isEmpty
                                ? String(localized: "Empty Mind Map", comment: "Mind map note with no map yet")
                                : String(localized: "Can't Show as a Mind Map", comment: "Mind map note whose content is another type's"),
                            systemImage: "map"
                        )
                    } description: {
                        Text(isEmpty
                            ? String(localized: "Edit the note to start a mind map.", comment: "Mind map note with no map yet")
                            : String(
                                localized: "This note's content isn't a mind map. Edit the note to start one; saving it replaces the old content.",
                                comment: "Mind map note whose content is another type's"
                            ))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
            }
            .simultaneousGesture(longPressToEditGesture(vm: vm, note: note))

            if showFloatingEditButton {
                floatingButtonRow(vm: vm, note: note)
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .onAppear {
            presentFloatingEditOnNoteOpen(vm: vm, note: note)
            scheduleFloatingEditScrollSettlingEndIfNeeded()
        }
        .onChange(of: vm.isEditing) { _, editing in
            if editing {
                floatingEditSettlingEndWorkItem?.cancel()
                floatingEditSettlingEndWorkItem = nil
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    showFloatingEditButton = false
                }
            } else if floatingChipsEligible(vm: vm, note: note) {
                presentFloatingEditOnNoteOpen(vm: vm, note: note)
                scheduleFloatingEditScrollSettlingEndIfNeeded()
            }
        }
        .onChange(of: noteEditorLongPressToEdit) { _, _ in
            refreshFloatingEditVisibility(vm: vm, note: note)
        }
    }

    // MARK: - Mind Map editing

    @ViewBuilder
    private func mindMapEditingView(_ vm: NoteDetailViewModel) -> some View {
        ZStack(alignment: .bottomTrailing) {
            MindMapEditorView(
                noteId: vm.noteId,
                initialJSON: vm.editableContent,
                bridge: mindMapEditorBridge,
                onMapChanged: {
                    mindMapHasUnsavedChanges = true
                    vm.noteEditorChanged()
                    scheduleAutosave(vm: vm)
                },
                imageBytes: { routeType, entityId in
                    await vm.loadImageBytes(routeType: routeType, entityId: entityId)
                },
                currentJSON: { vm.editableContent },
                openNote: { openNoteFromMindMapEditor($0, vm: vm) },
                noteTitle: { await vm.noteTitle($0) }
            )
            .id(vm.editorIdentity)
            .onAppear {
                mindMapHasUnsavedChanges = false
            }

            if showsEditorSaveButton(vm) {
                mindMapSaveChip(vm: vm)
                    .padding(.trailing, 16)
                    .padding(.bottom, 72)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
    }

    /// As `openNoteFromCanvasEditor`: the editor stays open under the note.
    private func openNoteFromMindMapEditor(_ noteId: String, vm: NoteDetailViewModel) {
        guard noteId != vm.noteId else { return }
        mindMapEditorBridge.getMapData { json in
            DispatchQueue.main.async {
                if mindMapHasUnsavedChanges, NoteEditorSaving.isUsableMindMapJSON(json) { vm.editableContent = json }
                openLinkedNote(noteId)
            }
        }
    }

    @ViewBuilder
    private func mindMapSaveChip(vm: NoteDetailViewModel) -> some View {
        Button {
            saveFromSaveButton(vm: vm)
        } label: {
            ZStack {
                if vm.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image("SaveNoteFloating")
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(vm.isSaving)
        .accessibilityLabel(String(localized: "Save", comment: "Mind map save chip"))
    }

    private func saveMindMapContent(vm: NoteDetailViewModel, completion: ((Bool) -> Void)? = nil) {
        mindMapEditorBridge.getMapData { json in
            DispatchQueue.main.async {
                // `{}` means the map hasn't loaded: nothing to save (and saving it would erase the map).
                guard NoteEditorSaving.isUsableMindMapJSON(json) else {
                    completion?(true)
                    return
                }
                vm.editableContent = json
                vm.saveContent()
                mindMapHasUnsavedChanges = false
                completion?(!vm.isEditing)
            }
        }
    }

    // MARK: - Calendar (own layout to avoid nested ScrollViews)

    @ViewBuilder
    private func calendarDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            draftBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            CalendarNoteView(calendarRootNote: note)
        }
    }

    // MARK: - Kanban Board

    private func isKanbanNote(_ note: NoteItem?) -> Bool {
        guard let note else { return false }
        if note.isCalendarRoot { return false }
        return note.isSemanticKanban
    }

    /// The Grid, List, Table or Dashboard view a book shows here (Trilium's default for a book is Grid), or nil for
    /// notes with a view of their own (maps, boards, presentations, journal calendars) and for calendar collections.
    private func collectionViewToRender(_ note: NoteItem, vm: NoteDetailViewModel) -> NoteTypeChange.CollectionView? {
        guard note.type == .book || note.type == .collection else { return nil }
        if note.isCalendarRoot || isGeoMapNote(note, contentString: vm.contentString, vm: vm)
            || isPresentationNote(note) || isKanbanNote(note) {
            return nil
        }
        let view = NoteTypeChange.currentView(for: note)
        switch view {
        case .grid, .list, .table, .dashboard, .tasks: return view
        case .calendar, .geoMap, .board, .presentation: return nil
        }
    }

    @ViewBuilder
    /// An AI chat fills the note area like it does in Trilium: the transcript scrolls by itself and the reply box
    /// stays pinned at the bottom (and above the keyboard). Inside the read-only scroll view it sat below the fold.
    private func chatDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            if vm.isLoadingContent, vm.contentString == nil {
                ProgressView(String(localized: "Loading content…", comment: "Note body loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LlmChatNoteView(viewModel: vm, note: note, onOpenNote: { openLinkedNote($0) })
                    .frame(maxWidth: contentWidthLimit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func kanbanDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            draftBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            KanbanBoardView(viewModel: vm, note: note) { openLinkedNote($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Event calendar

    /// A collection shown as a calendar. The journal has a calendar of its own.
    private func isEventCalendar(_ note: NoteItem, vm: NoteDetailViewModel) -> Bool {
        (note.type == .book || note.type == .collection) && !note.isCalendarRoot
            && collectionViewToRender(note, vm: vm) == nil && NoteTypeChange.currentView(for: note) == .calendar
    }

    private func eventCalendarDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            EventCalendarView(viewModel: vm, note: note, appState: appState) { openLinkedNote($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Note map

    private func noteMapDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            NoteMapView(viewModel: vm, appState: appState) { openLinkedNote($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Presentation

    private func isPresentationNote(_ note: NoteItem?) -> Bool {
        guard let note else { return false }
        if note.isCalendarRoot { return false }
        return note.isSemanticPresentation
    }

    @ViewBuilder
    private func presentationDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            draftBanner(vm)
            breadcrumbsBar(vm)
            titleSection(vm, note: note)
            Divider()
            PresentationNoteView(viewModel: vm, note: note) { openLinkedNote($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Geo Map (map + scrollable sub-notes; long-press map to add pins)

    /// Fixed band height for the map editor. A `GeometryReader` wrapping the whole column (including a flexible `ScrollView`) often collapses the WKWebView in navigation, so Leaflet sees 0×0 and shows nothing.
    private static func geoMapEditorBandHeight() -> CGFloat {
        let screenH = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .map { $0.screen.bounds.height }
            .max() ?? 736
        return min(460, max(280, screenH * 0.38))
    }

    @ViewBuilder
    private func geoMapDetailView(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            editorStatusBanner(vm)
            draftBanner(vm)
            breadcrumbsBar(vm)
            geoMapTitleSection(vm, note: note)
            Divider()

            Group {
                switch geoMapImageState(for: note) {
                case .loading:
                    geoMapImageLoadingView
                case .unavailable(let isSVG):
                    geoMapImageUnavailableView(isSVG: isSVG)
                case .geo:
                    geoMapEditor(vm, note: note, image: nil)
                case .image(let image):
                    geoMapEditor(vm, note: note, image: image)
                        .id(image.key)
                }
            }
            .frame(height: Self.geoMapEditorBandHeight())
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) {
                // Places on the Earth, which an image doesn't have.
                if geoMapImageState(for: note) == .geo {
                    geoMapSearchBar(vm: vm, note: note)
                }
            }
            .clipped()

            geoMapSubnotesScrollArea(vm: vm, mapParentNote: note)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            geoMapDisplaySettings = GeoMapDisplaySettings(from: note, defaultStyle: GeoMapStyleID.triliumDefault(for: appState.serverAppInfo))
            geoMapCachedSettingsJSON = geoMapDisplaySettings.bridgeJSON()
            geoMapInitialViewportJSON = effectiveGeoMapViewportJSONForDisplay(vm.contentString)
            if !vm.hasDraft {
                vm.editableContent = vm.contentString ?? ""
            }
            loadGeoMapData(vm: vm, note: note)
        }
        .onChange(of: note.noteId) { _, _ in
            geoMapPins = []
            geoMapTracks = []
            geoMapShapes = []
            geoMapSubnoteTree = GeoMapSubnoteTreeState()
            clearGeoMapSelection()
            geoMapDisplaySettings = GeoMapDisplaySettings(from: note, defaultStyle: GeoMapStyleID.triliumDefault(for: appState.serverAppInfo))
            geoMapCachedSettingsJSON = geoMapDisplaySettings.bridgeJSON()
            geoMapInitialViewportJSON = effectiveGeoMapViewportJSONForDisplay(vm.contentString)
            if !vm.hasDraft {
                vm.editableContent = vm.contentString ?? ""
            }
            loadGeoMapData(vm: vm, note: note)
        }
        .onChange(of: geoMapDisplaySettings) { _, newSettings in
            geoMapCachedSettingsJSON = newSettings.bridgeJSON()
        }
        .alert(
            geoMapLocateFailure == .denied
                ? String(localized: "Location Is Off", comment: "Geo map locate: permission denied title")
                : String(localized: "Location Unavailable", comment: "Geo map locate: no fix title"),
            isPresented: Binding(get: { geoMapLocateFailure != nil }, set: { if !$0 { geoMapLocateFailure = nil } })
        ) {
            if geoMapLocateFailure == .denied, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Button(String(localized: "Open Settings", comment: "Geo map locate: open app settings")) {
                    UIApplication.shared.open(settingsURL)
                }
            }
            Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) {}
        } message: {
            Text(geoMapLocateFailure == .denied
                ? String(localized: "Allow Trinote to use your location in Settings to show where you are on the map.", comment: "Geo map locate: permission denied")
                : String(localized: "Your location couldn't be found right now. Try again in a moment.", comment: "Geo map locate: no fix"))
        }
        .sheet(isPresented: $geoMapShowSettings) {
            GeoMapSettingsSheet(
                settings: $geoMapDisplaySettings,
                styles: GeoMapStyleID.available(for: appState.serverAppInfo),
                isImageMap: geoMapSpace(for: note).isImage
            ) {
                saveGeoMapSettings(vm: vm, note: note)
            }
        }
        .fileImporter(
            isPresented: $geoMapShowGpxImporter,
            allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml],
            allowsMultipleSelection: false
        ) { result in
            handleGeoMapGpxImport(result: result, vm: vm, note: note)
        }
    }

    private func geoMapEditor(_ vm: NoteDetailViewModel, note: NoteItem, image: GeoMapImage?) -> some View {
            GeoMapEditorView(
                viewportJSON: image.map { GeoMapViewConfig.savedImageView(in: vm.contentString) ?? $0.defaultViewportJSON }
                    ?? (geoMapInitialViewportJSON.isEmpty
                        ? effectiveGeoMapViewportJSONForDisplay(vm.contentString)
                        : geoMapInitialViewportJSON),
                markers: geoMapPins,
                tracks: geoMapTracks,
                shapes: geoMapShapes,
                settingsJSON: geoMapCachedSettingsJSON,
                imageJSON: image?.bridgeJSON(fit: GeoMapViewConfig.savedImageView(in: vm.contentString) == nil) ?? "null",
                bridge: geoMapEditorBridge,
                onCreatePin: { lat, lng in
                    handleGeoMapCreatePin(vm: vm, note: note, lat: lat, lng: lng)
                },
                onMovePin: { noteId, lat, lng in
                    handleGeoMapMovePin(vm: vm, noteId: noteId, lat: lat, lng: lng)
                },
                onRemovePin: { noteId in
                    handleGeoMapRemovePin(vm: vm, noteId: noteId)
                },
                onViewportChanged: { json in
                    geoMapViewportSaveTask?.cancel()
                    geoMapViewportSaveTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard !Task.isCancelled else { return }
                        // The other kind of map's camera stays in the body, for when the map is switched back.
                        let canon = GeoMapViewConfig.merging(
                            Self.canonicalGeoMapViewportJSONForTriliumDesktop(json),
                            as: image == nil ? GeoMapViewConfig.geoKey : GeoMapViewConfig.imageKey,
                            into: vm.contentString
                        )
                        let trimmed = (vm.contentString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard canon != trimmed else { return }
                        vm.editableContent = canon
                        vm.saveContent()
                    }
                },
                onOpenPinNote: { pinNoteId in
                    openLinkedNote(pinNoteId)
                },
                onFeatureSelected: { noteId, kind, markFocus in
                    geoMapLastFeatureSelectTime = Date()
                    handleGeoMapFeatureSelected(vm: vm, noteId: noteId, kind: kind, markFocus: markFocus)
                },
                onSelectionCleared: {
                    if let selectedAt = geoMapLastFeatureSelectTime,
                       Date().timeIntervalSince(selectedAt) < 0.25 {
                        Log.geoMap.info("[geo-map-debug] selectionCleared ignored (recent feature select)")
                        return
                    }
                    clearGeoMapSelection()
                },
                onImportGpxRequested: {
                    geoMapShowGpxImporter = true
                },
                onLocateRequested: {
                    Task { @MainActor in
                        switch await geoMapLocator.currentLocation() {
                        case .success(let location):
                            geoMapEditorBridge.showUserLocation(
                                lat: location.coordinate.latitude,
                                lng: location.coordinate.longitude,
                                accuracyMeters: max(0, location.horizontalAccuracy)
                            )
                        case .failure(let failure):
                            geoMapEditorBridge.stopLocating()
                            geoMapLocateFailure = failure
                        }
                    }
                },
                onShapeDrawn: { kind, coordinates, radius in
                    handleGeoMapShapeDrawn(vm: vm, note: note, kind: kind, coordinates: coordinates, radiusMeters: radius)
                }
            )
            .equatable()
    }

    /// The search bar in the map's top leading corner: the map's own notes by title, typed coordinates, and places
    /// from OpenStreetMap, as on Trilium's web map.
    private func geoMapSearchBar(vm: NoteDetailViewModel, note: NoteItem) -> some View {
        GeoMapSearchBar(
            pins: geoMapPins,
            shapes: geoMapShapes,
            tracks: geoMapTracks,
            visibleBounds: { await geoMapEditorBridge.visibleBounds() },
            onPickNote: { noteId, kind in
                geoMapEditorBridge.selectFeature(noteId: noteId, kind: kind)
                geoMapLastFeatureSelectTime = Date()
                handleGeoMapFeatureSelected(vm: vm, noteId: noteId, kind: kind)
            },
            onShowPlace: { place in
                geoMapEditorBridge.showPlace(place)
            },
            onAddPin: { place in
                // Goes there (a row's pin button may be the first the map hears of the place); the new pin
                // replaces the searched-place mark.
                geoMapEditorBridge.showPlace(place)
                geoMapEditorBridge.clearPlace()
                handleGeoMapCreatePin(vm: vm, note: note, lat: place.lat, lng: place.lng, title: place.isUnnamed ? nil : place.name)
            },
            onClear: {
                geoMapEditorBridge.clearPlace()
            }
        )
        // A different map starts with an empty search.
        .id(note.noteId)
    }

    @ViewBuilder
    private func geoMapTitleSection(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        @Bindable var vm = vm
        let titleIconColumnWidth: CGFloat = 24
        let titleIconSpacing: CGFloat = 8

        VStack(alignment: .leading, spacing: 4) {
            if vm.editingTitle {
                HStack(alignment: .top, spacing: titleIconSpacing) {
                    Color.clear.frame(width: titleIconColumnWidth).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(String(localized: "Title", comment: "Note title field"), text: $vm.editedTitle)
                                .font(.title2.bold())
                                .foregroundStyle(noteDetailTitleForegroundColor(for: note))
                                .textFieldStyle(.roundedBorder)
                            Button(String(localized: "Save", comment: "Save title")) {
                                Task { await vm.renameNote() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isSaving)
                            Button(String(localized: "Cancel", comment: "Cancel title edit")) { vm.editingTitle = false }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        geoMapLastChangedRow(vm: vm, note: note)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: titleIconSpacing) {
                            noteTitleIconButton(vm: vm, note: note, width: titleIconColumnWidth)
                            Text(uiTitle(for: note))
                                .font(.title2.bold())
                                .foregroundStyle(noteDetailTitleForegroundColor(for: note))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        geoMapLastChangedRow(vm: vm, note: note)
                            .padding(.leading, titleIconColumnWidth + titleIconSpacing)
                    }
                    Spacer(minLength: 0)
                }
                .onTapGesture {
                    guard note.isContentWritable else { return }
                    vm.editedTitle = note.title
                    vm.editingTitle = true
                }
                .accessibilityLabel(String(localized: "Note title: \(uiTitle(for: note)). Tap to edit.", comment: "VoiceOver note title"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func geoMapLastChangedRow(vm: NoteDetailViewModel, note: NoteItem) -> some View {
        let canRefresh = vm.client != nil && vm.isOnline
        HStack(alignment: .center, spacing: 8) {
            if let modified = lastChangedCaption(for: note) {
                Text(modified)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(String(localized: "Last changed \(modified)", comment: "Accessibility"))
            } else {
                Spacer(minLength: 0)
            }
            Button {
                refreshGeoMap(vm: vm, note: note)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.rotate, options: .speed(1.5), isActive: geoMapRefreshing)
            }
            .buttonStyle(.plain)
            .disabled(!canRefresh || geoMapRefreshing)
            .opacity(canRefresh ? 1 : 0.4)
            .padding(.trailing, 6)
            .accessibilityLabel(String(localized: "Refresh map", comment: "Geo map: reload the map's markers from the server"))
            Button {
                geoMapShowSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Map settings", comment: "Geo map settings gear"))
        }
    }

    @ViewBuilder
    private func geoMapSubnotesScrollArea(vm: NoteDetailViewModel, mapParentNote: NoteItem) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 8).id("geoMapDetailTop")
                    if let selection = geoMapSelection {
                        GeoMapDetailPanel(
                            selection: selection,
                            pin: geoMapPins.first(where: { $0.noteId == selection.noteId }),
                            track: geoMapTracks.first(where: { $0.noteId == selection.noteId }),
                            shape: geoMapShapes.first(where: { $0.noteId == selection.noteId }),
                            space: geoMapSpace(for: mapParentNote),
                            pinHTML: geoMapDetailHTML,
                            gpxStats: geoMapDetailGPXStats,
                            onClose: { clearGeoMapSelection() },
                            onOpenNote: { openLinkedNote(selection.noteId) },
                            onMovePin: selection.kind == .pin ? {
                                geoMapEditorBridge.beginMovePin(noteId: selection.noteId)
                            } : nil,
                            onDelete: {
                                if selection.kind == .pin {
                                    handleGeoMapRemovePin(vm: vm, noteId: selection.noteId)
                                } else {
                                    handleGeoMapRemoveTrack(vm: vm, noteId: selection.noteId, mapParentNote: mapParentNote)
                                }
                            },
                            isArchived: vm.isCachedNoteArchived(selection.noteId),
                            onSetArchived: vm.client != nil && vm.isOnline
                                ? { handleGeoMapSetArchived($0, vm: vm, noteId: selection.noteId) }
                                : nil,
                            onNoteLinkTapped: { openLinkedNote($0) },
                            onFocusMark: { focus in
                                geoMapFocusedMarkId = focus.markId
                                geoMapEditorBridge.focusTrackMark(focus)
                            },
                            focusedMarkId: $geoMapFocusedMarkId
                        )
                    } else {
                        if vm.childNotes.isEmpty && !vm.isLoadingChildren {
                            Text(
                                String(
                                    localized: "Sub-notes appear here. Long-press the map to add a location.",
                                    comment: "Geo map: empty sub-note list hint below map"
                                )
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                        }
                        GeoMapSubnoteTree(
                            rootChildren: vm.childNotes,
                            isLoadingRoot: vm.isLoadingChildren,
                            state: $geoMapSubnoteTree,
                            reloadKey: geoMapLayersRevision,
                            title: { child in
                                NoteItem.maskedStoredTitle(
                                    child.title,
                                    isProtected: child.isProtected,
                                    protectedSessionActive: appState.protectedSessionActive
                                )
                            },
                            mapFeature: { geoMapFeatureKind(forNoteId: $0) },
                            cachedChildren: { vm.cachedChildSummaries(ofParents: $0) },
                            serverChildren: { await vm.serverChildSummaries(ofParents: $0) },
                            onOpen: { openLinkedNote($0) },
                            onShowOnMap: { noteId, kind in
                                geoMapEditorBridge.focusFeature(noteId: noteId, kind: kind)
                            }
                        )
                    }
                    Color.clear.frame(minHeight: 80)
                }
                .frame(maxWidth: .infinity)
            }
            .onChange(of: geoMapSelection?.id) { _, newId in
                guard newId != nil else { return }
                if geoMapFocusedMarkId == nil {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("geoMapDetailTop", anchor: .top)
                    }
                }
            }
            .onChange(of: geoMapFocusedMarkId) { _, markId in
                scrollGeoMapDetailToMark(markId, proxy: proxy)
            }
            .onChange(of: geoMapDetailGPXStats?.pointCount) { _, _ in
                scrollGeoMapDetailToMark(geoMapFocusedMarkId, proxy: proxy)
            }
        }
        .refreshable {
            await vm.refreshFromPull()
            geoMapLayersRevision &+= 1
            loadGeoMapData(vm: vm, note: mapParentNote, force: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadGeoMapData(vm: NoteDetailViewModel, note: NoteItem, force: Bool = false) {
        let now = Date()
        if !force,
           note.noteId == geoMapLastLoadNoteId,
           now.timeIntervalSince(geoMapLastLoadAt) < 10 {
            return
        }
        geoMapLastLoadNoteId = note.noteId
        geoMapLastLoadAt = now
        applyGeoMapDisplaySettings(from: note)
        Task { @MainActor in
            await reloadGeoMapLayers(vm: vm, note: note)
        }
    }

    private func applyGeoMapDisplaySettings(from note: NoteItem) {
        let newSettings = GeoMapDisplaySettings(from: note, defaultStyle: GeoMapStyleID.triliumDefault(for: appState.serverAppInfo))
        if newSettings != geoMapDisplaySettings {
            geoMapDisplaySettings = newSettings
            geoMapCachedSettingsJSON = newSettings.bridgeJSON()
        }
    }

    /// The map's pins, shapes and tracks from the server (the cache offline), kept when they changed.
    @MainActor
    private func reloadGeoMapLayers(vm: NoteDetailViewModel, note: NoteItem, freshImage: Bool = false) async {
        // An image that can't be drawn has nothing to place pins on.
        guard let space = await resolveGeoMapSpace(vm: vm, note: note, freshImage: freshImage) else { return }
        let pins: [GeoMapPin]
        let tracks: [GeoMapTrack]
        let shapes: [GeoMapShape]
        if vm.client != nil, vm.isOnline {
            (pins, shapes, tracks) = await vm.fetchGeoMapLayersFromServer(note: note, space: space)
        } else {
            (pins, shapes, tracks) = vm.geoMapLayersFromCache(space: space)
        }
        if pins == geoMapPins, tracks == geoMapTracks, shapes == geoMapShapes {
            return
        }
        geoMapPins = pins
        geoMapTracks = tracks
        geoMapShapes = shapes
        geoMapLayersRevision &+= 1
        Log.geoMap.info(
            "[geo-map-debug] loadGeoMapData pins=\(pins.count) tracks=\(tracks.count) shapes=\(shapes.count) online=\(vm.isOnline)"
        )
    }

    /// The coordinate space of this map, looking its picture up the first time; `nil` while there's no image to draw on.
    @MainActor
    private func resolveGeoMapSpace(vm: NoteDetailViewModel, note: NoteItem, freshImage: Bool) async -> GeoMapSpace? {
        guard let request = GeoMapImageRequest(note: note) else {
            geoMapImageLoaded = nil
            return .geo
        }
        if freshImage || geoMapImageLoaded?.request != request {
            let state = await vm.loadGeoMapImage(request, fresh: freshImage)
            // A note switched while the picture came in has its own.
            guard GeoMapImageRequest(note: vm.note ?? note) == request else { return nil }
            geoMapImageLoaded = GeoMapImageLoaded(request: request, state: state)
        }
        guard case .image(let image)? = geoMapImageLoaded?.state else { return nil }
        return .image(image.space)
    }

    /// The refresh button over the map: the map note and its sub-notes from the server, then every pin, shape and
    /// track under it, and the map drawn again from exactly those.
    private func refreshGeoMap(vm: NoteDetailViewModel, note: NoteItem) {
        guard !geoMapRefreshing else { return }
        geoMapRefreshing = true
        // Loads that the note's own refresh sets off wait their turn; this one reads the layers itself.
        geoMapLastLoadNoteId = note.noteId
        geoMapLastLoadAt = Date()
        Task { @MainActor in
            defer { geoMapRefreshing = false }
            await vm.refresh(force: true)
            let latest = vm.note?.noteId == note.noteId ? (vm.note ?? note) : note
            applyGeoMapDisplaySettings(from: latest)
            let revision = geoMapLayersRevision
            await reloadGeoMapLayers(vm: vm, note: latest, freshImage: true)
            // The sub-note tree reads its deeper levels again even when the map's layers came back the same.
            if geoMapLayersRevision == revision { geoMapLayersRevision &+= 1 }
            geoMapLastLoadAt = Date()
            geoMapEditorBridge.redrawLayers(markers: geoMapPins, tracks: geoMapTracks, shapes: geoMapShapes)
            if let selection = geoMapSelection, geoMapFeatureKind(forNoteId: selection.noteId) == nil {
                clearGeoMapSelection()
            }
        }
    }

    private func loadGeoMapPins(vm: NoteDetailViewModel, note: NoteItem) {
        loadGeoMapData(vm: vm, note: note)
    }

    /// What a note is on this map: a pin, a GPX track or a drawn shape (nil when it isn't on it).
    private func geoMapFeatureKind(forNoteId noteId: String) -> GeoMapFeatureKind? {
        if geoMapPins.contains(where: { $0.noteId == noteId }) { return .pin }
        if geoMapTracks.contains(where: { $0.noteId == noteId }) { return .track }
        if geoMapShapes.contains(where: { $0.noteId == noteId }) { return .shape }
        return nil
    }

    private func clearGeoMapSelection() {
        geoMapSelection = nil
        geoMapDetailHTML = nil
        geoMapDetailGPXStats = nil
        geoMapFocusedMarkId = nil
        geoMapLastScrolledMarkId = nil
        geoMapEditorBridge.clearSelection()
    }

    private func geoMapDetailScrollAnchorId(for rawMarkId: String) -> String? {
        guard let selection = geoMapSelection, selection.kind == .track,
              let track = geoMapTracks.first(where: { $0.noteId == selection.noteId }) else { return nil }
        if rawMarkId == "summary" {
            guard let stats = geoMapDetailGPXStats,
                  let focus = track.journeyFocus(at: 0, stats: stats) else { return nil }
            return GeoMapMarkFocus.scrollAnchorId(for: focus.markId)
        }
        let normalized = GeoMapMarkFocus.normalizedListMarkId(rawMarkId)
        if normalized.hasPrefix("waypoint:") || normalized.hasPrefix("line-start:") {
            return GeoMapMarkFocus.scrollAnchorId(for: normalized)
        }
        return nil
    }

    private func scrollGeoMapDetailToMark(_ rawMarkId: String?, proxy: ScrollViewProxy) {
        guard let rawMarkId, rawMarkId != geoMapLastScrolledMarkId,
              let anchorId = geoMapDetailScrollAnchorId(for: rawMarkId) else { return }
        geoMapLastScrolledMarkId = rawMarkId
        Log.geoMap.info("[geo-map-debug] scrollToMark raw=\(rawMarkId) anchor=\(anchorId)")
        withAnimation(.easeOut(duration: 0.25)) {
            proxy.scrollTo(anchorId, anchor: .center)
        }
    }

    private func handleGeoMapFeatureSelected(
        vm: NoteDetailViewModel,
        noteId: String,
        kind: GeoMapFeatureKind,
        markFocus: GeoMapMarkFocus? = nil
    ) {
        let nextMarkId = markFocus?.markId
        if geoMapSelection?.noteId == noteId,
           geoMapSelection?.kind == kind,
           geoMapFocusedMarkId == nextMarkId {
            Log.geoMap.info("[geo-map-debug] featureSelected SKIP duplicate noteId=\(noteId) markId=\(nextMarkId ?? "nil")")
            return
        }
        Log.geoMap.info("[geo-map-debug] featureSelected noteId=\(noteId) kind=\(kind.rawValue) markId=\(nextMarkId ?? "nil")")
        let isSameNote = geoMapSelection?.noteId == noteId
        geoMapSelection = GeoMapSelection(noteId: noteId, kind: kind)
        geoMapFocusedMarkId = nextMarkId
        if nextMarkId != geoMapLastScrolledMarkId {
            geoMapLastScrolledMarkId = nil
        }
        if !isSameNote || kind != .track {
            geoMapDetailHTML = nil
            geoMapDetailGPXStats = nil
        }
        Task {
            if kind == .pin || kind == .shape {
                geoMapDetailHTML = await vm.geoMapChildHTML(for: noteId)
            } else if let track = geoMapTracks.first(where: { $0.noteId == noteId }) {
                geoMapDetailGPXStats = GeoMapGPXParser.parse(track.gpxXML)
            }
        }
    }

    private func saveGeoMapSettings(vm: NoteDetailViewModel, note: NoteItem) {
        geoMapEditorBridge.applySettings(geoMapDisplaySettings.bridgeJSON())
        guard let client = vm.client else { return }
        Task {
            do {
                let updated = try await geoMapDisplaySettings.apply(to: note, via: client)
                vm.note = updated
            } catch {
                Log.geoMap.error("Failed to save geo map settings: \(error.localizedDescription)")
            }
        }
    }

    private func handleGeoMapGpxImport(result: Result<[URL], Error>, vm: NoteDetailViewModel, note: NoteItem) {
        switch result {
        case .failure(let error):
            Log.geoMap.error("GPX import picker failed: \(error.localizedDescription)")
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let data = try Data(contentsOf: url)
                    let track = try await vm.importGeoMapGpxFile(
                        data: data,
                        filename: url.lastPathComponent,
                        parentNoteId: note.noteId
                    )
                    geoMapTracks.append(track)
                    geoMapEditorBridge.loadTracks(geoMapTracks.bridgeJSONArray())
                    await vm.loadChildNotes()
                    appState.backgroundSyncPendingChanges()
                } catch {
                    Log.geoMap.error("GPX import failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func handleGeoMapRemoveTrack(vm: NoteDetailViewModel, noteId: String, mapParentNote: NoteItem) {
        // Issue #44: a protected pin or track may need protected notes unlocked first.
        ProtectedDeleteGuard.requestDelete(noteIds: [noteId], appState: appState, request: $protectedDeleteRequest) {
            Task {
                let ok = await vm.deleteChildNote(noteId: noteId)
                guard ok else { return }
                clearGeoMapSelection()
                if vm.client != nil, vm.isOnline {
                    await vm.refreshDirectChildrenMetadataFromServer()
                } else {
                    await vm.loadChildNotes()
                }
                loadGeoMapData(vm: vm, note: mapParentNote, force: true)
            }
        }
    }

    /// Saves a shape drawn on the map as Trilium v0.106 does: a text note under the map carrying `#geoShape`, named by
    /// a map's `#titleTemplate` where it has one, with no `#iconClass` (the shape's own icon shows). Drawn at once.
    private func handleGeoMapShapeDrawn(
        vm: NoteDetailViewModel,
        note: NoteItem,
        kind: GeoMapShape.Kind,
        coordinates: [[Double]],
        radiusMeters: Double?
    ) {
        let space = geoMapSpace(for: note)
        guard let value = space.serializeShape(kind: kind, coordinates: coordinates, radiusMeters: radiusMeters) else { return }
        Task {
            guard let profileId = vm.serverProfileId else { return }
            let title = String(localized: "New Shape", comment: "Default title for a shape drawn on a geo map")
            do {
                let (newNoteId, _) = try PersistenceManager.shared.createOfflineChildNote(
                    parentNoteId: note.noteId,
                    title: title,
                    noteType: "text",
                    mime: "text/html",
                    initialContent: "",
                    serverProfileId: profileId,
                    initialAttributes: [NoteCreationAttribute(type: "label", name: space.shapeLabel, value: value)],
                    useParentTitleTemplate: true
                )
                if let shape = space.shape(noteId: newNoteId, title: title, value: value, color: nil) {
                    geoMapShapes.append(shape)
                }
                await vm.loadChildNotes()
                appState.backgroundSyncPendingChanges()
            } catch {
                Log.geoMap.error("Failed to create geo map shape: \(error.localizedDescription)")
            }
        }
    }

    /// `placeName` titles a pin dropped on a searched place (as the web map does); without one, the default title
    /// stands in and a map's `#titleTemplate` names the pin.
    private func handleGeoMapCreatePin(vm: NoteDetailViewModel, note: NoteItem, lat: Double, lng: Double, title placeName: String? = nil) {
        let space = geoMapSpace(for: note)
        Task {
            guard let profileId = vm.serverProfileId else { return }
            let title = placeName ?? String(localized: "New Location", comment: "Default title for new geo map pin")
            do {
                let (newNoteId, _) = try PersistenceManager.shared.createOfflineChildNote(
                    parentNoteId: note.noteId,
                    title: title,
                    noteType: "text",
                    mime: "text/html",
                    initialContent: "",
                    serverProfileId: profileId,
                    // v0.106 writes no #iconClass on new markers, so a template's or #child:iconClass icon applies and
                    // the default pin shows otherwise; older servers show a plain note icon without one.
                    initialAttributes: [NoteCreationAttribute(type: "label", name: space.locationLabel, value: space.serializeLocation(lat: lat, lng: lng))]
                        + (TriliumServerCompatibility.supportsGeoNoteIcons(appState.serverAppInfo)
                            ? []
                            : [NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-map-pin")]),
                    // "New Location" is a placeholder: a map's #titleTemplate names new markers, as on the web.
                    useParentTitleTemplate: placeName == nil
                )

                let pin = GeoMapPin(noteId: newNoteId, title: title, lat: lat, lng: lng)
                geoMapPins.append(pin)
                geoMapEditorBridge.addPin(noteId: newNoteId, title: title, lat: lat, lng: lng)
                await vm.loadChildNotes()
                appState.backgroundSyncPendingChanges()
            } catch {
                Log.geoMap.error("Failed to create geo map pin: \(error.localizedDescription)")
            }
        }
    }

    private func handleGeoMapMovePin(vm: NoteDetailViewModel, noteId: String, lat: Double, lng: Double) {
        let space = vm.note.map { geoMapSpace(for: $0) } ?? .geo
        Task {
            guard let client = vm.client else { return }
            do {
                let noteResp = try await client.getNote(noteId)
                let noteItem = NoteItem(from: noteResp)
                if let existingAttr = noteItem.attributes.first(where: { $0.type == .label && $0.name == space.locationLabel }) {
                    try await client.deleteAttribute(noteId: noteId, attributeId: existingAttr.attributeId)
                }
                try await client.createAttribute(CreateAttributeRequest(
                    noteId: noteId, type: "label", name: space.locationLabel,
                    value: space.serializeLocation(lat: lat, lng: lng), isInheritable: nil, position: nil
                ))
                if let idx = geoMapPins.firstIndex(where: { $0.noteId == noteId }) {
                    let existing = geoMapPins[idx]
                    geoMapPins[idx] = GeoMapPin(
                        noteId: noteId, title: existing.title, lat: lat, lng: lng,
                        iconClass: existing.iconClass, color: existing.color
                    )
                }
                if let n = vm.note {
                    loadGeoMapPins(vm: vm, note: n)
                }
            } catch {
                Log.geoMap.error("Failed to move geo map pin: \(error.localizedDescription)")
            }
        }
    }

    /// Archives a place or takes it back; a map without `#includeArchived` then leaves it out.
    private func handleGeoMapSetArchived(_ isArchived: Bool, vm: NoteDetailViewModel, noteId: String) {
        Task {
            let ok = isArchived
                ? await vm.setNoteLabel(noteId: noteId, name: NoteArchiving.labelName, value: "")
                : await vm.removeNoteLabel(noteId: noteId, name: NoteArchiving.labelName)
            guard ok, let mapNote = vm.note else { return }
            if isArchived, !mapNote.isLabelTruthy("includeArchived") {
                if geoMapSelection?.noteId == noteId { clearGeoMapSelection() }
                geoMapPins.removeAll { $0.noteId == noteId }
                geoMapEditorBridge.removePin(noteId: noteId)
            }
            loadGeoMapData(vm: vm, note: mapNote, force: true)
        }
    }

    private func handleGeoMapRemovePin(vm: NoteDetailViewModel, noteId: String) {
        // Issue #44: a protected pin or track may need protected notes unlocked first.
        ProtectedDeleteGuard.requestDelete(noteIds: [noteId], appState: appState, request: $protectedDeleteRequest) {
            Task {
                let ok = await vm.deleteChildNote(noteId: noteId)
                guard ok else { return }
                if geoMapSelection?.noteId == noteId { clearGeoMapSelection() }
                geoMapPins.removeAll { $0.noteId == noteId }
                geoMapEditorBridge.removePin(noteId: noteId)
                if vm.client != nil, vm.isOnline {
                    await vm.refreshDirectChildrenMetadataFromServer()
                } else {
                    await vm.loadChildNotes()
                }
                if let n = vm.note {
                    loadGeoMapData(vm: vm, note: n, force: true)
                }
            }
        }
    }

    /// Rewrites geo map blob to Trilium desktop’s shape: `{ "view": { "center": { "lat", "lng" }, "zoom" } }`.
    /// Fixes legacy top-level `{ center, zoom }`, and bad longitude keys (`Ing` vs `lng`) so Leaflet on desktop can parse.
    private static func canonicalGeoMapViewportJSONForTriliumDesktop(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return raw
        }
        var view = root["view"] as? [String: Any]
        if view == nil, root["center"] != nil, root["zoom"] != nil {
            view = ["center": root["center"] as Any, "zoom": root["zoom"] as Any]
        }
        guard var viewDict = view, let zoom = viewDict["zoom"] else { return raw }

        let centerAny = viewDict["center"]
        var latVal: Double?
        var lngVal: Double?

        if let arr = centerAny as? [Any], arr.count >= 2 {
            latVal = doubleFromJSONNumber(arr[0])
            lngVal = doubleFromJSONNumber(arr[1])
        } else if let dict = centerAny as? [String: Any] {
            latVal = doubleFromJSONNumber(dict["lat"])
            lngVal = doubleFromJSONNumber(dict["lng"])
                ?? doubleFromJSONNumber(dict["Ing"])
                ?? doubleFromJSONNumber(dict["long"])
                ?? doubleFromJSONNumber(dict["lon"])
        }

        guard let lat = latVal, let lng = lngVal, let zoomVal = doubleFromJSONNumber(zoom) else { return raw }

        let canonical: [String: Any] = [
            "view": [
                "center": [
                    "lat": (lat * 10000).rounded() / 10000,
                    "lng": (lng * 10000).rounded() / 10000,
                ],
                "zoom": (zoomVal * 100).rounded() / 100,
            ]
        ]
        guard let out = try? JSONSerialization.data(withJSONObject: canonical, options: [.sortedKeys]),
              let s = String(data: out, encoding: .utf8) else { return raw }
        return s
    }

    private static func doubleFromJSONNumber(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }

    /// JSON body shape Trilium uses for geo map viewport (`view.center` + `view.zoom`).
    /// Also accepts legacy Trinote saves that omitted the `view` wrapper.
    private func geoMapViewportJSONMatches(_ contentString: String?) -> Bool {
        guard let content = contentString, !content.isEmpty,
              let data = content.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        func hasZoom(_ any: Any?) -> Bool { any is NSNumber }
        if let view = obj["view"] as? [String: Any], view["center"] != nil, hasZoom(view["zoom"]) {
            return true
        }
        if obj["center"] != nil, hasZoom(obj["zoom"]) { return true }
        return false
    }

    /// Detects geo map notes: semantic geo (`geoMap` or `book` + `#viewType=geoMap`), or a `book` whose body is viewport
    /// JSON or that has a child with `#geolocation` in cache. Only collections are read this way: a note changed from a
    /// geo map to another type keeps the viewport JSON as its content and must show as that type.
    /// Calendar roots are excluded even if children have geolocation labels.
    private func isGeoMapNote(_ note: NoteItem?, contentString: String?, vm: NoteDetailViewModel?) -> Bool {
        guard let note else { return false }
        if note.isCalendarRoot { return false }
        if note.isSemanticGeoMap { return true }
        guard note.type == .book || note.type == .collection else { return false }
        // Trilium reads `#viewType` only: a collection that says Grid, List or Board is never a map, whatever its
        // body or children look like. The checks below are for maps whose label this device doesn't have.
        if let resolved = note.resolvedViewTypeLabelValue {
            return resolved.caseInsensitiveCompare("geoMap") == .orderedSame
        }
        if geoMapViewportJSONMatches(contentString) { return true }
        if let vm, vm.cachedAnyChildHasGeolocationLabel() { return true }
        return false
    }

    /// Valid Trilium-shaped viewport JSON for map WebViews; defaults when body is empty or not yet loaded.
    private func effectiveGeoMapViewportJSONForDisplay(_ contentString: String?) -> String {
        let trimmed = (contentString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, geoMapViewportJSONMatches(contentString) else {
            return NoteType.emptyGeoMapJSON
        }
        return Self.canonicalGeoMapViewportJSONForTriliumDesktop(trimmed)
    }

    private func handleEditorPhotoPicks(_ images: [PhotoLibraryImage]) async {
        let batch = Array(images.prefix(20))
        guard !batch.isEmpty, let vm = viewModel else { return }
        // Reserve a slot per photo before the first upload, then fill them as each one lands.
        let webView = editorWebView
        // Before the batch starts, which uses up the insert point.
        let excerptNoteId = await Self.excerptNoteAtInsertPoint(webView: webView)
        Self.beginEditorImageBatch(webView: webView, count: batch.count)
        await vm.uploadPhotosAsAttachments(batch, ownerNoteId: excerptNoteId) { insert in
            Self.insertBatchImageInEditor(webView: webView, insert: insert)
        }
        Self.endEditorImageBatch(webView: webView)
    }

    private func handleEditorFilePick(_ result: Result<[URL], Error>) async {
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }

            guard url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }

            let data = try Data(contentsOf: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let filename = url.lastPathComponent.isEmpty ? "attachment" : url.lastPathComponent

            if mime.hasPrefix("image/") {
                let imageData: Data
                let imageMime: String
                if let uiImage = UIImage(data: data), let jpeg = uiImage.jpegData(compressionQuality: 0.8) {
                    imageData = jpeg
                    imageMime = "image/jpeg"
                } else {
                    imageData = data
                    imageMime = mime
                }
                imageToInsert = "data:\(imageMime);base64,\(imageData.base64EncodedString())"
            } else {
                presentAttachmentUploadNamePrompt(data: data, mime: mime, filename: filename)
            }
        } catch {
            Log.ui.error("Editor file pick failed: \(error.localizedDescription)")
        }
    }

    @ViewBuilder
    private func codeEditingView(_ vm: NoteDetailViewModel) -> some View {
        let isMarkdown = vm.note.map { $0.type == .markdown || CodeNoteLanguage.isMarkdownMime($0.mime) } ?? false
        let mode = isMarkdown ? markdownEditorMode : .source
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                // Sideways with the keyboard up the picker would take a third of what's left; it's back with the keyboard down.
                if isMarkdown && !isLandscapeTyping {
                    MarkdownViewModePicker(mode: markdownEditorModeBinding, modes: MarkdownViewMode.editingModes)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                }
                if !isMarkdown && !isLandscapeTyping, vm.scriptRunKind != nil, let note = vm.note {
                    ScriptRunButtonRow(title: ScriptRunKind.runTitle(for: note), isRunning: vm.scriptRunSession?.isRunning == true) {
                        runScript(vm)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
                if mode == .split {
                    MarkdownSplitLayout(sourceScrollsItself: true) {
                        codeTextEditor(vm)
                    } preview: {
                        MarkdownLivePreview(
                            source: vm.editableContent,
                            baseURL: vm.serverBaseURL,
                            taskStates: TaskStateWebConfig.forNote(store: appState.taskStates, isMarkdown: true)
                        )
                    }
                } else {
                    codeTextEditor(vm)
                }
            }

            if showEditorSaveCancelChip && showsEditorSaveButton(vm) {
                editorSaveChip(vm: vm)
                    .padding(.trailing, 16)
                    .padding(.bottom, 62)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(2)
            }

            // What typing hides (the top bar sideways, the tab bar) is back once the keyboard is down. Code notes have
            // Hide Keyboard on their keyboard bar.
            if isMarkdown && editorOffersHideKeyboard(vm) {
                HideKeyboardButton { codeEditorFocused = false }
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .transition(.opacity)
                    .zIndex(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Self.editorSaveButtonAnimation, value: showsEditorSaveButton(vm))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            let raised = LandscapeTyping.softwareKeyboardRaised(after: note)
            guard raised != codeEditorKeyboardRaised else { return }
            withAnimation(.easeInOut(duration: 0.25)) { codeEditorKeyboardRaised = raised }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            guard codeEditorKeyboardRaised else { return }
            withAnimation(.easeInOut(duration: 0.25)) { codeEditorKeyboardRaised = false }
        }
        .onAppear {
            editorSaveCancelScrollBaselineReady = false
            lastEditorScrollOffsetY = 0
            cancelEditorSaveChipIdleShowTask()
            editorSaveChipIgnoreTypingUntil = Date().addingTimeInterval(Self.editorSaveChipIgnoreTypingAfterAppear)
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showEditorSaveCancelChip = true
            }
        }
        .onDisappear {
            cancelEditorSaveChipIdleShowTask()
            codeEditorKeyboardRaised = false
        }
        .onChange(of: vm.editableContent) { _, body in
            handleEditorSaveChipTypingActivity()
            if vm.noteEditedBody(body) { scheduleAutosave(vm: vm) }
        }
    }

    /// The plain text editor of code and Markdown notes. Code notes type straight quotes and get the code keyboard bar.
    private func codeTextEditor(_ vm: NoteDetailViewModel) -> some View {
        @Bindable var vm = vm
        let isMarkdown = vm.note.map { $0.type == .markdown || CodeNoteLanguage.isMarkdownMime($0.mime) } ?? false
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $vm.editableContent)
                .codeEditorKeyboard(!isMarkdown)
                .font(.system(.body, design: .monospaced))
                .focused($codeEditorFocused)
                .padding(.horizontal, 8)
                .scrollContentBackground(.hidden)
                .contentMargins(
                    .bottom,
                    NoteDetailFloatingChipLayout.scrollClearance(findBarPresented: false, editing: true),
                    for: .scrollContent
                )
                .modifier(CodeThemeForeground())
                .background(CodeThemeBackground().ignoresSafeArea(edges: .bottom))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if vm.editableContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Match UITextView origin: TextEditor’s 8pt horizontal padding + 5pt
                // `lineFragmentPadding`, and the default 8pt top `textContainerInset`.
                Text(String(localized: "Start writing…", comment: "Empty code note editor placeholder"))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.42))
                    .padding(.leading, 13)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(
            NoteDetailScrollOffsetReader { y, verticallyScrollable, _, _ in
                updateEditorSaveCancelChipVisibility(contentOffsetY: y, verticallyScrollable: verticallyScrollable)
            }
            .frame(width: 0, height: 0)
        )
    }

    /// Source or Split in the Markdown editor, remembered across notes; Source to begin with.
    private var markdownEditorMode: MarkdownViewMode {
        MarkdownViewMode.stored(markdownEditorModeRaw, offering: MarkdownViewMode.editingModes, fallback: .source)
    }

    private var markdownEditorModeBinding: Binding<MarkdownViewMode> {
        Binding(get: { markdownEditorMode }, set: { markdownEditorModeRaw = $0.rawValue })
    }

    @ViewBuilder
    private func attachmentsSection(_ vm: NoteDetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text(String(localized: "Attachments", comment: "Note detail section"))
                    .font(.headline)
                Spacer()
                if !vm.visibleAttachments.isEmpty {
                    Button {
                        showDeleteAllAttachmentsConfirm = true
                    } label: {
                        Label(
                            String(localized: "Remove All", comment: "Delete every attachment on the note"),
                            systemImage: "trash"
                        )
                    }
                    .disabled(vm.isSaving || !vm.isOnline)
                    .accessibilityLabel(
                        String(localized: "Remove all attachments", comment: "Accessibility label for delete-all attachments")
                    )
                }
                AttachmentUploadButton(noteId: vm.noteId, viewModel: vm)
            }
            .padding(.horizontal)
            .padding(.top, 8)

            if vm.visibleAttachments.isEmpty {
                Text(String(localized: "No attachments", comment: "Attachments empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(vm.visibleAttachments) { attachment in
                    AttachmentRow(attachment: attachment, viewModel: vm) { noteId, _ in
                        openLinkedNote(noteId)
                    }
                }
            }

            // What Trilium made for itself, folded away as in Trilium's own list.
            let madeByTrilium = vm.attachmentsMadeByTrilium
            if !madeByTrilium.isEmpty {
                DisclosureGroup(isExpanded: $showAttachmentsMadeByTrilium) {
                    Text(String(
                        localized: "Trilium keeps these for the note itself: pictures of link previews, view settings, the note's own preview. Remove All leaves them.",
                        comment: "Attachments: what the Made by Trilium group holds"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    ForEach(madeByTrilium) { attachment in
                        AttachmentRow(attachment: attachment, viewModel: vm) { noteId, _ in
                            openLinkedNote(noteId)
                        }
                        .padding(.horizontal, -16)
                    }
                } label: {
                    Text(String(
                        format: String(localized: "Made by Trilium (%lld)", comment: "Attachments: the folded group of attachments Trilium made for itself; the number is how many"),
                        madeByTrilium.count
                    ))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
            }
        }
        .alert(
            String(localized: "Remove All Attachments?", comment: "Delete-all attachments confirm title"),
            isPresented: $showDeleteAllAttachmentsConfirm
        ) {
            Button(String(localized: "Cancel", comment: "Cancel delete-all attachments"), role: .cancel) {}
            Button(
                String(localized: "Remove All", comment: "Confirm delete-all attachments"),
                role: .destructive
            ) {
                Task { await vm.deleteAllAttachments() }
            }
        } message: {
            Text(
                String(
                    localized: "Delete all \(vm.visibleAttachments.count) attachments from this note? This cannot be undone.",
                    comment: "Delete-all attachments confirm message; count is substituted"
                )
            )
        }
    }

    private func metadataSection(_ note: NoteItem, vm: NoteDetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Group {
                LabeledContent(String(localized: "Note ID", comment: "Metadata field"), value: note.noteId)
                LabeledContent(String(localized: "Type", comment: "Metadata field")) {
                    HStack(spacing: 8) {
                        Text(verbatim: metadataTypeName(note))
                        if vm.canChangeNoteType, canEditOnServer(vm), !vm.isEditing {
                            Button(String(localized: "Change…", comment: "Note details: change the note type")) {
                                showNoteTypePicker = true
                            }
                            .buttonStyle(.borderless)
                            .disabled(vm.isSaving)
                        }
                    }
                }
                LabeledContent(String(localized: "MIME", comment: "Metadata field"), value: note.mime)
                if !note.dateCreated.isEmpty {
                    LabeledContent(String(localized: "Created", comment: "Metadata field"), value: note.dateCreated)
                }
                if !note.dateModified.isEmpty {
                    LabeledContent(String(localized: "Modified", comment: "Metadata field"), value: note.dateModified)
                }
            }
            .font(.caption)

            HStack {
                Text(String(localized: "Attributes", comment: "Metadata section"))
                    .font(.caption.weight(.medium))
                Spacer()
                if !vm.needsProtectedSession {
                    Button(String(localized: "Edit", comment: "Note details: open the Attributes sheet")) {
                        attributesSheet = .attributes
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(vm.isEditing)
                }
            }
            .padding(.top, 4)
            let shown = OwnedAttributeEdits.editable(note.attributes)
            if shown.isEmpty {
                Text(String(localized: "No attributes yet.", comment: "Attributes sheet: note has none of its own"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { attr in
                HStack {
                    Image(systemName: attr.type == .label ? "tag" : "arrow.right")
                        .font(.caption2)
                    Text(verbatim: attr.name)
                        .font(.caption.weight(.medium))
                    Text(verbatim: metadataAttributeValue(attr, vm: vm))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }

    /// A relation's target by title, a secret masked, anything else as it is.
    private func metadataAttributeValue(_ attribute: AttributeItem, vm: NoteDetailViewModel) -> String {
        if attribute.type == .relation {
            return vm.cachedNoteTitle(attribute.value) ?? attribute.value
        }
        if AttributeSecrets.isSecret(type: attribute.type, name: attribute.name), !attribute.value.isEmpty {
            return String(repeating: "•", count: 8)
        }
        return attribute.value
    }

    /// The type as shown elsewhere, or the server's own name for a type this app doesn't know (such as `llmChat`).
    private func metadataTypeName(_ note: NoteItem) -> String {
        if let raw = note.serverTypeName, NoteType(rawValue: raw) == nil {
            if note.isPluginNote, let kind = PluginNotes.kind(mime: note.mime) { return kind.title }
            return raw
        }
        return note.uiNoteTypeDisplayName
    }

    @ToolbarContentBuilder
    private func noteToolbar(_ vm: NoteDetailViewModel, note: NoteItem) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            // First in group sits at the outer trailing edge (last-used quick action); ⋯ is to its left.
            if let quick = firstAvailableToolbarQuickAction(vm: vm, note: note) {
                Button {
                    performToolbarQuickAction(quick, vm: vm, note: note)
                } label: {
                    toolbarQuickActionLabel(quick, vm: vm, note: note)
                }
                .disabled(isToolbarQuickActionDisabled(quick, vm: vm))
                .accessibilityLabel(toolbarQuickActionAccessibilityLabel(quick, vm: vm, note: note))
            }

            // Not while editing: the AI could change the note under unsaved typing.
            if showsNoteAIChat(vm, note: note), !vm.isEditing {
                Button {
                    showNoteAIChat = true
                } label: {
                    Image(systemName: "sparkles")
                }
                .disabled(!appState.aiAvailability.canSend)
                .accessibilityLabel(String(localized: "Chat with AI…", comment: "Note overflow menu: open an AI chat about this note that can edit it"))
            } else if vm.isEditing, note.type == .canvas {
                CanvasInsertMenu(bridge: canvasEditorBridge)
            }

            Button {
                showNoteOverflowMenu = true
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(String(localized: "Note actions", comment: "Overflow menu"))
            .popover(isPresented: noteOverflowPresentationBinding(asPopover: true), arrowEdge: .top) {
                VStack(spacing: 0) {
                    noteOverflowActionButtons(vm: vm, note: note)
                }
                .padding(.vertical, 8)
                .modifier(NoteOverflowPopoverSizingModifier())
            }

            if usesNoteInspector {
                Button {
                    showsNoteInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .accessibilityLabel(
                    showsNoteInspector
                        ? String(localized: "Hide Note Panel", comment: "iPad: hide the table of contents / info column")
                        : String(localized: "Show Note Panel", comment: "iPad: show the table of contents / info column")
                )
            }
        }
    }

    // MARK: - Note inspector (iPad)

    /// iPad split layout: table of contents and note details in a column beside the note (Trilium's right
    /// pane) instead of below it.
    private var usesNoteInspector: Bool {
        noteWorkspace != nil && horizontalSizeClass == .regular
    }

    private var noteInspectorTab: NoteInspectorTab {
        get { NoteInspectorTab(rawValue: noteInspectorTabRaw) ?? .contents }
        nonmutating set { noteInspectorTabRaw = newValue.rawValue }
    }

    private var noteInspectorBinding: Binding<Bool> {
        Binding(
            get: { usesNoteInspector && showsNoteInspector },
            set: { showsNoteInspector = $0 }
        )
    }

    private func noteDetailsShown(_ vm: NoteDetailViewModel) -> Bool {
        usesNoteInspector ? showsNoteInspector && noteInspectorTab == .info : vm.showDetails
    }

    /// "Note Details": the inspector's Info tab on iPad, the section below the note elsewhere.
    private func toggleNoteDetails(_ vm: NoteDetailViewModel) {
        guard usesNoteInspector else {
            withAnimation { vm.showDetails.toggle() }
            return
        }
        if noteDetailsShown(vm) {
            showsNoteInspector = false
        } else {
            noteInspectorTab = .info
            showsNoteInspector = true
        }
    }

    @ViewBuilder
    private func noteInspector(_ vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            Picker(
                String(localized: "Note Panel", comment: "iPad note inspector tab picker"),
                selection: Binding(get: { noteInspectorTab }, set: { noteInspectorTab = $0 })
            ) {
                Text(String(localized: "Contents", comment: "iPad note inspector tab: table of contents")).tag(NoteInspectorTab.contents)
                Text(String(localized: "Info", comment: "iPad note inspector tab: note details")).tag(NoteInspectorTab.info)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            switch noteInspectorTab {
            case .contents:
                tableOfContents(vm)
            case .info:
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        metadataSection(note, vm: vm)
                        attachmentsSection(vm)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // Re-read headings when a document finishes loading, editing ends, or the tab shows.
        .task(id: "\(findControl.loadedHTMLDocumentCount)-\(vm.isEditing)-\(noteInspectorTabRaw)") {
            guard noteInspectorTab == .contents, !vm.isEditing else { return }
            let control = findControl
            tocHeadings = await withCheckedContinuation { continuation in
                control.readHeadings { continuation.resume(returning: $0) }
            }
        }
    }

    /// The note's headings in a sheet, where a narrow window has no inspector. Picking one goes there and closes it.
    private func tableOfContentsSheet(_ vm: NoteDetailViewModel) -> some View {
        NavigationStack {
            tableOfContents(vm) { showTableOfContents = false }
                .navigationTitle(String(localized: "Table of Contents", comment: "Note headings list"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", comment: "Close the note headings list")) {
                            showTableOfContents = false
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .task {
            let control = findControl
            tocHeadings = await withCheckedContinuation { continuation in
                control.readHeadings { continuation.resume(returning: $0) }
            }
        }
    }

    @ViewBuilder
    private func tableOfContents(_ vm: NoteDetailViewModel, onPick: (() -> Void)? = nil) -> some View {
        if vm.isEditing {
            ContentUnavailableView(
                String(localized: "Contents Show While Reading", comment: "iPad table of contents while editing"),
                systemImage: "list.bullet.indent",
                description: Text(editorIsNoteScreen(vm)
                    ? String(localized: "Tap Reading View at the top to see this note's headings.", comment: "iPad table of contents while a note is open in the editor it opens in")
                    : String(localized: "Save or cancel your edit to see this note's headings.", comment: "iPad table of contents while editing"))
            )
        } else if tocHeadings.isEmpty {
            ContentUnavailableView(
                String(localized: "No Headings", comment: "iPad table of contents empty"),
                systemImage: "list.bullet.indent",
                description: Text(String(localized: "Headings in this note appear here.", comment: "iPad table of contents empty hint"))
            )
        } else {
            let topLevel = tocHeadings.map(\.level).min() ?? 1
            List(tocHeadings) { heading in
                Button {
                    findControl.scrollToHeading(at: heading.index)
                    onPick?()
                } label: {
                    Text(heading.text)
                        .font(heading.level == topLevel ? .subheadline.weight(.semibold) : .subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .padding(.leading, CGFloat(heading.level - topLevel) * 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
            .listStyle(.plain)
        }
    }

    /// Wide windows (iPad) show the ⋯ actions as a popover on the button, like a desktop menu; narrow
    /// ones keep the bottom sheet.
    private func noteOverflowPresentationBinding(asPopover: Bool) -> Binding<Bool> {
        Binding(
            get: { showNoteOverflowMenu && (horizontalSizeClass == .regular) == asPopover },
            set: { if !$0 { showNoteOverflowMenu = false } }
        )
    }

    @ViewBuilder
    private func noteOverflowActionsSheet(vm: NoteDetailViewModel, note: NoteItem) -> some View {
        VStack(spacing: 0) {
            noteOverflowActionButtons(vm: vm, note: note)
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
        .modifier(NoteOverflowSheetSizingModifier())
    }

    @ViewBuilder
    private func noteOverflowActionButtons(vm: NoteDetailViewModel, note: NoteItem) -> some View {
        if editorIsNoteScreen(vm) {
            Button {
                dismissNoteOverflow()
                leaveEditor(vm: vm, to: .readingView)
            } label: {
                noteOverflowLabel(OpenInEditor.readingViewTitle, systemImage: OpenInEditor.readingViewSystemImage)
            }
            .buttonStyle(.plain)
            .disabled(isLeavingEditor || leaveEditorAfterMediaUpload != nil)
        }

        if note.isContentEditable {
            Button {
                dismissNoteOverflow()
                if editorIsNoteScreen(vm) {
                    saveFromSaveButton(vm: vm)
                } else if vm.isEditing {
                    saveEditedContent(vm: vm, note: note)
                } else {
                    vm.startEditing()
                }
            } label: {
                if vm.isEditing {
                    noteOverflowLabel(
                        String(localized: "Save", comment: "Save note from editor overflow menu"),
                        systemImage: "checkmark.circle"
                    )
                } else {
                    Label {
                        Text(String(localized: "Edit Note", comment: "Open note editor"))
                    } icon: {
                        Image("EditNoteFloating")
                            .renderingMode(.template)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, Self.noteOverflowRowVerticalPadding)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(
                vm.needsProtectedSession || (vm.isEditing && vm.isSaving)
                    || (editorIsNoteScreen(vm) && vm.autosaveStatus != .edited)
            )
        }

        // In an editor that is the note's screen there's only something to cancel once the note was changed.
        if vm.isEditing, !editorIsNoteScreen(vm) || vm.autosaveStatus == .edited || vm.cancelEditingNeedsConfirmation {
            Button {
                // After the menu closes: Cancel may ask first (Autosave already saved part of the edit).
                dismissNoteOverflowThen { cancelNoteEditing(vm: vm, note: note) }
            } label: {
                noteOverflowLabel(
                    String(localized: "Cancel Editing", comment: "Leave note editor from overflow menu"),
                    systemImage: "xmark"
                )
            }
            .buttonStyle(.plain)
        }

        if !vm.isEditing || editorIsNoteScreen(vm) {
            Button {
                recordToolbarQuickAction(.newChild)
                dismissNoteOverflowThen { vm.showCreateChild = true }
            } label: {
                noteOverflowLabel(String(localized: "New Child Note", comment: "Note overflow menu"), systemImage: "plus")
            }
            .buttonStyle(.plain)
        }

        if !note.isProtected || appState.protectedSessionActive {
            Button {
                recordToolbarQuickAction(.duplicate)
                if DuplicateNoteRequest.asksAboutSubNotes(note, serverAppInfo: appState.serverAppInfo) {
                    // The menu sheet goes first; the dialog's cover can't open over it.
                    dismissNoteOverflowThen { requestDuplicate(vm: vm, note: note) }
                } else {
                    dismissNoteOverflow()
                    requestDuplicate(vm: vm, note: note)
                }
            } label: {
                noteOverflowLabel(String(localized: "Duplicate", comment: "Note overflow menu"), systemImage: "doc.on.doc")
            }
            .buttonStyle(.plain)
            .disabled(vm.isSaving)
        }

        if note.noteId != TriliumTreeConstants.rootNoteId, !note.isProtected || appState.protectedSessionActive {
            Button {
                dismissNoteOverflowThen { showMoveParentPicker = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Move", comment: "Note overflow: move under another parent"),
                    systemImage: "arrow.forward.folder"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.client == nil || vm.isSaving)
        }

        Button {
            vm.editedTitle = note.title
            if vm.isEditing {
                // The title's field is in the reading view.
                dismissNoteOverflowThen { showRenameAlert = true }
            } else {
                dismissNoteOverflow()
                vm.editingTitle = true
            }
        } label: {
            noteOverflowLabel(String(localized: "Rename", comment: "Note overflow menu"), systemImage: "pencil")
        }
        .disabled(!note.isContentWritable)
        .buttonStyle(.plain)

        if canChangeNoteAppearance(note) {
            Button {
                dismissNoteOverflowThen { showAppearancePicker = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Change Icon/Color", comment: "Note overflow menu: open appearance picker"),
                    systemImage: "paintpalette"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isSaving)
        }

        if vm.canChangeNoteType {
            if canEditOnServer(vm) {
                Button {
                    dismissNoteOverflowThen { showNoteTypePicker = true }
                } label: {
                    noteOverflowLabel(
                        String(localized: "Change Note Type…", comment: "Note overflow menu: open the note type picker"),
                        systemImage: "doc.badge.gearshape"
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isEditing || vm.isSaving)
            } else {
                noteOverflowLabel(
                    String(localized: "Changing the type needs a connection", comment: "Note overflow: change note type offline"),
                    systemImage: "wifi.slash"
                )
                .foregroundStyle(.secondary)
                .disabled(true)
            }
        }

        if vm.canConvertToHandwriting, canEditOnServer(vm) {
            Button {
                dismissNoteOverflowThen { showConvertToHandwritingConfirm = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Convert to Handwriting Note…", comment: "Note overflow menu: make a canvas a handwriting note"),
                    systemImage: "pencil.and.scribble"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isEditing || vm.isSaving)
        }

        if vm.canAnnotatePDFByHand, canEditOnServer(vm) {
            Button {
                dismissNoteOverflowThen {
                    Task {
                        if let annotation = await vm.annotatePDFByHand() { openLinkedNote(annotation) }
                    }
                }
            } label: {
                noteOverflowLabel(
                    String(localized: "Annotate by Hand", comment: "Note overflow menu: write on a PDF's pages in a handwriting note"),
                    systemImage: "pencil.and.outline"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isSaving)
        }

        if showsNoteAIChat(vm, note: note) {
            Button {
                dismissNoteOverflowThen { showNoteAIChat = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Chat with AI…", comment: "Note overflow menu: open an AI chat about this note that can edit it"),
                    systemImage: "sparkles"
                )
            }
            .buttonStyle(.plain)
            .disabled(!appState.aiAvailability.canSend || vm.isEditing)
        }

        if note.type == .llmChat, !vm.needsProtectedSession {
            if note.isInLlmChatFolder {
                if canEditOnServer(vm) {
                    Button {
                        dismissNoteOverflowThen { Task { await vm.keepChat() } }
                    } label: {
                        noteOverflowLabel(
                            String(localized: "Keep Chat", comment: "Note overflow menu: move an AI chat out of Trilium's hidden history folder into the notes"),
                            systemImage: "tray.and.arrow.down"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isSaving || vm.chatSession?.isStreaming == true)
                } else {
                    noteOverflowLabel(
                        String(localized: "Keeping the chat needs a connection", comment: "Note overflow: Keep Chat offline"),
                        systemImage: "wifi.slash"
                    )
                    .foregroundStyle(.secondary)
                    .disabled(true)
                }
            }
            if let session = vm.chatSession, session.canRegenerate, canEditOnServer(vm), appState.aiAvailability.canSend {
                Button {
                    dismissNoteOverflowThen { session.regenerateLastReply() }
                } label: {
                    noteOverflowLabel(
                        String(localized: "Regenerate Last Reply", comment: "Note overflow menu: ask the AI to answer the last message again"),
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.plain)
            }
        }

        if vm.canChangeSubtreeProtection {
            if canEditOnServer(vm) {
                Button {
                    let protect = !note.isProtected
                    dismissNoteOverflowThen {
                        subtreeProtectionPassword = ""
                        pendingSubtreeProtection = protect
                    }
                } label: {
                    noteOverflowLabel(
                        SubtreeProtection.menuTitle(protect: !note.isProtected),
                        systemImage: SubtreeProtection.menuSystemImage(protect: !note.isProtected)
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isEditing || vm.isSaving || vm.isChangingProtection)
            } else {
                noteOverflowLabel(SubtreeProtection.needsConnectionTitle, systemImage: "wifi.slash")
                .foregroundStyle(.secondary)
                .disabled(true)
            }
        }

        if appState.supportsNotifications, !vm.needsProtectedSession, SubtreeProtection.canChange(noteId: vm.noteId) {
            Button {
                dismissNoteOverflowThen { attributesSheet = .reminders }
            } label: {
                noteOverflowLabel(
                    String(localized: "Set Reminder…", comment: "Note menu: add or change the note's reminders (Trilium's wording)"),
                    systemImage: "alarm"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isEditing || !canEditOnServer(vm))
        }

        if appState.serverIsV0109, AlwaysLight.applies(to: note), !vm.needsProtectedSession {
            Button {
                dismissNoteOverflow()
                Task { await vm.setBooleanLabel(AlwaysLight.labelName, !note.isAlwaysLight) }
            } label: {
                HStack {
                    noteOverflowLabel(AlwaysLight.title, systemImage: "sun.max")
                    if note.isAlwaysLight {
                        Image(systemName: "checkmark").foregroundStyle(.secondary).padding(.trailing, 20)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!canEditOnServer(vm))
            .accessibilityAddTraits(note.isAlwaysLight ? .isSelected : [])
        }

        if opensNotesInEditor, hasEditorAndReadingView(vm, note: note), !vm.needsProtectedSession {
            let opens = opensInEditor(vm)
            Button {
                dismissNoteOverflow()
                setOpensInEditor(!opens, note: note)
            } label: {
                HStack {
                    noteOverflowLabel(OpenInEditor.alwaysOpenTitle, systemImage: "square.and.pencil")
                    if opens {
                        Image(systemName: "checkmark").foregroundStyle(.secondary).padding(.trailing, 20)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(opens ? .isSelected : [])
        }

        // Shown offline too: the sheet lists the attributes read-only until there's a connection.
        if !vm.needsProtectedSession {
            Button {
                dismissNoteOverflowThen {
                    attributesSheet = .attributes
                }
            } label: {
                noteOverflowLabel(
                    String(localized: "Attributes…", comment: "Note overflow menu: open the Attributes sheet"),
                    systemImage: "tag"
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isEditing)
        }

        Divider().padding(.leading, 20)

        Button {
            recordToolbarQuickAction(.noteDetails)
            dismissNoteOverflow()
            toggleNoteDetails(vm)
        } label: {
            noteOverflowLabel(
                noteDetailsShown(vm)
                    ? String(localized: "Hide Details", comment: "Note overflow toggle details")
                    : String(localized: "Note Details", comment: "Note overflow toggle details"),
                systemImage: noteDetailsShown(vm) ? "info.circle.fill" : "info.circle"
            )
        }
        .buttonStyle(.plain)

        Divider().padding(.leading, 20)

        if let kind = vm.scriptRunKind {
            Button {
                recordToolbarQuickAction(.run)
                runScriptAfterOverflowCloses(vm)
            } label: {
                noteOverflowLabel(
                    kind.needsServer && !vm.isOnline
                        ? String(localized: "\(ScriptRunKind.runTitle(for: note)) (needs your server)", comment: "Note overflow: run a Trilium script while offline; the placeholder is the Run button's title")
                        : ScriptRunKind.runTitle(for: note),
                    systemImage: "play"
                )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 20)
        }

        // iPad keeps this in the inspector.
        if !usesNoteInspector, !vm.isEditing, note.type == .text || note.type == .markdown, findControl.hasHeadings {
            Button {
                dismissNoteOverflowThen { showTableOfContents = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Table of Contents", comment: "Note headings list"),
                    systemImage: "list.bullet.indent"
                )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 20)
        }

        // A note map is the map already.
        if !vm.isEditing, !vm.needsProtectedSession, note.type != .noteMap, !note.noteId.isOfflineLocalNoteId {
            Button {
                dismissNoteOverflowThen { attributesSheet = .map }
            } label: {
                noteOverflowLabel(
                    String(localized: "Note Map", comment: "Note menu item and screen title: a picture of the notes around a note"),
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
            }
            .buttonStyle(.plain)
        }

        if showsImportExport, !vm.isEditing, !vm.needsProtectedSession,
           !NoteExportFormat.formats(for: note, serverInfo: appState.serverAppInfo).isEmpty {
            Button {
                dismissNoteOverflowThen { attributesSheet = .export }
            } label: {
                noteOverflowLabel(NoteExportFormat.menuTitle, systemImage: NoteExportFormat.menuSystemImage)
            }
            .buttonStyle(.plain)
        }

        // The Export sheet has Excel too, but it can be off; this one also saves the open sheet first.
        if note.type == .spreadsheet, vm.isEditing || !showsImportExport, TriliumServerCompatibility.supportsSpreadsheetXlsxExport(appState.serverAppInfo) {
            Button {
                dismissNoteOverflowThen { exportSpreadsheetToXlsx(vm: vm) }
            } label: {
                noteOverflowLabel(
                    vm.isOnline
                        ? String(localized: "Export to Excel (.xlsx)", comment: "Note overflow: spreadsheet export, as in Trilium")
                        : String(localized: "Export to Excel needs a connection", comment: "Note overflow: spreadsheet export offline"),
                    systemImage: "tablecells"
                )
            }
            .buttonStyle(.plain)
            .disabled(!vm.isOnline || isExportingSpreadsheetXlsx || vm.needsProtectedSession || vm.isSaving)
        }

        if note.isProtected || vm.needsProtectedSession {
            noteOverflowLabel(
                String(localized: "Share locally unavailable (protected note)", comment: "Local share disabled"),
                systemImage: "lock.fill"
            )
            .foregroundStyle(.secondary)
            .disabled(true)
        } else {
            Button {
                dismissNoteOverflowThen { showShareLocally = true }
            } label: {
                noteOverflowLabel(
                    String(localized: "Share locally", comment: "Note overflow: nearby device transfer"),
                    systemImage: "square.and.arrow.up"
                )
            }
            .buttonStyle(.plain)
        }

        if CrossInstanceCopyAvailability.shouldShowMenuItem(noteId: note.noteId) {
            if note.isProtected || vm.needsProtectedSession {
                noteOverflowLabel(
                    String(localized: "Copy to Instance unavailable (protected note)", comment: "Copy to instance disabled"),
                    systemImage: "lock.fill"
                )
                .foregroundStyle(.secondary)
                .disabled(true)
            } else {
                Button {
                    dismissNoteOverflowThen { showCopyToInstance = true }
                } label: {
                    noteOverflowLabel(
                        String(localized: "Copy to Instance…", comment: "Note overflow: copy to another signed-in instance"),
                        systemImage: "square.on.square"
                    )
                }
                .buttonStyle(.plain)
            }
        }

        if note.isProtected || vm.needsProtectedSession {
            noteOverflowLabel(
                String(localized: "Sharing unavailable (protected note)", comment: "Share menu disabled"),
                systemImage: "lock.fill"
            )
            .foregroundStyle(.secondary)
            .disabled(true)
        } else if vm.client == nil {
            noteOverflowLabel(
                String(localized: "Sharing requires connection", comment: "Share menu offline"),
                systemImage: "wifi.slash"
            )
            .foregroundStyle(.secondary)
            .disabled(true)
        } else {
            Button {
                Task { await vm.setNoteSharing(enabled: !vm.isSharedPublicly) }
            } label: {
                Label {
                    if vm.isSharedPublicly {
                        Text(String(localized: "Sharing ✓", comment: "Note overflow: public link when enabled"))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "Share", comment: "Note overflow: public link when disabled"))
                    }
                } icon: {
                    Image(systemName: "scale.3d")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, Self.noteOverflowRowVerticalPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.isUpdatingShare)
            .accessibilityAddTraits(vm.isSharedPublicly ? .isSelected : [])

            if vm.isSharedPublicly {
                Button {
                    if let u = vm.shareURLForCurrentNote() {
                        UIPasteboard.general.string = u.absoluteString
                    }
                } label: {
                    noteOverflowLabel(
                        String(localized: "Copy share link", comment: "Copy public Trilium URL"),
                        systemImage: "doc.on.doc"
                    )
                    .padding(.leading, NoteDetailView.sharingSubmenuTitleLeadingInset)
                }
                .buttonStyle(.plain)
                .disabled(vm.shareURLForCurrentNote() == nil)

                Button {
                    if let u = vm.shareURLForCurrentNote() {
                        dismissNoteOverflowThen { scheduleNoteDetailShareURLSheet(url: u) }
                    }
                } label: {
                    noteOverflowLabel(
                        String(localized: "Share link…", comment: "System share sheet for URL"),
                        systemImage: "square.and.arrow.up"
                    )
                    .padding(.leading, NoteDetailView.sharingSubmenuTitleLeadingInset)
                }
                .buttonStyle(.plain)
                .disabled(vm.shareURLForCurrentNote() == nil)
            }
        }

        if let link = TriliumAppLink.link(toNote: note.noteId) {
            Button {
                UIPasteboard.general.string = link
                dismissNoteOverflow()
            } label: {
                noteOverflowLabel(TriliumAppLink.copyTitle, systemImage: "link")
            }
            .buttonStyle(.plain)
        }

        if appState.activeProfile != nil {
            Button {
                recordToolbarQuickAction(.favorite)
                dismissNoteOverflow()
                toggleFavorite(note: note, isFavorite: favoriteNoteIds.contains(note.noteId))
            } label: {
                if favoriteNoteIds.contains(note.noteId) {
                    noteOverflowLabel(String(localized: "Remove from Favorites", comment: "Note overflow"), systemImage: "star.slash")
                } else {
                    noteOverflowLabel(String(localized: "Add to Favorites", comment: "Note overflow"), systemImage: "star")
                }
            }
            .buttonStyle(.plain)
        }

        if !vm.isEditing && note.type.supportsReadOnlyOnPageFind {
            Button {
                recordToolbarQuickAction(.findOnPage)
                dismissNoteOverflow()
                if findControl.isPresented {
                    findControl.close()
                } else {
                    findControl.isPresented = true
                }
            } label: {
                noteOverflowLabel(
                    findControl.isPresented
                        ? String(localized: "Hide Find Bar", comment: "Close in-page search")
                        : String(localized: "Find on Page", comment: "Open in-page search for read-only note"),
                    systemImage: "magnifyingglass"
                )
            }
            .buttonStyle(.plain)
        }

        Divider().padding(.leading, 20)

        Button(role: .destructive) {
            dismissNoteOverflowThen {
                ProtectedDeleteGuard.requestDelete(
                    noteIds: [vm.noteId],
                    appState: appState,
                    request: $protectedDeleteRequest
                ) {
                    eraseNotesOnDelete = false
                    vm.showDeleteConfirm = true
                }
            }
        } label: {
            // The plain style leaves the destructive role's red out.
            noteOverflowLabel(String(localized: "Delete Note", comment: "Note overflow"), systemImage: "trash")
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
    }

    /// Chat with AI is offered on text and code notes (Markdown included) while Trilium's AI is on, as the
    /// note tools can read and edit those.
    private func showsNoteAIChat(_ vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        [.text, .code, .markdown].contains(note.type) && !note.isHandwriting
            && appState.showsAIEntryPoints && !vm.needsProtectedSession
    }

    /// Row height of the note ⋯ menu; with every item showing, the iPhone sheet still leaves the top of the screen clear.
    private static let noteOverflowRowVerticalPadding: CGFloat = 10

    private func noteOverflowLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, Self.noteOverflowRowVerticalPadding)
            .contentShape(Rectangle())
    }

    private func dismissNoteOverflow() {
        showNoteOverflowMenu = false
    }

    /// Duplicate (⋯ menu and the toolbar's repeat button): a note with sub-notes asks first in a centered dialog
    /// (Include Sub-notes, off by default); otherwise it's duplicated at once. The copy opens once made.
    private func requestDuplicate(vm: NoteDetailViewModel, note: NoteItem) {
        let perform: @MainActor (Bool) -> Void = { withChildren in
            Task {
                if let dup = await vm.duplicateNote(withChildren: withChildren) {
                    openLinkedNote(dup.noteId)
                }
            }
        }
        guard DuplicateNoteRequest.asksAboutSubNotes(note, serverAppInfo: appState.serverAppInfo) else {
            perform(true)
            return
        }
        DuplicateNoteRequest.present {
            duplicateNoteRequest = DuplicateNoteRequest(noteTitle: uiTitle(for: note), perform: perform)
        }
    }

    private func dismissNoteOverflowThen(_ work: @escaping () -> Void) {
        showNoteOverflowMenu = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            work()
        }
    }

    /// Runs the note's script and opens the run sheet.
    private func runScript(_ vm: NoteDetailViewModel) {
        vm.runScript { noteId in openLinkedNote(noteId) }
    }

    /// Run from the ⋯ menu: the run sheet waits until the menu has fully gone (a sheet on iPhone, a popover on iPad),
    /// up to 1.5 s. Presenting while it's still closing can fail silently (see the Delete alert's presenter).
    private func runScriptAfterOverflowCloses(_ vm: NoteDetailViewModel) {
        let menu = NavigationControllerFinder.topViewController()
        let menuIsPresented = menu?.presentingViewController != nil
        showNoteOverflowMenu = false
        Task { @MainActor in
            if menuIsPresented, let menu {
                var waited = 0
                while waited < 30, menu.presentingViewController != nil || menu.isBeingDismissed {
                    try? await Task.sleep(for: .milliseconds(50))
                    waited += 1
                }
            }
            runScript(vm)
        }
    }

    private func recordToolbarQuickAction(_ action: NoteDetailToolbarQuickAction) {
        lastToolbarQuickActionRaw = action.rawValue
    }

    private func toolbarQuickActionCandidates(preferred: NoteDetailToolbarQuickAction) -> [NoteDetailToolbarQuickAction] {
        [preferred] + NoteDetailToolbarQuickAction.allCases.filter { $0 != preferred }
    }

    private func firstAvailableToolbarQuickAction(vm: NoteDetailViewModel, note: NoteItem) -> NoteDetailToolbarQuickAction? {
        // Legacy "edit" / "rename" raw values no longer match a case → falls back to .noteDetails.
        let preferred = NoteDetailToolbarQuickAction(rawValue: lastToolbarQuickActionRaw) ?? .noteDetails
        let candidates: [NoteDetailToolbarQuickAction]
        if editorIsNoteScreen(vm) {
            candidates = [.readingView]
        } else if vm.isEditing {
            // Same slot as “New Child” in the menu: prefer cancel while editing.
            candidates = [.cancelEditing] + toolbarQuickActionCandidates(preferred: preferred).filter { $0 != .cancelEditing }
        } else {
            candidates = toolbarQuickActionCandidates(preferred: preferred)
        }
        for action in candidates where isToolbarQuickActionAvailable(action, vm: vm, note: note) {
            return action
        }
        return nil
    }

    private func isToolbarQuickActionAvailable(_ action: NoteDetailToolbarQuickAction, vm: NoteDetailViewModel, note: NoteItem) -> Bool {
        switch action {
        case .cancelEditing: return vm.isEditing
        case .readingView: return editorIsNoteScreen(vm)
        case .newChild: return !vm.isEditing
        case .noteDetails: return true
        case .duplicate: return !note.isProtected || appState.protectedSessionActive
        case .findOnPage: return !vm.isEditing && note.type.supportsReadOnlyOnPageFind
        case .favorite: return appState.activeProfile != nil
        case .run: return vm.scriptRunKind != nil
        }
    }

    private func isToolbarQuickActionDisabled(_ action: NoteDetailToolbarQuickAction, vm: NoteDetailViewModel) -> Bool {
        switch action {
        case .duplicate: return vm.isSaving
        case .readingView: return isLeavingEditor || leaveEditorAfterMediaUpload != nil
        default: return false
        }
    }

    private func performToolbarQuickAction(_ action: NoteDetailToolbarQuickAction, vm: NoteDetailViewModel, note: NoteItem) {
        switch action {
        case .cancelEditing:
            cancelNoteEditing(vm: vm, note: note)
        case .readingView:
            leaveEditor(vm: vm, to: .readingView)
        case .newChild:
            vm.showCreateChild = true
        case .noteDetails:
            toggleNoteDetails(vm)
        case .duplicate:
            requestDuplicate(vm: vm, note: note)
        case .findOnPage:
            if findControl.isPresented {
                findControl.close()
            } else {
                findControl.isPresented = true
            }
        case .favorite:
            toggleFavorite(note: note, isFavorite: favoriteNoteIds.contains(note.noteId))
        case .run:
            runScript(vm)
        }
    }

    @ViewBuilder
    private func toolbarQuickActionLabel(_ action: NoteDetailToolbarQuickAction, vm: NoteDetailViewModel, note: NoteItem) -> some View {
        switch action {
        case .cancelEditing:
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
        case .readingView:
            Image(systemName: OpenInEditor.readingViewSystemImage)
        case .newChild:
            Image(systemName: "plus")
        case .noteDetails:
            Image(systemName: noteDetailsShown(vm) ? "info.circle.fill" : "info.circle")
        case .duplicate:
            Image(systemName: "doc.on.doc")
        case .findOnPage:
            Image(systemName: findControl.isPresented ? "magnifyingglass.circle.fill" : "magnifyingglass")
        case .favorite:
            Image(systemName: favoriteNoteIds.contains(note.noteId) ? "star.slash" : "star")
        case .run:
            Image(systemName: "play")
        }
    }

    private func toolbarQuickActionAccessibilityLabel(_ action: NoteDetailToolbarQuickAction, vm: NoteDetailViewModel, note: NoteItem) -> String {
        switch action {
        case .cancelEditing:
            return String(localized: "Cancel editing", comment: "Toolbar quick action while editing note")
        case .readingView:
            return OpenInEditor.readingViewTitle
        case .newChild:
            return String(localized: "New child note", comment: "Toolbar repeat last action")
        case .noteDetails:
            return noteDetailsShown(vm)
                ? String(localized: "Hide note details", comment: "Toolbar repeat last action")
                : String(localized: "Show note details", comment: "Toolbar repeat last action")
        case .duplicate:
            return String(localized: "Duplicate note", comment: "Toolbar repeat last action")
        case .findOnPage:
            return findControl.isPresented
                ? String(localized: "Hide find bar", comment: "Toolbar repeat last action")
                : String(localized: "Find on page", comment: "Toolbar repeat last action")
        case .favorite:
            return favoriteNoteIds.contains(note.noteId)
                ? String(localized: "Remove from favorites", comment: "Toolbar repeat last action")
                : String(localized: "Add to favorites", comment: "Toolbar repeat last action")
        case .run:
            return ScriptRunKind.runTitle(for: note)
        }
    }

    private func loadFavoriteNoteIds() {
        guard let profileId = appState.activeProfile?.id else {
            favoriteNoteIds = []
            return
        }
        do {
            let favs = try PersistenceManager.shared.fetchFavorites(serverProfileId: profileId)
            favoriteNoteIds = Set(favs.map(\.noteId))
        } catch {
            Log.persistence.error("Failed to load favorite IDs: \(error.localizedDescription)")
        }
    }

    private func scheduleNoteDetailShareURLSheet(url: URL) {
        TrinoteDeferredSystemShareSheet.schedulePresentation {
            noteDetailShareURLSheetItem = NoteDetailShareURLSheetItem(url: url)
        }
    }

    private func toggleFavorite(note: NoteItem, isFavorite: Bool) {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            if isFavorite {
                try PersistenceManager.shared.removeFavorite(noteId: note.noteId, serverProfileId: profileId)
            } else {
                try PersistenceManager.shared.addFavorite(
                    noteId: note.noteId,
                    title: note.title,
                    noteType: note.type.rawValue,
                    serverProfileId: profileId
                )
            }
            loadFavoriteNoteIds()
        } catch {
            Log.persistence.error("Failed to toggle favorite: \(error.localizedDescription)")
        }
    }
}

// MARK: - Create Child Sheet

/// Note types offered when creating a child note: the types, then a Collection submenu with the views a collection
/// can show (as desktop's chooser). Spreadsheet / Kanban / Presentation / Dashboard are gated by server version.
struct NewNoteTypePicker: View {
    @Binding var selection: NewNoteKind
    var supportsSpreadsheet: Bool
    var supportsKanban: Bool = true
    var supportsPresentation: Bool = true
    /// Trilium 0.105+ with its AI switch on.
    var supportsAIChat: Bool = false
    /// Trilium 0.106+: the Dashboard collection view.
    var supportsDashboard: Bool = false
    /// Trilium 0.109+: the Task List collection view.
    var supportsTasks: Bool = false
    /// Trilium 0.108+: handwriting notes.
    var supportsHandwriting: Bool = false
    /// When `false`, the picker stays on Text and cannot be changed (share-import flow).
    var isEnabled: Bool = true

    var body: some View {
        LabeledContent(String(localized: "Type", comment: "New note type")) {
            Menu {
                Picker(String(localized: "Type", comment: "New note type"), selection: $selection) {
                    typeRow(.text)
                    typeRow(.code)
                    typeRow(.markdown)
                    typeRow(.canvas)
                    if supportsHandwriting {
                        typeRow(.handwriting)
                    }
                    typeRow(.mermaid)
                    typeRow(.mindMap)
                    typeRow(.noteMap)
                    if supportsSpreadsheet {
                        typeRow(.spreadsheet)
                    }
                    typeRow(.geoMap)
                    typeRow(.calendar)
                    if supportsKanban {
                        typeRow(.kanban)
                    }
                    if supportsPresentation {
                        typeRow(.presentation)
                    }
                    if supportsAIChat {
                        typeRow(.llmChat)
                    }
                }
                .pickerStyle(.inline)
                Menu {
                    Picker(String(localized: "Collection", comment: "Note type"), selection: $selection) {
                        ForEach(NewNoteKind.collectionViews(supportsDashboard: supportsDashboard, supportsTasks: supportsTasks)) { view in
                            Text(view.title).tag(NewNoteKind.collection(view))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(String(localized: "Collection", comment: "Note type"))
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selection.title)
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .menuOrder(.fixed)
        }
        .disabled(!isEnabled)
        .onChange(of: supportsSpreadsheet) { _, supported in
            if !supported, selection == .type(.spreadsheet) {
                selection = .text
            }
        }
        .onChange(of: supportsKanban) { _, supported in
            if !supported, selection == .type(.kanban) {
                selection = .text
            }
        }
        .onChange(of: supportsPresentation) { _, supported in
            if !supported, selection == .type(.presentation) {
                selection = .text
            }
        }
        .onChange(of: supportsAIChat) { _, supported in
            if !supported, selection == .type(.llmChat) {
                selection = .text
            }
        }
        .onChange(of: supportsDashboard) { _, supported in
            if !supported, selection == .collection(.dashboard) {
                selection = .text
            }
        }
        .onChange(of: supportsTasks) { _, supported in
            if !supported, selection == .collection(.tasks) {
                selection = .text
            }
        }
        .onChange(of: supportsHandwriting) { _, supported in
            if !supported, selection == .type(.handwriting) {
                selection = .text
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                selection = .text
            }
        }
    }

    private func typeRow(_ type: NoteType) -> some View {
        Text(NewNoteKind.title(of: type)).tag(NewNoteKind.type(type))
    }
}

struct CreateChildNoteSheet: View {
    @Bindable var viewModel: NoteDetailViewModel
    var onNoteCreated: ((String, String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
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
                TextField(
                    String(localized: "Note Title (leave blank for default)", comment: "New child sheet"),
                    text: $viewModel.newNoteTitle
                )
                    .textInputAutocapitalization(.sentences)

                if templateChoice.template == nil {
                    NewNoteTypePicker(
                        selection: $viewModel.newNoteKind,
                        supportsSpreadsheet: supportsSpreadsheetNoteType,
                        supportsKanban: supportsKanbanNoteType,
                        supportsPresentation: supportsPresentationNoteType,
                        supportsAIChat: appState.showsAIEntryPoints,
                        supportsDashboard: TriliumServerCompatibility.supportsDashboardView(appState.serverAppInfo),
                        supportsTasks: TriliumServerCompatibility.usesV0109(appState.serverAppInfo),
                        supportsHandwriting: TriliumServerCompatibility.supportsHandwriting(appState.serverAppInfo)
                    )
                    if viewModel.newNoteKind == .type(.code) {
                        NewNoteCodeLanguageRow()
                    }
                }

                NewNoteTemplateSection(choice: $templateChoice)
            }
            .navigationTitle(String(localized: "New Note", comment: "New child sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "New child sheet")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Create", comment: "New child sheet")) {
                        Task { await createAndDismiss() }
                    }
                    .disabled(viewModel.isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func createAndDismiss() async {
        let title = NoteCreationTitle.resolved(from: viewModel.newNoteTitle)
        let noteId: String?
        if let template = templateChoice.template {
            noteId = await viewModel.createChildNote(
                fromTemplate: template,
                parentNoteId: templateChoice.parentNoteId(defaultParentNoteId: viewModel.noteId)
            )
            let clones = templateChoice.cloneParentNoteIds
            if let noteId, !clones.isEmpty {
                Task { await NoteTemplates.cloneNewNote(noteId, into: clones, appState: appState) }
            }
        } else {
            noteId = await viewModel.createChildNote()
        }
        if let noteId {
            dismiss()
            onNoteCreated?(noteId, title)
        }
    }
}

private struct NoteOverflowSheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Sizes the ⋯ actions sheet to its full content so rows are not clipped behind a short system menu.
private struct NoteOverflowSheetSizingModifier: ViewModifier {
    @State private var contentHeight: CGFloat = 740

    /// At most this share of the window, so the sheet never reaches up to the status bar; a longer menu scrolls.
    private static let maxWindowFraction: CGFloat = 0.88

    func body(content: Content) -> some View {
        let maxHeight = AppDelegate.foregroundWindowFrameInScreen.height * Self.maxWindowFraction
        let detentHeight = min(max(contentHeight, 280), maxHeight)
        ScrollView {
            content
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: NoteOverflowSheetHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(NoteOverflowSheetHeightKey.self) { measured in
            guard measured > 100 else { return }
            let padded = measured + 20
            if abs(contentHeight - padded) > 1 {
                contentHeight = padded
            }
        }
        .presentationDetents([.height(detentHeight)])
        .presentationDragIndicator(.visible)
    }
}

/// Files dropped on a note in the iPad layout become attachments, through the usual name prompt. Notes dragged
/// from the tree, and text or links from other apps, aren't files and are left alone.
private struct NoteFileDropDelegate: DropDelegate {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    /// Data, MIME type, file name.
    let onFile: @MainActor @Sendable (Data, String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard isEnabled,
              !info.hasItemsConforming(to: [TreeNoteDrag.type]),
              let provider = info.itemProviders(for: [.data]).first
        else { return false }
        return provider.suggestedName != nil || !info.hasItemsConforming(to: [.text, .url])
    }

    func dropEntered(info: DropInfo) {
        withAnimation(.easeOut(duration: 0.15)) { isTargeted = true }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        withAnimation(.easeOut(duration: 0.15)) { isTargeted = false }
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let provider = info.itemProviders(for: [.data]).first else { return false }
        let typeIdentifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true }
            ?? UTType.data.identifier
        let onFile = onFile
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
            // The file is only there during this callback.
            guard let url, let data = try? Data(contentsOf: url) else { return }
            let type = UTType(typeIdentifier)
            let filename = url.pathExtension.isEmpty
                ? url.lastPathComponent + (type?.preferredFilenameExtension.map { ".\($0)" } ?? "")
                : url.lastPathComponent
            let mime = type?.preferredMIMEType
                ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            Task { @MainActor in onFile(data, mime, filename) }
        }
        return true
    }
}

/// The ⋯ actions as a popover: a fixed width, scrolling when the list is taller than the window allows.
private struct NoteOverflowPopoverSizingModifier: ViewModifier {
    @State private var contentHeight: CGFloat = 600
    private static let width: CGFloat = 320

    func body(content: Content) -> some View {
        let maxHeight = AppDelegate.foregroundWindowFrameInScreen.height * 0.8
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: NoteOverflowSheetHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .onPreferenceChange(NoteOverflowSheetHeightKey.self) { measured in
            guard measured > 100, abs(contentHeight - measured) > 1 else { return }
            contentHeight = measured
        }
        .frame(width: Self.width, height: min(contentHeight, maxHeight))
    }
}

// Make String Identifiable for navigationDestination
extension String: @retroactive Identifiable {
    public var id: String { self }
}

private extension View {
    /// `.inspector` only where the note panel can be shown; see the call site.
    @ViewBuilder
    func notePanelInspector<Panel: View>(
        enabled: Bool,
        isPresented: Binding<Bool>,
        @ViewBuilder content: () -> Panel
    ) -> some View {
        if enabled {
            inspector(isPresented: isPresented, content: content)
        } else {
            self
        }
    }

    /// Cancel Editing after an autosave: confirms before putting back the note from before editing.
    func cancelEditingConfirmation(isPresented: Binding<Bool>, onDiscard: @escaping () -> Void) -> some View {
        alert(
            String(localized: "Discard Changes?", comment: "Alert title: Cancel Editing after Autosave already saved some edits"),
            isPresented: isPresented
        ) {
            Button(
                String(localized: "Discard Changes", comment: "Alert button: put back the note from before editing"),
                role: .destructive,
                action: onDiscard
            )
            Button(String(localized: "Keep Editing", comment: "Alert button: stay in the note editor"), role: .cancel) {}
        } message: {
            Text(String(
                localized: "Autosave has already saved some of your edits. Discarding puts the note back the way it was when you started editing.",
                comment: "Alert message: Cancel Editing after Autosave already saved some edits"
            ))
        }
    }
}

/// Read-only scroll position bookkeeping for `NoteDetailView`, kept out of SwiftUI state (see `scrollTracking`).
@MainActor
final class ReadOnlyScrollTracking {
    /// Scroll fraction (0–1) of the read-only ScrollView, used to restore position in the editor.
    var fraction: CGFloat
    /// The same position in points, with the scroll view width it was read at.
    var offset: ReadScrollOffset?
    /// Last `contentOffset.y` seen, for the floating Edit chip's scroll direction.
    var lastContentOffsetY: CGFloat = 0

    init(fraction: CGFloat = 0, offset: ReadScrollOffset? = nil) {
        self.fraction = fraction
        self.offset = offset
    }
}

/// Looks up a note's cached copy once per note, for the bar title while the note loads. A plain reference so the
/// lookup doesn't count as a view state change.
@MainActor
final class NoteBarTitlePlaceholder {
    private var noteId: String?
    private var note: NoteItem?

    func note(for noteId: String, serverProfileId: String?) -> NoteItem? {
        if noteId != self.noteId {
            self.noteId = noteId
            note = serverProfileId.flatMap { NoteDetailViewModel.cachedNoteItem(noteId: noteId, serverProfileId: $0) }
        }
        return note
    }
}

/// A restore's position in points and the fraction it was saved with (see `readOnlyScrollOffsetPendingRestore`).
struct PendingReadScrollOffset {
    var fraction: CGFloat
    var offset: ReadScrollOffset
}


/// Asks before a canvas becomes a handwriting note, and tells what a conversion left out (Trilium's
/// `convert_to_handwriting_warning` and `convert_to_handwriting_skipped`).
private struct HandwritingConversionAlerts: ViewModifier {
    @Binding var isConfirming: Bool
    @Binding var skipped: Int?
    var onConvert: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                String(localized: "Convert to a Handwriting Note?", comment: "Convert canvas to handwriting: confirmation title"),
                isPresented: $isConfirming
            ) {
                Button(String(localized: "Convert", comment: "Convert canvas to handwriting: confirm"), action: onConvert)
                Button(String(localized: "Cancel", comment: "Dismiss sheet"), role: .cancel) {}
            } message: {
                Text(String(
                    localized: "The freehand strokes, the text and the images of the canvas are kept, with their colors and sizes. Shapes, lines and arrows become pictures, which can be moved but no longer edited. Every other element is removed, and text and images lose their rotation.\n\nA revision of the note is saved first, so the canvas can be restored.",
                    comment: "Convert canvas to handwriting: what happens"
                ))
            }
            .alert(
                String(localized: "Converted to a Handwriting Note", comment: "Convert canvas to handwriting: done, with elements left out"),
                isPresented: Binding(get: { skipped != nil }, set: { if !$0 { skipped = nil } })
            ) {
                Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) {}
            } message: {
                Text(skipped == 1
                    ? String(
                        localized: "1 element that a handwriting note can't hold was left out. The revision saved before the conversion keeps the canvas as it was.",
                        comment: "Convert canvas to handwriting: one element was left out"
                    )
                    : String(
                        localized: "\(skipped ?? 0) elements that a handwriting note can't hold were left out. The revision saved before the conversion keeps the canvas as it was.",
                        comment: "Convert canvas to handwriting: how many elements were left out"
                    ))
            }
    }
}
