import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("appearanceMode") private var appearanceMode: String = AppearanceMode.device.rawValue
    @AppStorage("colorTheme") private var colorTheme: String = ColorTheme.default.rawValue
    @AppStorage(AppDelegate.lockPortraitOrientationKey) private var lockPortraitOrientation = false
    @AppStorage(LaunchCurtain.enabledKey) private var launchAnimationEnabled = true
    @AppStorage("useCustomTextColor") private var useCustomTextColor: Bool = false
    @AppStorage("customLightTextColor") private var customLightTextColor: String = "#1c1c1e"
    @AppStorage("customDarkTextColor") private var customDarkTextColor: String = "#aaaaaa"

    @AppStorage("useCustomTreeColors") private var useCustomTreeColors: Bool = false
    @AppStorage("useTriliumNoteColors") private var useTriliumNoteColors: Bool = true
    @AppStorage("treeLightTextColor") private var treeLightTextColor: String = "#1c1c1e"
    @AppStorage("treeDarkTextColor") private var treeDarkTextColor: String = "#e5e5e7"
    @AppStorage("treeLightBgColor") private var treeLightBgColor: String = "#ffffff"
    @AppStorage("treeDarkBgColor") private var treeDarkBgColor: String = "#1c1c1e"
    /// Approx. system blue at 12% over white (matches prior accent wash).
    @AppStorage("treeLightSelectedNoteColor") private var treeLightSelectedNoteColor: String = "#E0EFFF"
    /// Approx. system blue at 12% over `#1c1c1e` (matches prior accent wash).
    @AppStorage("treeDarkSelectedNoteColor") private var treeDarkSelectedNoteColor: String = "#192739"

    @AppStorage("noteEditorLongPressToEdit") private var noteEditorLongPressToEdit: Bool = false

    @AppStorage(NoteFloatingButtons.siblingArrowsKey) private var noteSiblingArrows = NoteFloatingButtons.siblingArrowsDefault

    @AppStorage(NoteFloatingButtons.siblingArrowsWrapKey) private var noteSiblingArrowsWrap = NoteFloatingButtons.siblingArrowsWrapDefault

    @AppStorage(NoteFloatingButtons.alwaysVisibleKey) private var noteFloatingButtonsAlwaysVisible = NoteFloatingButtons.alwaysVisibleDefault
    @AppStorage("noteCheckboxReorderEnabled") private var noteCheckboxReorderEnabled: Bool = true
    @AppStorage(DetectedDataSettings.enabledKey) private var detectedDataEnabled: Bool = DetectedDataSettings.enabledDefault
    @AppStorage(DetectedDataSettings.mapsAppKey) private var detectedDataMapsApp: String = DetectedDataSettings.MapsApp.apple.rawValue
    /// When true, Image–Code insert tools sit in a top bar below the nav header instead of the bottom formatting toolbar.
    @AppStorage("noteEditorInsertToolsAtTop") private var noteEditorInsertToolsAtTop: Bool = true
    @AppStorage(NoteEditorSaving.autosaveKey) private var noteEditorAutosave = false
    @AppStorage(OpenInEditor.enabledKey) private var opensNotesInEditor = OpenInEditor.enabledDefault
    @AppStorage(NoteEditorSaving.autosaveDelayKey) private var noteEditorAutosaveDelay = NoteEditorSaving.defaultAutosaveDelay
    @AppStorage(NoteEditorSaving.hideSaveButtonKey) private var noteEditorHideSaveButton = false
    @AppStorage(NoteEditorSaving.backButtonSavesKey) private var noteEditorBackButtonSaves = false
    @AppStorage("showNoteTabsBar") private var showNoteTabsBar: Bool = false
    @AppStorage(TreeView.showCollapseAllButtonKey) private var showCollapseAllButton = true
    @AppStorage(TreeView.showWorkspaceButtonKey) private var showWorkspaceButton = true
    @AppStorage(TreeView.showRowAddButtonKey) private var showRowAddButton = true
    @AppStorage(TreeDisplayDensity.storageKey) private var treeDisplayDensity: TreeDisplayDensity = .relaxed
    @AppStorage(NoteContentWidth.storageKey) private var noteMaxContentWidth: Int = 0
    /// The iPad split layout's own tab strip setting (see `NoteDetailView.showNoteTabsBar`).
    @AppStorage("showNoteTabsBarPad") private var showNoteTabsBarPad: Bool = true
    /// Set when Settings is opened from the iPad split layout.
    @Environment(\.noteWorkspace) private var noteWorkspace
    @AppStorage("highlightCurrentNoteInTree") private var highlightCurrentNoteInTree: Bool = true
    @AppStorage(SSOLoginPreferences.showSetupWarningKey) private var showSSOSetupWarning = true
    @AppStorage(SettingsTabPreferences.lastOpenedTabKey) private var lastOpenedTabRaw: String = SettingsTab.appearance.rawValue
    @State private var showClearCacheConfirm = false
    @State private var showClearAllInstancesCacheConfirm = false
    @State private var showResetColorsConfirm = false
    @State private var showResetTreeColorsConfirm = false
    @State private var appInfo: AppInfoResponse?
    @State private var isLoadingInfo = false
    @State private var cacheEntityCount = 0
    @State private var cacheSizeBytes: Int?
    @State private var syncStatuses: [SyncStatus] = []
    @State private var showSyncDetails = false
    @AppStorage("appPinEnabled") private var appPinEnabled = false
    @AppStorage("appBiometricEnabled") private var appBiometricEnabled = false
    @AppStorage(ProtectedSessionLockPolicy.storageKey) private var protectedSessionLockPolicyRaw = ProtectedSessionLockPolicy.default.rawValue
    @State private var showPinSetup = false
    @State private var deviceBiometryKind: BiometricKind = .none
    @State private var serverProfiles: [ServerProfile] = []
    @State private var showAddInstance = false
    @State private var profileIdPendingSignOut: String?
    @State private var cacheSizeBytesAllInstances: Int?
    @State private var activeProfileHasCloudflareAccess = false
    @State private var showCloudflareAccessSettings = false
    @State private var showFinishConnecting = false
    /// Require Unlock to Delete Protected Notes for the active server (issue #44); read from `ProtectedDeleteGuard`.
    @State private var requiresUnlockToDeleteProtected = false
    /// Turning that off while protected notes are locked: the password alert is up.
    @State private var showDeleteGuardUnlock = false
    @State private var deleteGuardPassword = ""
    @State private var deleteGuardUnlockError: String?
    /// The server whose Server Addresses sheet is open (issue #6).
    @State private var serverAddressesProfile: ServerProfile?
    /// The active server's offline-cache choices; saved as they change.
    @State private var offlineCacheSettings = OfflineCacheSettings()
    @State private var showRemoveMediaConfirm = false

    var body: some View {
        List {
            switch selectedTab {
            case .appearance:
                appearanceSection
                treeViewSection
                noteEditorSection
                OpenInEditorSettingsSection()
                ImportExportSettingsSection()
                detectedDataSection
            case .account:
                securitySection
                instancesSection
                ssoSection
                connectionSection
                AISettingsSection()
                NotificationSettingsSection()
                ShortcutsSettingsSection()
            case .data:
                offlineCacheSection
                cacheSection
                aboutSection
            }
            // At the end of every category, so it's found from whichever one is open.
            SupportSettingsSections()
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 0, for: .scrollContent)
        // Room under the last section's footer, so its text isn't cut off by the tab bar or home indicator.
        .contentMargins(.bottom, 32, for: .scrollContent)
        .navigationTitle(String(localized: "Settings", comment: "Settings screen title"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(
                String(localized: "Settings section", comment: "VoiceOver: Settings category picker"),
                selection: selectedTabBinding
            ) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.localizedTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .task { await loadDiagnostics() }
        .sheet(isPresented: $showPinSetup) {
            PinSetupSheet(isCurrentlyEnabled: appPinEnabled) {}
        }
        .sheet(isPresented: $showAddInstance) {
            AddInstanceView()
                .environment(appState)
        }
        .sheet(item: $serverAddressesProfile) { profile in
            ServerAddressesView(profile: profile)
                .environment(appState)
        }
        .sheet(isPresented: $showFinishConnecting) {
            FinishConnectingSheet(knownPassword: nil)
                .environment(appState)
        }
        .sheet(isPresented: $showCloudflareAccessSettings) {
            if let profile = appState.activeProfile {
                CloudflareAccessSettingsView(profile: profile)
                    .environment(appState)
            }
        }
        .onAppear {
            deviceBiometryKind = BiometricAuthenticator.availability().kind
            loadOfflineCacheSettings()
            reloadServerProfiles()
            Task { await refreshCloudflareAccessVisibility() }
            refreshServerProtectedSessionTimeoutIfShown()
        }
        .onChange(of: appState.activeProfile?.id) { _, _ in
            loadOfflineCacheSettings()
            reloadServerProfiles()
            Task {
                await loadDiagnostics()
                await refreshCloudflareAccessVisibility()
            }
            refreshServerProtectedSessionTimeoutIfShown()
        }
        .onChange(of: showAddInstance) { _, isPresented in
            if !isPresented { reloadServerProfiles() }
        }
        .onChange(of: showCloudflareAccessSettings) { _, isPresented in
            if !isPresented {
                Task { await refreshCloudflareAccessVisibility() }
            }
        }
        .onChange(of: appPinEnabled) { _, isOn in
            if !isOn { appBiometricEnabled = false }
        }
    }

    private var selectedTab: SettingsTab {
        SettingsTab(rawValue: lastOpenedTabRaw) ?? .appearance
    }

    private var selectedTabBinding: Binding<SettingsTab> {
        Binding(
            get: { selectedTab },
            set: { lastOpenedTabRaw = $0.rawValue }
        )
    }

    private var appearanceSection: some View {
        Section {
            Picker(String(localized: "Mode", comment: "Appearance mode picker"), selection: $appearanceMode) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.localizedTitle).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)

            Picker(String(localized: "Color Theme", comment: "Accent theme picker"), selection: $colorTheme) {
                ForEach(ColorTheme.allCases) { theme in
                    HStack {
                        Text(theme.localizedTitle)
                        Spacer()
                        HStack(spacing: 4) {
                            Circle().fill(theme.accentColor).frame(width: 12, height: 12)
                        }
                    }
                    .tag(theme.rawValue)
                }
            }

            Toggle(String(localized: "Custom Text Colors", comment: "Settings"), isOn: $useCustomTextColor)

            if useCustomTextColor {
                HStack {
                    Text(String(localized: "Light Mode Text", comment: "Settings color row"))
                    Spacer()
                    ColorPicker("", selection: lightTextColorBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Dark Mode Text", comment: "Settings color row"))
                    Spacer()
                    ColorPicker("", selection: darkTextColorBinding)
                        .labelsHidden()
                }
            }

            NavigationLink {
                CodeThemeSettingsView()
            } label: {
                Text(String(localized: "Code Theme", comment: "Settings: colours of code notes and code blocks"))
            }

            Button(String(localized: "Reset Colors to Default…", comment: "Settings button")) {
                showResetColorsConfirm = true
            }
            .foregroundStyle(.tint)

            if AppDelegate.isPad {
                Picker(
                    String(localized: "Maximum Content Width", comment: "Settings (iPad): cap note text width for readability"),
                    selection: $noteMaxContentWidth
                ) {
                    ForEach(NoteContentWidth.options, id: \.self) { width in
                        Text(NoteContentWidth.title(for: width)).tag(width)
                    }
                }
            }

            // iPad always follows the device (multitasking needs every orientation).
            if !AppDelegate.isPad {
                Toggle(
                    String(localized: "Lock Portrait Orientation", comment: "Settings: prevent landscape rotation"),
                    isOn: $lockPortraitOrientation
                )
                .onChange(of: lockPortraitOrientation) { _, _ in
                    AppDelegate.applyUserOrientationPreference()
                }
            }

            Toggle(
                String(localized: "Launch Animation", comment: "Settings toggle: play the animation when Trinote starts"),
                isOn: $launchAnimationEnabled
            )

            // The iPad split layout has a launcher rail instead of a tab bar.
            if noteWorkspace == nil {
                NavigationLink {
                    MainTabsSettingsView()
                } label: {
                    Text(String(localized: "Navigation Tabs", comment: "Settings: tab bar tabs screen title"))
                }
            }
        } header: {
            Text(String(localized: "Appearance", comment: "Settings section"))
        } footer: {
            Text(String(
                localized: "Launch Animation plays when Trinote starts. Turned off, or with Reduce Motion on, the app icon shows while Trinote starts.",
                comment: "Settings footer: Launch Animation"
            ))
        }
        .alert(String(localized: "Reset Colors to Default?", comment: "Settings alert title"), isPresented: $showResetColorsConfirm) {
            Button(String(localized: "Cancel", comment: "Alert dismiss"), role: .cancel) {}
            Button(String(localized: "Reset", comment: "Confirm reset colors")) {
                resetAllColorSettingsToDefaults()
            }
        } message: {
            Text(String(localized: "This restores the default accent theme, turns off custom app and tree colors, and resets every custom color to its default value.", comment: "Reset colors alert"))
        }
    }

    private var lightTextColorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: customLightTextColor) },
            set: { customLightTextColor = $0.hexString }
        )
    }

    private var darkTextColorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: customDarkTextColor) },
            set: { customDarkTextColor = $0.hexString }
        )
    }

    private var treeViewSection: some View {
        Section(String(localized: "Tree View", comment: "Settings section")) {
            LabeledContent(String(localized: "Display Density", comment: "Settings: how tightly the note tree's rows are packed")) {
                Picker(
                    String(localized: "Display Density", comment: "Settings: how tightly the note tree's rows are packed"),
                    selection: $treeDisplayDensity
                ) {
                    ForEach(TreeDisplayDensity.allCases) { density in
                        Text(density.label).tag(density)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            Toggle(
                String(localized: "Show tab bar", comment: "Settings: show open-note tab strip at bottom of tree"),
                isOn: noteWorkspace != nil ? $showNoteTabsBarPad : $showNoteTabsBar
            )

            Toggle(
                String(localized: "Show Collapse All Button", comment: "Settings: the button beside + on the Notes screen that closes every open branch"),
                isOn: $showCollapseAllButton
            )

            Toggle(
                String(localized: "Show Workspace Button", comment: "Settings: the workspace switcher beside Collapse All on the Notes screen, shown when the server has #workspace notes"),
                isOn: $showWorkspaceButton
            )

            Toggle(
                String(localized: "Show + on Note Rows", comment: "Settings: a button on each tree row that makes a child note, instead of the chevron"),
                isOn: $showRowAddButton
            )

            Toggle(
                String(localized: "Highlight current note", comment: "Settings: highlight the current note row in the tree"),
                isOn: $highlightCurrentNoteInTree
            )

            Toggle(String(localized: "Use Trilium Note Colors", comment: "Settings: per-note colors from server"), isOn: $useTriliumNoteColors)

            Toggle(String(localized: "Custom Tree Colors", comment: "Settings"), isOn: $useCustomTreeColors)

            if useCustomTreeColors {
                HStack {
                    Text(String(localized: "Light Text", comment: "Tree color row"))
                    Spacer()
                    ColorPicker("", selection: treeLightTextBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Dark Text", comment: "Tree color row"))
                    Spacer()
                    ColorPicker("", selection: treeDarkTextBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Light Background", comment: "Tree color row"))
                    Spacer()
                    ColorPicker("", selection: treeLightBgBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Dark Background", comment: "Tree color row"))
                    Spacer()
                    ColorPicker("", selection: treeDarkBgBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Light Selected Note", comment: "Tree color row: highlighted note background in light mode"))
                    Spacer()
                    ColorPicker("", selection: treeLightSelectedNoteBinding)
                        .labelsHidden()
                }

                HStack {
                    Text(String(localized: "Dark Selected Note", comment: "Tree color row: highlighted note background in dark mode"))
                    Spacer()
                    ColorPicker("", selection: treeDarkSelectedNoteBinding)
                        .labelsHidden()
                }

                Button(String(localized: "Reset Colors to Default", comment: "Settings: reset custom tree colors only")) {
                    showResetTreeColorsConfirm = true
                }
                .foregroundStyle(.tint)
            }
        }
        .alert(
            String(localized: "Reset Tree Colors to Default?", comment: "Settings alert title"),
            isPresented: $showResetTreeColorsConfirm
        ) {
            Button(String(localized: "Cancel", comment: "Alert dismiss"), role: .cancel) {}
            Button(String(localized: "Reset", comment: "Confirm reset tree colors")) {
                resetCustomTreeColorsToDefaults()
            }
        } message: {
            Text(
                String(
                    localized: "This restores the default text, background, and selected-note colors for the tree. Custom Tree Colors stays on.",
                    comment: "Settings alert: reset custom tree colors"
                )
            )
        }
    }

    private var treeLightTextBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeLightTextColor) },
            set: { treeLightTextColor = $0.hexString }
        )
    }

    private var treeDarkTextBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeDarkTextColor) },
            set: { treeDarkTextColor = $0.hexString }
        )
    }

    private var treeLightBgBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeLightBgColor) },
            set: { treeLightBgColor = $0.hexString }
        )
    }

    private var treeDarkBgBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeDarkBgColor) },
            set: { treeDarkBgColor = $0.hexString }
        )
    }

    private var treeLightSelectedNoteBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeLightSelectedNoteColor) },
            set: { treeLightSelectedNoteColor = $0.hexString }
        )
    }

    private var treeDarkSelectedNoteBinding: Binding<Color> {
        Binding(
            get: { Color(hex: treeDarkSelectedNoteColor) },
            set: { treeDarkSelectedNoteColor = $0.hexString }
        )
    }

    private var noteEditorSection: some View {
        Section {
            Toggle(
                String(localized: "Long-Press to Edit", comment: "Settings toggle: replace the floating edit button with a long-press gesture"),
                isOn: $noteEditorLongPressToEdit
            )
            Toggle(
                String(localized: "Previous/Next Note Buttons", comment: "Settings toggle: show ‹ and › floating buttons beside the edit button that open the previous or next note in the same folder"),
                isOn: $noteSiblingArrows
            )
            if noteSiblingArrows {
                Toggle(
                    String(localized: "Wrap Around", comment: "Settings toggle under Previous/Next Note Buttons: › on the last note of a folder opens the first, ‹ on the first opens the last"),
                    isOn: $noteSiblingArrowsWrap
                )
            }
            Toggle(
                String(localized: "Keep Floating Buttons Visible", comment: "Settings toggle: the note's floating edit, arrow and save buttons don't hide while scrolling or typing"),
                isOn: $noteFloatingButtonsAlwaysVisible
            )
            Toggle(
                String(localized: "Reorder List Items", comment: "Settings toggle: show drag handles to reorder bullet, numbered, and checkbox list items in read-only notes"),
                isOn: $noteCheckboxReorderEnabled
            )
            NavigationLink {
                TaskStatesSettingsView()
                    .environment(appState)
            } label: {
                Text(String(localized: "To-do Task States", comment: "Settings link to the to-do task states screen"))
            }
            Toggle(
                String(localized: "Split Editor Toolbar", comment: "Settings toggle: move insert tools to a top toolbar above the note"),
                isOn: $noteEditorInsertToolsAtTop
            )
            Toggle(
                String(localized: "Autosave", comment: "Settings toggle: save the note a few seconds after you stop typing, without leaving the editor"),
                isOn: $noteEditorAutosave
            )
            if noteEditorAutosave {
                Picker(
                    String(localized: "Autosave After", comment: "Settings picker: seconds without typing before the note autosaves"),
                    selection: noteEditorAutosaveDelayBinding
                ) {
                    ForEach(NoteEditorSaving.autosaveDelayOptions, id: \.self) { seconds in
                        Text(NoteEditorSaving.delayTitle(for: seconds)).tag(seconds)
                    }
                }
                Toggle(
                    String(localized: "Hide Save Button", comment: "Settings toggle: hide the editor's floating save button while Autosave is on"),
                    isOn: $noteEditorHideSaveButton
                )
            }
            Toggle(
                String(localized: "Back Button Saves", comment: "Settings toggle: tapping Back while editing saves the note"),
                isOn: noteEditorBackButtonSavesBinding
            )
            // Autosave always saves on Back, so the toggle shows on until Autosave is turned off.
            .disabled(noteEditorAutosave)
        } header: {
            Text(String(localized: "Note Editor", comment: "Settings section header"))
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text(String(
                    localized: "Long-Press to Edit hides the floating edit button. Press and hold the note for 1.5 seconds to start editing.",
                    comment: "Settings footer: Long-Press to Edit"
                ))
                Text(String(
                    localized: "Previous/Next Note Buttons puts ‹ and › beside the edit button to open the previous or next note in the same folder.",
                    comment: "Settings footer: Previous/Next Note Buttons"
                ))
                if noteSiblingArrows {
                    Text(String(
                        localized: "Wrap Around makes › on the last note open the first, and ‹ on the first open the last. When it's off, the arrow at either end is greyed out.",
                        comment: "Settings footer: Wrap Around (Previous/Next Note Buttons)"
                    ))
                }
                Text(String(
                    localized: "Keep Floating Buttons Visible stops the edit, arrow and save buttons from hiding while you scroll or type.",
                    comment: "Settings footer: Keep Floating Buttons Visible"
                ))
                Text(String(
                    localized: "Reorder List Items shows drag handles on bullet, numbered, and checkbox list rows so you can reorder them without opening the editor.",
                    comment: "Settings footer: Reorder List Items"
                ))
                Text(String(
                    localized: "Split Editor Toolbar moves insert tools (image, table, code, and similar) to a bar under the header—the same as the rightmost button on the formatting toolbar.",
                    comment: "Settings footer: Split Editor Toolbar"
                ))
                Text(String(
                    localized: "Autosave saves your changes a few seconds after you stop typing, and when you leave the note, without closing the editor.",
                    comment: "Settings footer: Autosave"
                ))
                if opensNotesInEditor, !noteEditorAutosave {
                    Text(String(
                        localized: "Open Notes in the Editor is on: notes that open in the editor are saved when you leave them, even while Autosave is off.",
                        comment: "Settings footer: Autosave, while Open Notes in the Editor is on"
                    ))
                }
                if noteEditorAutosave {
                    Text(String(
                        localized: "Hide Save Button removes the floating save button. To close the editor, use Save in the ⋯ menu or tap Back.",
                        comment: "Settings footer: Hide Save Button"
                    ))
                }
                Text(String(
                    localized: "Back Button Saves saves the note when you tap Back while editing, instead of keeping a draft. On iPad it also saves when you open another note from the sidebar. Autosave always does this.",
                    comment: "Settings footer: Back Button Saves"
                ))
            }
        }
    }

    private var detectedDataSection: some View {
        Section {
            Toggle(
                String(localized: "Phone Numbers, Addresses & Tracking", comment: "Settings toggle: underline phone numbers, street addresses and parcel tracking numbers in notes and make them tappable"),
                isOn: $detectedDataEnabled
            )
            if detectedDataEnabled {
                Picker(
                    String(localized: "Open Addresses In", comment: "Settings picker: which maps app a tapped address in a note opens"),
                    selection: detectedDataMapsAppBinding
                ) {
                    ForEach(DetectedDataSettings.MapsApp.allCases) { app in
                        Text(app.title).tag(app)
                    }
                }
            }
        } header: {
            Text(String(localized: "Detected Details", comment: "Settings section header: phone numbers, addresses and tracking numbers found in notes"))
        } footer: {
            Text(String(
                localized: "Underlines phone numbers, addresses and package tracking numbers when reading a note. Tap a phone number to call it, an address to open it in Maps, or a tracking number to open the carrier's tracking page.",
                comment: "Settings footer: Phone Numbers, Addresses & Tracking"
            ))
        }
    }

    /// Shows Apple Maps for a stored value that isn't one of the options.
    private var detectedDataMapsAppBinding: Binding<DetectedDataSettings.MapsApp> {
        Binding(
            get: { DetectedDataSettings.MapsApp(rawValue: detectedDataMapsApp) ?? .apple },
            set: { detectedDataMapsApp = $0.rawValue }
        )
    }

    /// Shows the default for a stored delay that isn't one of the options.
    private var noteEditorAutosaveDelayBinding: Binding<Int> {
        Binding(
            get: { NoteEditorSaving.autosaveDelay(forStored: noteEditorAutosaveDelay) },
            set: { noteEditorAutosaveDelay = $0 }
        )
    }

    /// Reads as on while Autosave is on; writes only the user's own choice.
    private var noteEditorBackButtonSavesBinding: Binding<Bool> {
        Binding(
            get: { NoteEditorSaving.savesWhenLeaving(autosave: noteEditorAutosave, backButtonSaves: noteEditorBackButtonSaves) },
            set: { noteEditorBackButtonSaves = $0 }
        )
    }

    private var securitySection: some View {
        Section {
            Button {
                showPinSetup = true
            } label: {
                HStack {
                    Text(String(localized: "App PIN", comment: "Settings: app PIN lock"))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(appPinEnabled
                         ? String(localized: "On", comment: "PIN status")
                         : String(localized: "Off", comment: "PIN status"))
                        .foregroundStyle(.secondary)
                }
            }

            if deviceBiometryKind != .none {
                Toggle(deviceBiometryKind.localizedUnlockToggleTitle, isOn: biometricUnlockBinding)
                    .disabled(!appPinEnabled)
            }

            Toggle(
                String(
                    localized: "Lock Protected Notes on Exit",
                    comment: "Settings toggle: on, protected notes lock as soon as Trinote goes to the background; off, they stay unlocked until the Trilium server's protected session timeout passes"
                ),
                isOn: locksProtectedNotesOnExitBinding
            )

            if appState.activeProfile != nil {
                Toggle(
                    String(
                        localized: "Require Unlock to Delete Protected Notes",
                        comment: "Settings toggle: deleting a protected note while protected notes are locked asks for the document password"
                    ),
                    isOn: requiresUnlockToDeleteProtectedBinding
                )
            }
        } header: {
            Text(String(localized: "Security", comment: "Settings section"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if deviceBiometryKind != .none, !appPinEnabled {
                    Text(
                        String(
                            format: String(
                                localized: "Enable App PIN to use %@.",
                                comment: "Settings footer: %@ is Face ID, Touch ID, or Optic ID"
                            ),
                            locale: .current,
                            deviceBiometryKind.localizedShortName
                        )
                    )
                }
                Text(protectedNotesLockFooter)
                if appState.activeProfile != nil {
                    Text(String(
                        localized: "With Require Unlock to Delete Protected Notes on, deleting a protected note, or a note with protected sub-notes, asks for the document password while protected notes are locked. Turning it off needs them unlocked. It applies to this server.",
                        comment: "Settings footer for Require Unlock to Delete Protected Notes"
                    ))
                }
            }
        }
        .onAppear(perform: loadDeleteGuardSetting)
        .onChange(of: appState.activeProfile?.id) { _, _ in loadDeleteGuardSetting() }
        .alert(
            String(localized: "Unlock to Turn Off", comment: "Alert title: protected notes must be unlocked to turn off Require Unlock to Delete Protected Notes"),
            isPresented: $showDeleteGuardUnlock
        ) {
            SecureField(SubtreeProtection.passwordPlaceholder, text: $deleteGuardPassword)
            Button(SubtreeProtection.cancelTitle, role: .cancel) { deleteGuardPassword = "" }
            Button(ProtectedDeleteGuard.unlockButtonTitle) {
                let entered = deleteGuardPassword
                deleteGuardPassword = ""
                Task { @MainActor in await turnOffDeleteGuard(password: entered) }
            }
        } message: {
            Text(String(
                localized: "Enter the document password to turn off Require Unlock to Delete Protected Notes.",
                comment: "Alert message: protected notes must be unlocked to turn the setting off"
            ))
        }
        .alert(
            ProtectedDeleteGuard.unlockFailedTitle,
            isPresented: Binding(get: { deleteGuardUnlockError != nil }, set: { if !$0 { deleteGuardUnlockError = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(deleteGuardUnlockError ?? "")
        }
    }

    private func loadDeleteGuardSetting() {
        guard let profileId = appState.activeProfile?.id else {
            requiresUnlockToDeleteProtected = false
            return
        }
        requiresUnlockToDeleteProtected = ProtectedDeleteGuard.isEnabled(profileId: profileId)
    }

    /// On at once. Off at once while protected notes are unlocked; while they're locked, only after the password
    /// unlocks them (issue #44).
    private var requiresUnlockToDeleteProtectedBinding: Binding<Bool> {
        Binding(
            get: { requiresUnlockToDeleteProtected },
            set: { newValue in
                guard let profileId = appState.activeProfile?.id else { return }
                if newValue {
                    ProtectedDeleteGuard.setEnabled(true, profileId: profileId)
                    requiresUnlockToDeleteProtected = true
                } else if appState.protectedSessionActive {
                    ProtectedDeleteGuard.setEnabled(false, profileId: profileId)
                    requiresUnlockToDeleteProtected = false
                } else {
                    deleteGuardPassword = ""
                    showDeleteGuardUnlock = true
                }
            }
        )
    }

    private func turnOffDeleteGuard(password: String) async {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            try await appState.unlockProtectedNotes(password: password)
            // The same server still, and actually unlocked.
            guard appState.activeProfile?.id == profileId, appState.protectedSessionActive else { return }
            ProtectedDeleteGuard.setEnabled(false, profileId: profileId)
            requiresUnlockToDeleteProtected = false
        } catch {
            deleteGuardUnlockError = ProtectedDeleteGuard.unlockFailureMessage(error)
        }
    }

    private var protectedSessionLockPolicy: ProtectedSessionLockPolicy {
        ProtectedSessionLockPolicy(rawValue: protectedSessionLockPolicyRaw) ?? .default
    }

    /// On means When Leaving the App (the default); off means After Server Timeout.
    private var locksProtectedNotesOnExitBinding: Binding<Bool> {
        Binding(
            get: { protectedSessionLockPolicy == .whenLeavingApp },
            set: { locksOnExit in
                let policy: ProtectedSessionLockPolicy = locksOnExit ? .whenLeavingApp : .serverTimeout
                guard policy != protectedSessionLockPolicy else { return }
                protectedSessionLockPolicyRaw = policy.rawValue
                appState.protectedSessionLockPolicyDidChange()
                refreshServerProtectedSessionTimeoutIfShown()
            }
        )
    }

    /// What Lock Protected Notes on Exit does in its current state, with the server's timeout once it has been read.
    private var protectedNotesLockFooter: String {
        switch protectedSessionLockPolicy {
        case .whenLeavingApp:
            return String(
                localized: "Protected notes lock as soon as you leave Trinote. Turn this off to keep them unlocked until the server's timeout passes, as on Trilium desktop.",
                comment: "Settings footer for Lock Protected Notes on Exit while it is on"
            )
        case .serverTimeout:
            if let seconds = appState.serverProtectedSessionTimeout {
                return String(
                    format: String(
                        localized: "Protected notes lock %@ after you last open or save one, the timeout set in Trilium under Options → Password, even if you leave or close Trinote.",
                        comment: "Settings footer for Lock Protected Notes on Exit while it is off; %@ is the server's timeout, such as 10 minutes"
                    ),
                    locale: .current,
                    ProtectedSessionTimeout.localizedDuration(seconds)
                )
            }
            return String(
                localized: "Protected notes lock after the timeout set in Trilium under Options → Password, even if you leave or close Trinote.",
                comment: "Settings footer for Lock Protected Notes on Exit while it is off, before the server's timeout has been read"
            )
        }
    }

    /// Reads the server's timeout for the footer while After Server Timeout is chosen.
    private func refreshServerProtectedSessionTimeoutIfShown() {
        guard protectedSessionLockPolicy == .serverTimeout else { return }
        Task { await appState.refreshServerProtectedSessionTimeout() }
    }

    private var biometricUnlockBinding: Binding<Bool> {
        Binding(
            get: { appBiometricEnabled },
            set: { newValue in
                if !newValue {
                    appBiometricEnabled = false
                } else {
                    Task { @MainActor in
                        let reason = String(
                            localized: "Confirm to enable biometric unlock for Trinote.",
                            comment: "System biometric prompt when turning on biometric unlock in Settings"
                        )
                        let result = await BiometricAuthenticator.authenticate(localizedReason: reason)
                        if case .success = result {
                            appBiometricEnabled = true
                        }
                    }
                }
            }
        )
    }

    private var instancesSection: some View {
        Section {
            if serverProfiles.isEmpty {
                Text(String(localized: "No instances", comment: "Settings when no server profiles"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(serverProfiles, id: \.id) { profile in
                    let isActive = profile.id == appState.activeProfile?.id
                    HStack(alignment: .center, spacing: 10) {
                        Button {
                            if !isActive {
                                Task {
                                    do {
                                        try await appState.activateProfile(profile)
                                    } catch {
                                        appState.connectionError = APIError.from(error).localizedDescription
                                    }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(profile.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if isActive {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                            .font(.caption)
                                            .accessibilityLabel(String(localized: "Active instance", comment: "VoiceOver: current server"))
                                    }
                                }
                                Text(profile.normalizedBaseURL)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if isActive {
                                    Text(String(localized: "Active", comment: "Label on current instance row"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isActive)
                        .contextMenu {
                            Button {
                                serverAddressesProfile = profile
                            } label: {
                                Label(
                                    String(localized: "Server Addresses…", comment: "Settings: instance row menu item opening its addresses"),
                                    systemImage: "network"
                                )
                            }
                        }

                        Button {
                            profileIdPendingSignOut = profile.id
                        } label: {
                            Text(String(localized: "Sign Out", comment: "Per-instance sign out in settings"))
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .accessibilityLabel(
                            String(
                                format: String(localized: "Sign out from %@", comment: "VoiceOver: sign out server; %@ is name"),
                                locale: .current,
                                profile.name
                            )
                        )
                    }
                }
            }

            Button {
                showAddInstance = true
            } label: {
                Label(String(localized: "Add Instance", comment: "Settings: sign in to another server"), systemImage: "plus.circle.fill")
            }
            .disabled(serverProfiles.count >= PersistenceManager.maxServerProfiles)
        } header: {
            Text(String(localized: "Instances", comment: "Settings section: multiple servers"))
        } footer: {
            if serverProfiles.count >= PersistenceManager.maxServerProfiles {
                Text(String(
                    localized: "You can sign in to at most \(PersistenceManager.maxServerProfiles) instances. Sign out from one to add another.",
                    comment: "Settings footer when instance limit reached; %lld is max count"
                ))
            }
        }
        .alert(
            String(localized: "Sign Out?", comment: "Confirm sign out instance title"),
            isPresented: Binding(
                get: { profileIdPendingSignOut != nil },
                set: { if !$0 { profileIdPendingSignOut = nil } }
            )
        ) {
            Button(String(localized: "Cancel", comment: "Cancel sign out"), role: .cancel) {
                profileIdPendingSignOut = nil
            }
            Button(String(localized: "Sign Out", comment: "Confirm sign out"), role: .destructive) {
                if let id = profileIdPendingSignOut,
                   let profile = serverProfiles.first(where: { $0.id == id }) {
                    Task { await signOutInstance(profile) }
                }
                profileIdPendingSignOut = nil
            }
        } message: {
            if let id = profileIdPendingSignOut,
               let name = serverProfiles.first(where: { $0.id == id })?.name {
                Text(
                    String(
                        format: String(
                            localized: "Sign out from \"%@\"? This removes the instance, cached notes, and saved session from this device. Data on the server is not deleted.",
                            comment: "Confirm sign out instance; %@ is server display name"
                        ),
                        locale: .current,
                        name
                    )
                )
            }
        }
    }

    private var ssoSection: some View {
        Section {
            Toggle(
                String(localized: "Show SSO setup warning", comment: "Settings: show JS Backend handler reminder before SSO"),
                isOn: $showSSOSetupWarning
            )
        } header: {
            Text(String(localized: "SSO", comment: "Settings section"))
        } footer: {
            Text(
                String(
                    localized: "Before Sign in with SSO, confirm that the JS Backend handler is installed on Trilium. Turn this off after you have set it up.",
                    comment: "Settings footer for SSO setup warning"
                )
            )
        }
    }

    private var connectionSection: some View {
        Section(String(localized: "Connection", comment: "Settings section")) {
            HStack {
                // The phone's own network; whether the server answers over it is the row below.
                Label(String(localized: "Network", comment: "Settings connection row"), systemImage: appState.hasNetwork ? "wifi" : "wifi.slash")
                Spacer()
                Text(
                    appState.hasNetwork
                        ? appState.networkMonitor.connectionType.title.map {
                            String(localized: "Online (\($0))", comment: "Network status with type")
                        } ?? String(localized: "Online", comment: "Network status")
                        : String(localized: "Offline", comment: "Network status")
                )
                    .foregroundStyle(appState.hasNetwork ? .green : .red)
                    .font(.callout)
            }

            HStack {
                Label(String(localized: "Server Status", comment: "Settings connection row"), systemImage: appState.connectionError == nil ? "checkmark.circle.fill" : "xmark.circle.fill")
                Spacer()
                Text(appState.connectionError == nil ? String(localized: "Connected", comment: "Server OK") : String(localized: "Error", comment: "Server error state"))
                    .foregroundStyle(appState.connectionError == nil ? .green : .red)
                    .font(.callout)
            }

            if let error = appState.connectionError {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let lastRefreshed = appState.lastRefreshed {
                LabeledContent(String(localized: "Last Refreshed", comment: "Settings"), value: lastRefreshed.relativeDisplay)
            }

            if let profile = appState.activeProfile {
                Button {
                    serverAddressesProfile = profile
                } label: {
                    HStack {
                        Text(String(localized: "Server Addresses", comment: "Settings button opening the External and Internal URLs"))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        if profile.hasInternalAddress {
                            Text(
                                appState.serverAddressKind == .internal
                                    ? String(localized: "Using Internal URL", comment: "Settings: the app is on the server's Internal URL")
                                    : String(localized: "Using External URL", comment: "Settings: the app is on the server's External URL")
                            )
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if activeProfileHasCloudflareAccess {
                Button(String(localized: "Cloudflare Access", comment: "Settings button to edit Cloudflare Access headers")) {
                    showCloudflareAccessSettings = true
                }
            }

            Button(String(localized: "Test Connection", comment: "Settings button")) {
                Task { await testConnection() }
            }
            .disabled(isLoadingInfo)
        }
    }

    @ViewBuilder
    private var offlineCacheSection: some View {
        if appState.activeProfile != nil {
            OfflineCacheOptionSections(settings: $offlineCacheSettings)
                .onChange(of: offlineCacheSettings) { _, new in
                    guard let profileId = appState.activeProfile?.id else { return }
                    let saved = OfflineCacheSettings.load(profileId: profileId)
                    // Equal to what's saved: just loaded, nothing to write.
                    guard new != saved else { return }
                    new.save(profileId: profileId)
                    if saved.cachesMediaBodies, !new.cachesMediaBodies {
                        showRemoveMediaConfirm = true
                    }
                }
                .confirmationDialog(
                    String(localized: "Remove Downloaded Images, Videos & Files?", comment: "Offline cache: confirm dropping cached media bodies"),
                    isPresented: $showRemoveMediaConfirm,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Remove", comment: "Offline cache: drop cached media bodies"), role: .destructive) {
                        if let profileId = appState.activeProfile?.id {
                            try? PersistenceManager.shared.clearCachedMediaBodies(serverProfileId: profileId)
                            Task { await loadDiagnostics() }
                        }
                    }
                    Button(String(localized: "Keep", comment: "Offline cache: keep cached media bodies"), role: .cancel) {}
                } message: {
                    Text(
                        String(
                            localized: "They download again when you open them. Keep them to only stop new downloads.",
                            comment: "Offline cache: remove cached media message"
                        )
                    )
                }
        }
    }

    private func loadOfflineCacheSettings() {
        guard let profileId = appState.activeProfile?.id else { return }
        offlineCacheSettings = OfflineCacheSettings.load(profileId: profileId)
    }

    private var cacheSection: some View {
        Section(String(localized: "Cache & Sync", comment: "Settings section")) {
            if appState.needsSyncConnection {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        String(localized: "Sync Not Connected", comment: "Settings: the server needs its sync secret"),
                        systemImage: "exclamationmark.arrow.triangle.2.circlepath"
                    )
                    .foregroundStyle(.orange)
                    Text(String(
                        localized: "This server syncs only with its sync secret, which your Trilium password gives Trinote once. Until then, changes made elsewhere load when you open notes.",
                        comment: "Settings: why the server needs Finish Connecting"
                    ))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button(String(localized: "Finish Connecting…", comment: "Settings: opens the Finish Connecting sheet")) {
                    showFinishConnecting = true
                }
            }

            LabeledContent(String(localized: "Cached Entities", comment: "Settings cache"), value: "\(cacheEntityCount)")

            if let bytes = cacheSizeBytes {
                LabeledContent(String(localized: "Cache Size", comment: "Settings cache"), value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
            }

            if let bytesAll = cacheSizeBytesAllInstances {
                LabeledContent(
                    String(localized: "Cache Size (all instances)", comment: "Settings cache across all signed-in servers"),
                    value: ByteCountFormatter.string(fromByteCount: Int64(bytesAll), countStyle: .file)
                )
            }

            if let lastSync = appState.syncManager.lastFullSyncDate {
                LabeledContent(String(localized: "Last Full Sync", comment: "Settings sync"), value: lastSync.relativeDisplay)
            }

            if let lastIncr = appState.syncManager.lastIncrementalSyncDate,
               lastIncr != appState.syncManager.lastFullSyncDate {
                LabeledContent(String(localized: "Last Quick Sync", comment: "Settings sync"), value: lastIncr.relativeDisplay)
            }

            if let server = appState.syncManager.serverPullProgress {
                HStack(spacing: 8) {
                    ProgressView(value: server.fraction)
                        .frame(width: 60)
                    Text(String(localized: "Server syncing \(server.pulled)/\(server.total) changes…", comment: "Settings: the server pulls from its own sync server"))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if appState.syncManager.isSyncing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    switch appState.syncManager.phase {
                    case .walkingTree:
                        Text(String(localized: "Discovering notes…", comment: "Sync phase"))
                    case .fetchingChanges:
                        let sm = appState.syncManager
                        if sm.totalNoteCount > 0 {
                            Text(String(localized: "Syncing \(sm.syncedNoteCount)/\(sm.totalNoteCount) changes…", comment: "Sync progress: entity changes"))
                        } else {
                            Text(String(localized: "Checking for changes…", comment: "Sync phase"))
                        }
                    case .downloadingContent:
                        let sm = appState.syncManager
                        if sm.totalNoteCount > 0 {
                            Text(String(localized: "Syncing \(sm.syncedNoteCount)/\(sm.totalNoteCount) notes…", comment: "Sync progress"))
                        } else {
                            Text(String(localized: "Downloading content…", comment: "Sync phase"))
                        }
                    case .cleaningUp:
                        Text(String(localized: "Cleaning up…", comment: "Sync phase"))
                    default:
                        Text(String(localized: "Syncing…", comment: "Sync phase"))
                    }
                }
                .font(.callout)
                .foregroundStyle(.blue)
            }

            Button {
                Task {
                    guard await appState.refreshTriliumSession() else { return }
                    await appState.runFullSync()
                }
            } label: {
                Label(String(localized: "Full Sync (All Notes)", comment: "Settings sync button"), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(appState.syncManager.isSyncing || appState.client == nil)

            if appState.imageCachePrefetcher.isRunning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    let prefetch = appState.imageCachePrefetcher
                    if prefetch.totalImageRefs > 0 {
                        Text(
                            String(
                                localized: "Prefetching images \(prefetch.prefetchedCount)/\(prefetch.totalImageRefs)…",
                                comment: "Settings image cache prefetch progress"
                            )
                        )
                    } else {
                        Text(String(localized: "Scanning notes for images…", comment: "Settings image cache prefetch"))
                    }
                }
                .font(.callout)
                .foregroundStyle(.blue)
            }

            Button {
                Task {
                    guard await appState.refreshTriliumSession() else { return }
                    if let client = appState.client, let profileId = appState.activeProfile?.id {
                        appState.imageCachePrefetcher.prefetchAllInlineImages(client: client, profileId: profileId)
                    }
                }
            } label: {
                Label(String(localized: "Fetch All Images", comment: "Settings button to cache inline images"), systemImage: "photo.on.rectangle.angled")
            }
            .disabled(
                appState.syncManager.isSyncing
                    || appState.imageCachePrefetcher.isRunning
                    || appState.client == nil
                    || !appState.isOnline
                    || !offlineCacheSettings.cachesMediaBodies
            )

            Text(
                String(
                    localized: "Downloads images referenced in cached note HTML. Protected notes without cached bodies are skipped. Canvas and mermaid image links may still load from the server when no export image exists.",
                    comment: "Settings footnote for Fetch All Images"
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if let prefetchError = appState.imageCachePrefetcher.lastError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(prefetchError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if let refusal = appState.syncManager.pullRefusal, refusal != .needsDocumentSecret {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(refusal.message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if let error = appState.syncManager.syncError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if PersistenceManager.shared.isUsingMemoryFallback {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(String(localized: "Using in-memory fallback (data won't persist)", comment: "Settings warning"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if !syncStatuses.isEmpty {
                DisclosureGroup(String(localized: "Sync Details", comment: "Settings disclosure"), isExpanded: $showSyncDetails) {
                    ForEach(syncStatuses, id: \.id) { status in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(status.domain.capitalized)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text(status.lastSyncedAt.relativeDisplay)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let error = status.lastError {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }

            NavigationLink {
                CacheExcludedRootNotesView()
                    .environment(appState)
            } label: {
                Label(
                    String(localized: "Cached Notebooks", comment: "Settings link to cache exclusion list"),
                    systemImage: "externaldrive.badge.xmark"
                )
            }
            .disabled(appState.activeProfile == nil)

            Button(String(localized: "Clear Cache", comment: "Settings destructive"), role: .destructive) {
                showClearCacheConfirm = true
            }
            .disabled(appState.activeProfile == nil)
            .confirmationDialog(String(localized: "Clear Cache?", comment: "Settings confirm"), isPresented: $showClearCacheConfirm) {
                Button(String(localized: "Clear All Cached Data", comment: "Settings confirm"), role: .destructive) {
                    clearCache()
                }
            } message: {
                Text(String(localized: "This will remove all locally cached notes, branches, and attributes for this server. Your data on the server is not affected.", comment: "Clear cache message"))
            }

            Button(String(localized: "Clear Cache (all instances)", comment: "Settings: clear cache for every server"), role: .destructive) {
                showClearAllInstancesCacheConfirm = true
            }
            .disabled(serverProfiles.isEmpty)
            .confirmationDialog(
                String(localized: "Clear Cache (all instances)?", comment: "Confirm clear all instances cache"),
                isPresented: $showClearAllInstancesCacheConfirm
            ) {
                Button(String(localized: "Clear All Instances", comment: "Confirm clear all caches"), role: .destructive) {
                    clearCacheAllInstances()
                }
                Button(String(localized: "Cancel", comment: "Cancel"), role: .cancel) {}
            } message: {
                Text(
                    String(
                        localized: "This removes locally cached notes, branches, and attributes for every signed-in instance. Profiles and sessions stay signed in. Server data is not affected.",
                        comment: "Message for clear cache all instances"
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        if let info = appInfo {
            Section(String(localized: "Trilium Server", comment: "Settings about section")) {
                LabeledContent(String(localized: "Version", comment: "App version label"), value: info.appVersion)
                if let dbVersion = info.dbVersion {
                    LabeledContent(String(localized: "DB Version", comment: "Server info"), value: String(dbVersion))
                }
                if let syncVersion = info.syncVersion {
                    LabeledContent(String(localized: "Sync Version", comment: "Server info"), value: String(syncVersion))
                }
                if let buildDate = info.buildDate {
                    LabeledContent(String(localized: "Build Date", comment: "Server info"), value: buildDate)
                }
                serverCompatibilityRow(for: info)
            }
        }

        Section(String(localized: "App", comment: "Settings about section")) {
            LabeledContent(String(localized: "Version", comment: "App version label"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            LabeledContent(String(localized: "Build", comment: "App build number"), value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
        }
    }

    /// Non-blocking notice when the connected Trilium server is newer than what this build
    /// of Trinote was tested against. Pulled from `TriliumServerCompatibility`.
    @ViewBuilder
    private func serverCompatibilityRow(for info: AppInfoResponse) -> some View {
        switch TriliumServerCompatibility.evaluate(info) {
        case .withinTestedRange, .unknown:
            EmptyView()
        case .syncVersionAhead(let serverSync, let testedSync):
            CompatibilityBanner(
                title: String(localized: "Server newer than tested", comment: "Settings: server compatibility banner title"),
                message: String(
                    format: String(
                        localized: "This server's sync protocol (v%1$d) is newer than what this build of Trinote (tested through Trilium %2$@, sync v%3$d) has been verified against. Incremental sync may misbehave; full-sync from Settings if you see stale data.",
                        comment: "Settings: server sync version warning. %1$d server sync, %2$@ tested Trilium tag, %3$d tested sync."
                    ),
                    serverSync,
                    TriliumServerCompatibility.testedMaxAppVersion,
                    testedSync
                )
            )
        case .dbVersionAhead(let serverDb, let testedDb):
            CompatibilityBanner(
                title: String(localized: "Server newer than tested", comment: "Settings: server compatibility banner title"),
                message: String(
                    format: String(
                        localized: "This server's database schema (v%1$d) is newer than what this build of Trinote (tested through Trilium %2$@, db v%3$d) has been verified against. New note types or fields may not display correctly until Trinote is updated.",
                        comment: "Settings: server db version warning. %1$d server db, %2$@ tested Trilium tag, %3$d tested db."
                    ),
                    serverDb,
                    TriliumServerCompatibility.testedMaxAppVersion,
                    testedDb
                )
            )
        }
    }

    private func testConnection() async {
        guard appState.client != nil else { return }
        isLoadingInfo = true
        defer { isLoadingInfo = false }
        let ok = await appState.refreshTriliumSession()
        guard ok, appState.client != nil else { return }
        // The session refresh just re-read the version; show the same one the app now uses.
        appInfo = appState.serverAppInfo
        do {
            if appInfo == nil, let client = appState.client {
                appInfo = try await client.getAppInfo()
            }
        } catch {
            appState.connectionError = APIError.from(error).localizedDescription
            Log.api.error("Failed to load app info: \(error)")
        }
    }

    private func loadDiagnostics() async {
        if appState.client != nil {
            isLoadingInfo = true
            // Also updates the version the rest of the app checks, so Settings never shows a newer one than it uses.
            await appState.refreshServerAppInfo()
            appInfo = appState.serverAppInfo
            isLoadingInfo = false
        }

        if let profileId = appState.activeProfile?.id {
            cacheEntityCount = (try? PersistenceManager.shared.estimateCacheSize(for: profileId)) ?? 0
            cacheSizeBytes = try? PersistenceManager.shared.estimateCacheSizeInBytes(for: profileId)
            syncStatuses = (try? PersistenceManager.shared.fetchSyncStatuses(serverProfileId: profileId)) ?? []
        } else {
            cacheEntityCount = 0
            cacheSizeBytes = nil
            syncStatuses = []
        }
        cacheSizeBytesAllInstances = try? PersistenceManager.shared.estimateCacheSizeInBytesAllInstances()
    }

    private func reloadServerProfiles() {
        serverProfiles = (try? PersistenceManager.shared.fetchServerProfiles()) ?? []
    }

    private func refreshCloudflareAccessVisibility() async {
        guard let profile = appState.activeProfile else {
            activeProfileHasCloudflareAccess = false
            return
        }
        activeProfileHasCloudflareAccess = await appState.hasCloudflareAccessCredentials(for: profile)
    }

    private func signOutInstance(_ profile: ServerProfile) async {
        await appState.signOutAndRemoveProfile(profile)
        reloadServerProfiles()
        await loadDiagnostics()
    }

    private func clearCacheAllInstances() {
        do {
            try PersistenceManager.shared.clearCacheAllInstances()
            cacheSizeBytesAllInstances = 0
            if let profileId = appState.activeProfile?.id {
                cacheEntityCount = (try? PersistenceManager.shared.estimateCacheSize(for: profileId)) ?? 0
                cacheSizeBytes = try? PersistenceManager.shared.estimateCacheSizeInBytes(for: profileId)
                syncStatuses = (try? PersistenceManager.shared.fetchSyncStatuses(serverProfileId: profileId)) ?? []
            } else {
                cacheEntityCount = 0
                cacheSizeBytes = nil
                syncStatuses = []
            }
        } catch {
            Log.persistence.error("Failed to clear all-instance cache: \(error)")
        }
    }

    private func clearCache() {
        guard let profileId = appState.activeProfile?.id else { return }
        do {
            try PersistenceManager.shared.clearCache(for: profileId)
            cacheEntityCount = 0
            cacheSizeBytes = 0
            syncStatuses = []
            cacheSizeBytesAllInstances = try? PersistenceManager.shared.estimateCacheSizeInBytesAllInstances()
        } catch {
            Log.persistence.error("Failed to clear cache: \(error)")
        }
    }

    /// Matches initial `@AppStorage` defaults in this view and `TreeView`.
    private func resetAllColorSettingsToDefaults() {
        colorTheme = ColorTheme.default.rawValue
        useCustomTextColor = false
        customLightTextColor = "#1c1c1e"
        customDarkTextColor = "#aaaaaa"
        UserDefaults.standard.removeObject(forKey: CodeDisplaySettings.lightThemeKey)
        UserDefaults.standard.removeObject(forKey: CodeDisplaySettings.darkThemeKey)
        useCustomTreeColors = false
        useTriliumNoteColors = true
        resetCustomTreeColorsToDefaults()
    }

    /// Restores default custom tree color pickers only; leaves Custom Tree Colors enabled.
    private func resetCustomTreeColorsToDefaults() {
        treeLightTextColor = "#1c1c1e"
        treeDarkTextColor = "#e5e5e7"
        treeLightBgColor = "#ffffff"
        treeDarkBgColor = "#1c1c1e"
        treeLightSelectedNoteColor = "#E0EFFF"
        treeDarkSelectedNoteColor = "#192739"
    }
}

private struct CompatibilityBanner: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(AppState())
}
