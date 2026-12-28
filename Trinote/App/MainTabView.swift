import SwiftUI
import UIKit

struct MainTabView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: MainTab = .notes
    @State private var notesTabPresence = NotesTabPresence()
    @AppStorage(MainTabPreferences.shownTabsKey) private var shownTabsRaw: String = ""
    @AppStorage(MainTabPreferences.customIconsKey) private var customIconsRaw: String = ""
    /// The tabs in the bar. Normally `configuredTabs`; a tab removed while it is selected stays until the user
    /// switches away (see `reconcileDisplayedTabs`).
    @State private var displayedTabs: [MainTab] = MainTabView.launchTabs
    /// Per-profile choices behind the Pinned Note and Add Note tabs; reloaded when Settings changes them.
    @State private var pinnedNote: NoteReference?
    @State private var addNoteDefault: AddNoteDefault?
    @AppStorage(AddNoteDefault.respectsHoistedNoteKey) private var addNoteDefaultRespectsHoistedNote = true
    @State private var addNoteKindDefault: AddNoteKindDefault?
    // The Add Note tab.
    @State private var addNoteStep: AddNoteStep?
    @State private var rememberAddNoteParent = false
    @State private var rememberAddNoteKind = false
    @State private var addNoteInboxDestination: InboxDestination?
    @State private var isCreatingNote = false
    @State private var addNoteError: String?

    /// The Add Note tab's steps: where the note goes, then what kind it is. Each is skipped when remembered.
    private enum AddNoteStep: Identifiable {
        case pickParent
        case pickKind(destination: AddNoteDefault, rememberParent: Bool)

        var id: String {
            switch self {
            case .pickParent: "parent"
            case .pickKind: "kind"
            }
        }
    }

    /// Recreates each tab’s `NavigationStack` when the active instance or `tabNavigationResetGeneration` changes so pushed `NoteDetailView`s cannot survive with the wrong `serverProfileId`.
    private var navigationStackInstanceId: String {
        let pid = appState.activeProfile?.id ?? "__trinote_no_profile__"
        return "\(pid)-\(appState.tabNavigationResetGeneration)"
    }

    /// Tabs the iPhone bar shows before the rest go under More.
    private static let tabBarItemLimit = 5

    /// The saved tabs as the bar starts with them, before the server says whether it offers AI. Starting in the
    /// saved order (not the defaults, then a reorder) keeps SwiftUI's TabView from leaving a tab blank.
    private static var launchTabs: [MainTab] {
        MainTabPreferences.tabs(fromStored: UserDefaults.standard.string(forKey: MainTabPreferences.shownTabsKey))
            .filter { $0 != .aiChat && $0 != .notifications }
    }

    /// A waiting request for the notification list, and whether the bar shows the Notifications tab yet.
    private var notificationListOpenState: NotificationListOpenState {
        NotificationListOpenState(isPending: appState.pendingNotificationListOpen, hasTab: displayedTabs.contains(.notifications))
    }

    private struct NotificationListOpenState: Equatable {
        let isPending: Bool
        let hasTab: Bool
    }

    /// The saved tabs, less AI Chat while the server offers no AI and Notifications while it keeps none.
    private var configuredTabs: [MainTab] {
        MainTabPreferences.tabs(fromStored: shownTabsRaw).filter { tab in
            switch tab {
            case .aiChat: appState.showsAIEntryPoints
            case .notifications: appState.showsNotificationEntryPoints
            default: true
            }
        }
    }

    /// The tab bar's selection. A tap on the tab that is already selected still comes through the setter, which is
    /// how tapping Notes again takes the notes stack back to the tree, like a navigation controller's tab. Coming back to
    /// Notes from the More screen looks the same here, and keeps the open note.
    private var tabSelection: Binding<MainTab> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if newValue == selectedTab, newValue == .notes, notesTabPresence.wasShowing {
                    NotificationCenter.default.post(name: .trinoteNotesTabReselected, object: nil)
                }
                selectedTab = newValue
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelection) {
            ForEach(displayedTabs) { tab in
                tabContent(for: tab)
                    .badge(badge(for: tab))
                    .tabItem {
                        Label(label(for: tab), systemImage: icon(for: tab))
                    }
                    .tag(tab)
            }
        }
        // SwiftUI's TabView loses track of tabs when the bar gains or loses its More tab (more than five tabs on
        // iPhone): a tab that moves across keeps an empty placeholder screen, which showed as a black Search tab.
        // Building the tab view afresh at that point keeps every tab attached.
        .id(displayedTabs.count > Self.tabBarItemLimit)
        .modifier(MainShellModifiers(onShareImportActivated: { show(.notes) }))
        .onChange(of: configuredTabs, initial: true) { _, _ in reconcileDisplayedTabs() }
        .onChange(of: selectedTab) { previous, current in
            // An action tab runs its action and gives the selection back, so the user never lands on it.
            if current.isAction {
                selectedTab = previous
                perform(current)
            } else if displayedTabs != configuredTabs {
                displayedTabs = configuredTabs
            }
        }
        .onChange(of: notificationListOpenState, initial: true) { _, state in
            guard state.isPending else { return }
            if state.hasTab {
                appState.pendingNotificationListOpen = false
                show(.notifications)
            } else if !MainTabPreferences.tabs(fromStored: shownTabsRaw).contains(.notifications) {
                // The notes tree takes the request: its bell opens the list.
                show(.notes)
            }
        }
        .task(id: appState.activeProfile?.id) { loadTabNotePreferences() }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteTabNotePreferencesChanged)) { _ in
            loadTabNotePreferences()
        }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteOfflineNoteIdReplaced)) { notification in
            guard let from = notification.userInfo?["from"] as? String,
                  let to = notification.userInfo?["to"] as? String,
                  let profileId = appState.activeProfile?.id
            else { return }
            AddNoteDefault.remapOfflineId(from: from, to: to, profileId: profileId)
            AddNoteKindDefault.remapOfflineId(from: from, to: to, profileId: profileId)
            PinnedNoteTab.remapOfflineId(from: from, to: to, profileId: profileId)
            loadTabNotePreferences()
        }
        .sheet(item: $addNoteStep) { step in addNoteSheet(for: step) }
        .alert(
            String(localized: "Couldn't Create Note", comment: "Add Note tab: creation failed alert title"),
            isPresented: addNoteErrorBinding(whileSheetShown: false),
            actions: { Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {} },
            message: { Text(addNoteError ?? "") }
        )
    }

    @ViewBuilder
    private func tabContent(for tab: MainTab) -> some View {
        switch tab {
        case .notes:
            NavigationStack {
                TreeView()
            }
            .id(navigationStackInstanceId)
            // With Notes alone in the bar there is nothing to switch to, so the bar goes. The enforcer sits outside
            // the stack: a push inside Notes must not fire its viewWillDisappear, which would bring the bar back.
            .background { TabBarHiddenEnforcer(hidden: displayedTabs.count == 1) }
            .modifier(NotesTabPresence.Reporter(presence: notesTabPresence))
        case .favorites:
            NavigationStack {
                FavoritesView(onNoteDeleted: {
                    Task { await appState.refreshSessionThenIncrementalSync(maxWaitSeconds: 120, downloadChangedBodies: false) }
                })
            }
            .id(navigationStackInstanceId)
        case .search:
            NavigationStack {
                SearchView()
            }
            .id(navigationStackInstanceId)
        case .recents:
            NavigationStack {
                RecentsView()
            }
            .id(navigationStackInstanceId)
        case .settings:
            NavigationStack {
                SettingsView()
            }
            .id(navigationStackInstanceId)
        case .aiChat:
            NavigationStack {
                AIChatsView()
            }
            .id(navigationStackInstanceId)
        case .calendar:
            NavigationStack {
                JournalCalendarTabView()
            }
            .id(navigationStackInstanceId)
            // Day notes and links open on the Notes tab; this tab keeps the calendar.
            .environment(\.opensNotesOnNotesTab, true)
        case .pinnedNote:
            NavigationStack {
                PinnedNoteTabView(note: pinnedNote)
            }
            .id("\(navigationStackInstanceId)-\(pinnedNote?.noteId ?? "")")
            // Links and open tabs show on the Notes tab; this tab keeps the pinned note.
            .environment(\.opensNotesOnNotesTab, true)
        case .todaysJournal:
            NavigationStack {
                TodayJournalTabView()
            }
            .id(navigationStackInstanceId)
            // Links and open tabs show on the Notes tab; this tab keeps today's note.
            .environment(\.opensNotesOnNotesTab, true)
        case .notifications:
            NavigationStack {
                NotificationPanelView()
            }
            .id(navigationStackInstanceId)
            // Notes and links open on the Notes tab; this tab keeps the list.
            .environment(\.opensNotesOnNotesTab, true)
        case .addNote:
            // Never shown: the selection goes back as soon as it lands here (see `body`).
            Color.clear
        }
    }

    /// The Notifications tab's badge: the count waiting for an answer, else an empty badge (a dot) while something
    /// is unread.
    private func badge(for tab: MainTab) -> Text? {
        guard tab == .notifications else { return nil }
        let store = appState.notificationCenter
        if let text = store.badgeText { return Text(verbatim: text) }
        return store.hasUnread ? Text(verbatim: "") : nil
    }

    private func icon(for tab: MainTab) -> String {
        MainTabPreferences.icon(for: tab, customIcons: MainTabPreferences.customIcons(fromStored: customIconsRaw))
    }

    private func label(for tab: MainTab) -> String {
        if tab == .pinnedNote, let pinnedNote, !pinnedNote.title.isEmpty {
            return pinnedNote.title
        }
        return tab.title
    }

    /// Goes to a tab to show something there, from the More screen as well (`MoreScreen`).
    private func show(_ tab: MainTab) {
        selectedTab = tab
        if let index = displayedTabs.firstIndex(of: tab) { MoreScreen.leave(forTabAt: index) }
    }

    /// Keeps `displayedTabs` in step with the saved tabs. A tab removed while it is the selected one (Settings, from
    /// inside its own editor) stays in its place so the screen survives; it leaves the bar on the next tab switch.
    private func reconcileDisplayedTabs() {
        let configured = configuredTabs
        guard !configured.contains(selectedTab) else {
            displayedTabs = configured
            return
        }
        var kept = configured
        let oldIndex = displayedTabs.firstIndex(of: selectedTab) ?? kept.count
        kept.insert(selectedTab, at: min(oldIndex, kept.count))
        displayedTabs = kept
    }

    private func loadTabNotePreferences() {
        guard let profileId = appState.activeProfile?.id else {
            pinnedNote = nil
            addNoteDefault = nil
            addNoteKindDefault = nil
            return
        }
        pinnedNote = PinnedNoteTab.load(profileId: profileId)
        addNoteDefault = AddNoteDefault.load(profileId: profileId)
        addNoteKindDefault = AddNoteKindDefault.load(profileId: profileId)
    }

    // MARK: - Add Note tab

    private func perform(_ tab: MainTab) {
        switch tab {
        case .addNote:
            addNote()
        default:
            break
        }
    }

    private func addNote() {
        guard !isCreatingNote else { return }
        rememberAddNoteParent = false
        rememberAddNoteKind = false
        if let addNoteDefault = AddNoteDefault.effective(
            addNoteDefault,
            isHoisted: appState.hoistedNote != nil,
            respectsHoistedNote: addNoteDefaultRespectsHoistedNote
        ) {
            continueAddNote(destination: addNoteDefault, rememberParent: false)
        } else {
            addNoteStep = .pickParent
        }
    }

    /// With the place known: ask what kind of note, or make it.
    private func continueAddNote(destination: AddNoteDefault, rememberParent: Bool) {
        if let addNoteKindDefault {
            createNote(under: destination, title: "", kind: addNoteKindDefault, rememberParent: rememberParent, rememberKind: false)
        } else {
            addNoteStep = .pickKind(destination: destination, rememberParent: rememberParent)
        }
    }

    /// Makes the note on the device (uploaded in the background) and hands it to the notes tree, which opens the editor.
    private func createNote(
        under destination: AddNoteDefault,
        title: String,
        kind: AddNoteKindDefault,
        rememberParent: Bool,
        rememberKind: Bool
    ) {
        guard !isCreatingNote else { return }
        isCreatingNote = true
        Task {
            defer { isCreatingNote = false }
            do {
                let parentNoteId = try await destination.parentNoteId(appState: appState)
                let note = try await AddNoteCreation.create(parentNoteId: parentNoteId, title: title, kind: kind, appState: appState)
                if let profileId = appState.activeProfile?.id {
                    if rememberParent {
                        destination.storable(profileId: profileId).save(profileId: profileId)
                        addNoteDefault = destination
                    }
                    if rememberKind {
                        kind.save(profileId: profileId)
                        addNoteKindDefault = kind
                    }
                    if rememberParent || rememberKind {
                        NotificationCenter.default.post(name: .trinoteTabNotePreferencesChanged, object: nil)
                    }
                }
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
                appState.backgroundSyncPendingChanges()
                addNoteStep = nil
                appState.pendingExternalOpen = .edit(note)
            } catch {
                addNoteError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func addNoteSheet(for step: AddNoteStep) -> some View {
        switch step {
        case .pickParent:
            addNoteParentPicker
        case .pickKind(let destination, let rememberParent):
            AddNoteKindSheet(
                isCreating: true,
                rememberKind: $rememberAddNoteKind,
                createsRootNote: destination.isRootNote
            ) { title, kind in
                createNote(under: destination, title: title, kind: kind, rememberParent: rememberParent, rememberKind: rememberAddNoteKind)
            }
            .environment(appState)
        }
    }

    private var addNoteParentPicker: some View {
        ParentPickerSheet(
            navigationTitle: String(localized: "New Note", comment: "Add Note tab: parent picker title"),
            instruction: String(localized: "Choose where to create the new note.", comment: "Add Note tab: parent picker instruction"),
            topLevelButtonTitle: "",
            showsTopLevelButton: false,
            rootHeaderPlacementTitle: String(localized: "Add as root note", comment: "Share import: place note at top level"),
            onPick: { parentNoteId, title, _ in
                continueAddNote(destination: .note(id: parentNoteId, title: title), rememberParent: rememberAddNoteParent)
            },
            quickDestination: ParentPickerSheet.QuickDestination(
                title: String(localized: "Add to Inbox", comment: "Share import: put the note where Trilium puts captures"),
                subtitle: addNoteInboxDestination?.displayTitle,
                systemImage: "tray.and.arrow.down",
                isBusy: isCreatingNote,
                action: { continueAddNote(destination: .inbox, rememberParent: rememberAddNoteParent) }
            ),
            rememberToggle: ParentPickerSheet.RememberToggle(
                title: String(localized: "Remember this choice", comment: "Add Note tab: keep the chosen place as the default"),
                isOn: $rememberAddNoteParent
            )
        )
        .environment(appState)
        .task { addNoteInboxDestination = await InboxDestination.resolve(appState: appState) }
        .alert(
            String(localized: "Couldn't Create Note", comment: "Add Note tab: creation failed alert title"),
            isPresented: addNoteErrorBinding(whileSheetShown: true),
            actions: { Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {} },
            message: { Text(addNoteError ?? "") }
        )
    }

    /// The error alert belongs to the sheet while one is up (an alert under a sheet can't show), else to the tab bar.
    private func addNoteErrorBinding(whileSheetShown: Bool) -> Binding<Bool> {
        Binding(
            get: { addNoteError != nil && (addNoteStep != nil) == whileSheetShown },
            set: { if !$0 { addNoteError = nil } }
        )
    }
}

/// Signed-in app chrome shared by the tab layout (`MainTabView`) and the iPad split layout
/// (`SplitWorkspaceView`): local-transfer banner, catch-up sync when back online, share-import
/// activation, and the first-sync choice sheet.
struct MainShellModifiers: ViewModifier {
    @Environment(AppState.self) private var appState
    /// Called when a share arrives, so the layout can bring the notes tree forward.
    let onShareImportActivated: () -> Void

    func body(content: Content) -> some View {
        // Observe share-import activation so we can switch to Notes when a share arrives.
        let _ = appState.shareImport.activationToken

        content
            .overlay(alignment: .top) {
                if let message = appState.localTransfer.successNotification {
                    LocalTransferSuccessBanner(message: message)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: appState.localTransfer.successNotification)
            .onChange(of: appState.networkMonitor.isConnected) { _, online in
                appState.forgetInternalAddressFailure()
                guard online, appState.isAuthenticated else { return }
                Task {
                    let refreshed = await appState.refreshTriliumSession()
                    await appState.flushPendingLocalChangesIfPossible(assumeSessionIsReady: refreshed)
                    await appState.runIncrementalSync(maxWaitSeconds: 120, downloadChangedBodies: false)
                }
            }
            // Still connected, but over a different network (a VPN turned on or off, Wi-Fi to cellular): ask the
            // server again, since it may only be reachable over one of them.
            .onChange(of: appState.networkMonitor.pathRevision) { _, _ in
                appState.networkPathChanged()
            }
            .onChange(of: appState.shareImport.activationToken) { _, _ in
                if appState.shareImport.phase != .idle {
                    onShareImportActivated()
                }
            }
            // The Open Today's Journal Shortcut: bring the notes tree forward to open it.
            .onChange(of: appState.pendingExternalOpen) { _, request in
                if request != nil {
                    onShareImportActivated()
                }
            }
    }
}

/// iPhone's More screen, which holds the tabs past the fifth. It isn't a tab itself: while it shows, or a screen opened from
/// it such as Settings, the selection stays on the tab that was open before, for iOS as for `MainTabView`.
@MainActor
enum MoreScreen {
    /// Brings a tab forward when More covers it.
    static func leave(forTabAt index: Int) {
        guard let bar = NavigationControllerFinder.tabBarController(),
              bar.moreNavigationController.viewIfLoaded?.window != nil,
              bar.tabs.indices.contains(index)
        else { return }
        let tab = bar.tabs[index]
        guard tab.viewController?.viewIfLoaded?.window == nil else { return }
        // Selecting the tab the bar believes is selected does nothing, so another one goes first. Neither is drawn yet.
        if bar.selectedTab === tab, let other = bar.tabs.first(where: { $0 !== tab }) { bar.selectedTab = other }
        bar.selectedTab = tab
    }
}

/// Whether the Notes tab was on screen when it is tapped; the selection can't tell (`MoreScreen`).
@MainActor
final class NotesTabPresence {
    private var shownSince: [UUID: ContinuousClock.Instant] = [:]

    /// False for the tap that brings the tab on screen, which makes it appear a moment before the tap is reported.
    var wasShowing: Bool {
        shownSince.values.contains { $0.duration(to: .now) > .milliseconds(400) }
    }

    func appeared(_ id: UUID, at instant: ContinuousClock.Instant = .now) { shownSince[id] = instant }
    func disappeared(_ id: UUID) { shownSince[id] = nil }

    /// Goes on the tab's content. Each instance counts for itself: when the tab view is built afresh, the new one can appear
    /// before the old one goes.
    struct Reporter: ViewModifier {
        let presence: NotesTabPresence
        @State private var id = UUID()

        func body(content: Content) -> some View {
            content
                .onAppear { presence.appeared(id) }
                .onDisappear { presence.disappeared(id) }
        }
    }
}

/// Hides the enclosing tab bar through UIKit while `hidden` is true, and brings it back when `hidden`
/// turns false or the host leaves the screen.
///
/// `.toolbar(.hidden, for: .tabBar)` toggled on a view that is already on screen can leave the floating
/// tab bar drawn over content that is already laid out as if it were gone, cutting off bottom-pinned
/// toolbars (e.g. the note editor's formatting bar while the keyboard is down).
struct TabBarHiddenEnforcer: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.wantsHidden = hidden
    }

    final class Controller: UIViewController {
        var wantsHidden = false {
            didSet {
                guard wantsHidden != oldValue else { return }
                apply(animated: true)
            }
        }

        /// Set only while this host is the one keeping the tab bar hidden.
        private weak var hiddenTabBarController: UITabBarController?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            view.isOpaque = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply(animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            showTabBarIfHidden(animated: animated)
        }

        private func apply(animated: Bool) {
            guard wantsHidden else {
                showTabBarIfHidden(animated: animated)
                return
            }
            guard viewIfLoaded?.window != nil, let tabs = enclosingTabBarController, !tabs.isTabBarHidden else { return }
            tabs.setTabBarHidden(true, animated: animated)
            hiddenTabBarController = tabs
        }

        private func showTabBarIfHidden(animated: Bool) {
            guard let tabs = hiddenTabBarController else { return }
            hiddenTabBarController = nil
            if tabs.isTabBarHidden {
                tabs.setTabBarHidden(false, animated: animated)
            }
        }

        private var enclosingTabBarController: UITabBarController? {
            if let tabBarController { return tabBarController }
            var responder: UIResponder? = view
            while let current = responder {
                if let tabs = current as? UITabBarController { return tabs }
                responder = current.next
            }
            return nil
        }
    }
}

#Preview {
    MainTabView()
        .environment(AppState())
        .modelContainer(PersistenceManager.shared.container)
}
