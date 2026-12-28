import SwiftUI
import UIKit

/// Trilium's notification list (sync 42+): transients with their progress on top, then the cards, newest first.
/// The list is the server's, kept on the device so it still shows offline; answers made offline wait in
/// `NotificationActionQueue`.
struct NotificationPanelView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.noteWorkspace) private var noteWorkspace
    @Environment(\.opensNotesOnNotesTab) private var opensNotesOnNotesTab
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    /// Titles of the notes the cards name (their own and the scripts that raised them), from the cache.
    @State private var noteInfo: [String: NotificationNoteInfo] = [:]
    @State private var openedNoteId: String?
    @State private var dismissAnywayItem: TriliumNotificationItem?
    // Reminder cards.
    @State private var snoozeItem: TriliumNotificationItem?
    @State private var markCard: ReminderMarkOffer.Card?
    @State private var rescheduleRequest: ReminderRescheduleRequest?
    @State private var answeringIds: Set<String> = []
    @State private var reminderError: String?
    @State private var answerError: String?

    private var store: NotificationCenterStore { appState.notificationCenter }

    var body: some View {
        List {
            statusSection
            if !store.transients.isEmpty {
                Section {
                    ForEach(store.transients) { transient in
                        TransientNotificationRow(
                            transient: transient,
                            isSessionOpen: appState.protectedSessionActive,
                            isOnline: appState.isOnline,
                            openReleaseNotes: { openURL(TriliumNotificationConstants.releasesPage) },
                            skipVersion: { version in skipUpdate(version) }
                        )
                    }
                }
            }
            if store.items.isEmpty {
                if store.transients.isEmpty {
                    emptyRow
                }
            } else {
                Section {
                    ForEach(store.items, id: \.listId) { item in
                        card(for: item)
                    }
                    if store.nextCursor != nil {
                        showMoreRow
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(String(localized: "Notifications", comment: "Main tab: Trilium's notification list"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .refreshable { await appState.refreshNotifications() }
        .task {
            if appState.isOnline { store.scheduleRefresh(after: 0) }
        }
        .task(id: noteLookupKey) { loadNoteInfo() }
        .navigationDestination(item: $openedNoteId) { noteId in
            NoteDetailView(noteId: noteId, title: noteInfo[noteId]?.title ?? "", startInEditMode: false)
        }
        .alert(
            String(localized: "Dismiss Anyway?", comment: "Notifications: confirm dismissing a notification that waits for its script"),
            isPresented: Binding(get: { dismissAnywayItem != nil }, set: { if !$0 { dismissAnywayItem = nil } }),
            presenting: dismissAnywayItem
        ) { item in
            Button(String(localized: "Dismiss Anyway", comment: "Notifications: dismiss a notification that waits for its script (Trilium's wording)"), role: .destructive) {
                Task { await store.dismiss([item], force: true) }
            }
            Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {}
        } message: { _ in
            Text(String(localized: "This notification waits for an action of the script that raised it. Dismiss it anyway?", comment: "Notifications: Dismiss Anyway confirmation (Trilium's wording)"))
        }
        .sheet(item: $snoozeItem) { item in
            ReminderSnoozeSheet(
                loadPrompt: { try await store.reminderPrompt(for: item) },
                snooze: { duration in try await store.snoozeReminder(item, duration: duration) }
            )
        }
        .sheet(item: $markCard) { ReminderMarkSheet(card: $0) }
        .sheet(item: $rescheduleRequest) { request in
            ReminderRescheduleSheet(request: request) { start in
                try await store.dismissReminder(request, movingTo: start)
            }
        }
        .alert(
            String(localized: "Couldn’t Answer the Reminder", comment: "Reminder card: answer failed alert title"),
            isPresented: Binding(get: { reminderError != nil }, set: { if !$0 { reminderError = nil } }),
            actions: { Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {} },
            message: { Text(reminderError ?? "") }
        )
        .alert(
            String(localized: "Error", comment: "Generic error alert title"),
            isPresented: Binding(get: { answerError != nil }, set: { if !$0 { answerError = nil } }),
            actions: { Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {} },
            message: { Text(answerError ?? "") }
        )
    }

    /// Skip This Version on the notice of a new Trilium release: the server takes the notice away on every device.
    private func skipUpdate(_ version: String) {
        guard let client = appState.client else { return }
        Task {
            do {
                try await client.updateOptions([NotificationOptions.skippedUpdateName: version])
                store.scheduleRefresh(after: 0)
            } catch {
                answerError = APIError.from(error).localizedDescription
            }
        }
    }

    private func dismissReminder(_ item: TriliumNotificationItem) {
        guard answeringIds.insert(item.listId).inserted else { return }
        Task {
            defer { answeringIds.remove(item.listId) }
            do {
                if let request = try await store.dismissReminder(item.ref) {
                    rescheduleRequest = request
                }
            } catch {
                reminderError = ReminderSnoozeSheet.message(for: error)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var statusSection: some View {
        let budgetNotices = (store.counts?.dailyBudgetReached ?? []).map(budgetNotice(for:))
        if store.isShowingSavedList, !appState.isOnline {
            Label(
                String(localized: "Offline — showing the last list", comment: "Notifications: offline, the saved list is shown"),
                systemImage: "wifi.slash"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else if let error = store.lastError, appState.isOnline {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        ForEach(budgetNotices, id: \.self) { notice in
            Label(notice, systemImage: "gauge.with.dots.needle.100percent")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyRow: some View {
        HStack {
            Spacer()
            VStack(spacing: 8) {
                if store.isRefreshing, store.lastRefreshed == nil, !store.isShowingSavedList {
                    ProgressView()
                } else {
                    Image(systemName: "bell")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text(String(localized: "No notifications", comment: "Notifications: empty list (Trilium's wording)"))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 32)
            Spacer()
        }
        .listRowBackground(Color.clear)
    }

    private var showMoreRow: some View {
        Button {
            Task { await store.loadMore() }
        } label: {
            HStack {
                Spacer()
                if store.isLoadingMore {
                    ProgressView()
                } else {
                    Text(String(localized: "Show More", comment: "Notifications: load the next page (Trilium's wording)"))
                }
                Spacer()
            }
        }
        .disabled(store.isLoadingMore || !appState.isOnline)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if appState.serverIsV0109 {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    // Where this list doesn't push notes itself, neither does the list of reminders.
                    RemindersView(openNote: noteWorkspace != nil || opensNotesOnNotesTab ? { openNote($0, title: $1) } : nil)
                } label: {
                    Image(systemName: "alarm")
                }
                .accessibilityLabel(String(localized: "Reminders", comment: "Reminders list title"))
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    Task { await store.markAllRead() }
                } label: {
                    Label(String(localized: "Mark All as Read", comment: "Notifications menu (Trilium's wording)"), systemImage: "checkmark.circle")
                }
                .disabled(!store.hasUnread)
                Button(role: .destructive) {
                    Task { await store.clearAll() }
                } label: {
                    Label(String(localized: "Clear All", comment: "Notifications menu: remove every card that can be removed (Trilium's wording)"), systemImage: "trash")
                }
                .disabled(!store.hasStandardItems)
                Divider()
                Toggle(isOn: Binding(get: { store.isSilent }, set: { store.setSilent($0) })) {
                    Label(String(localized: "Silent", comment: "Notifications: silent mode (no banners on this device)"), systemImage: "bell.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(String(localized: "More", comment: "Accessibility: overflow menu button"))
        }
    }

    // MARK: - Cards

    private func card(for item: TriliumNotificationItem) -> some View {
        let text = shownText(for: item)
        return NotificationCardRow(
            item: item,
            text: text,
            sourceLine: sourceLine(for: item),
            note: item.noteId.flatMap { noteInfo[$0] },
            canRunHandler: canRunHandler(item),
            isOnline: appState.isOnline,
            isAnswering: answeringIds.contains(item.listId),
            onDismissAnyway: { dismissAnywayItem = item },
            onSnooze: { snoozeItem = item },
            onDismissReminder: { dismissReminder(item) },
            onMark: ReminderMarkOffer.Card(item).map { card in { markCard = card } }
        )
        .contentShape(Rectangle())
        .onTapGesture { open(item) }
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .leading) {
            if item.isUnread {
                Button {
                    Task { await store.markRead([item]) }
                } label: {
                    Label(String(localized: "Mark as Read", comment: "Notifications: mark one card read (Trilium's wording)"), systemImage: "checkmark")
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing) {
            // Both delete the card: a red trash can, as in Mail.
            if item.isStandard {
                Button(role: .destructive) {
                    Task { await store.dismiss([item], force: false) }
                } label: {
                    Label(String(localized: "Remove", comment: "Notifications: remove a card (Trilium's wording)"), systemImage: "trash")
                }
                .tint(.red)
            } else {
                Button {
                    dismissAnywayItem = item
                } label: {
                    Label(String(localized: "Dismiss Anyway", comment: "Notifications: dismiss a notification that waits for its script (Trilium's wording)"), systemImage: "trash")
                }
                .tint(.red)
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = text.copyText
            } label: {
                Label(String(localized: "Copy Notification Message", comment: "Notifications context menu (Trilium's wording)"), systemImage: "doc.on.doc")
            }
            if item.isUnread {
                Button {
                    Task { await store.markRead([item]) }
                } label: {
                    Label(String(localized: "Mark as Read", comment: "Notifications: mark one card read (Trilium's wording)"), systemImage: "checkmark")
                }
            }
            if item.isStandard {
                Button(role: .destructive) {
                    Task { await store.dismiss([item], force: false) }
                } label: {
                    Label(String(localized: "Remove", comment: "Notifications: remove a card (Trilium's wording)"), systemImage: "trash")
                }
            } else {
                Button(role: .destructive) {
                    dismissAnywayItem = item
                } label: {
                    Label(String(localized: "Dismiss Anyway", comment: "Notifications: dismiss a notification that waits for its script (Trilium's wording)"), systemImage: "xmark")
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.5) { isVisible in
            seenTracker.visibilityChanged(item: item, isVisible: isVisible, store: store)
        }
    }

    @State private var seenTracker = NotificationSeenTracker()

    private func shownText(for item: TriliumNotificationItem) -> NotificationText {
        let info = item.noteId.flatMap { noteInfo[$0] }
        let isSessionOpen = appState.protectedSessionActive
        // A protected note's title reads only inside the protected session.
        let noteTitle = info.flatMap { !$0.isProtected || isSessionOpen ? $0.title : nil }
        return NotificationText.read(
            item,
            noteTitle: noteTitle,
            isNoteProtected: info?.isProtected,
            isSessionOpen: isSessionOpen,
            scope: .panel
        )
    }

    /// Trinote answers reminder cards itself; a persistent card any other handler owns gets Dismiss Anyway, as in
    /// Trilium when the handler isn't loaded.
    private func canRunHandler(_ item: TriliumNotificationItem) -> Bool {
        item.isReminderCard
    }

    private func sourceLine(for item: TriliumNotificationItem) -> String? {
        NotificationSource.line(producer: item.producer, etapiTokenName: item.etapiTokenName) { noteId in
            noteInfo[noteId]?.title
        }
    }

    private func budgetNotice(for producer: String) -> String {
        NotificationSource.budgetNotice(producer: producer) { noteId in noteInfo[noteId]?.title }
    }

    // MARK: - Opening

    private func open(_ item: TriliumNotificationItem) {
        // A reminder card waits for Snooze or Dismiss: opening its note leaves it unread.
        if !item.isReminderCard, item.isUnread {
            Task { await store.markRead([item]) }
        }
        if !item.isReminderCard, let link = item.link?.nilIfEmpty {
            if let noteId = NotificationSource.noteId(fromLink: link) {
                openNote(noteId)
            } else if let url = URL(string: link) {
                ExternalLink.open(url)
            }
            return
        }
        if let noteId = item.noteId?.nilIfEmpty {
            openNote(noteId)
        }
    }

    private func openNote(_ noteId: String) {
        openNote(noteId, title: noteInfo[noteId]?.title ?? "")
    }

    private func openNote(_ noteId: String, title: String) {
        if let noteWorkspace {
            noteWorkspace.open(NoteRoute(noteId: noteId, title: title))
            dismiss()
        } else if opensNotesOnNotesTab {
            appState.pendingExternalOpen = .note(NoteNavItem(noteId: noteId, title: title))
        } else {
            openedNoteId = noteId
        }
    }

    // MARK: - Note titles

    private var noteLookupKey: String {
        let ids = store.items.flatMap { [$0.noteId, NotificationSource.scriptNoteId(producer: $0.producer)] }
            + store.transients.map(\.noteId)
            + (store.counts?.dailyBudgetReached ?? []).map { NotificationSource.scriptNoteId(producer: $0) }
        return Set(ids.compactMap { $0 }).sorted().joined(separator: ",")
    }

    private func loadNoteInfo() {
        guard let profileId = appState.activeProfile?.id else { return }
        noteInfo = NotificationNoteInfo.cached(ids: noteLookupKey.split(separator: ",").map(String.init), profileId: profileId)
    }
}

/// A Dismiss that waits for the new date its reminder asks for.
struct ReminderRescheduleRequest: Identifiable, Equatable {
    let id = UUID()
    let ref: TriliumNotificationRef
    /// The date to move from, `YYYY-MM-DD` or `YYYY-MM-DD HH:mm`.
    let start: String
    let isEntryDate: Bool
    let isDueDate: Bool

    /// Nil for a reminder that is dismissed without a date.
    init?(ref: TriliumNotificationRef, prompt: ReminderPromptInfo) {
        // Builds of Trilium from before the release of v0.109 name no start here.
        guard prompt.asksForReschedule else { return nil }
        self.ref = ref
        start = prompt.start ?? ReminderStart.text(for: .now, hasTime: false)
        isEntryDate = prompt.isEntryDate
        isDueDate = prompt.reminderClass == TriliumNotificationConstants.dueReminderClass
    }
}

struct NotificationNoteInfo: Equatable {
    let title: String
    let isProtected: Bool
    /// The note's own icon (`#iconClass`, also through a template), and its type for the default icon.
    var iconClass: String?
    var noteType: NoteType?

    /// Those of `ids` that are on this device.
    @MainActor
    static func cached(ids: [String], profileId: String) -> [String: NotificationNoteInfo] {
        guard !ids.isEmpty, let notes = try? PersistenceManager.shared.fetchCachedNotes(ids: ids, serverProfileId: profileId) else { return [:] }
        return notes.mapValues {
            NotificationNoteInfo(
                title: $0.title,
                isProtected: $0.isProtected,
                iconClass: PersistenceManager.shared.cachedEffectiveNoteIconClass(noteId: $0.noteId, serverProfileId: profileId),
                noteType: $0.parsedType
            )
        }
    }
}

/// Marks a card seen once at least half of it has been on screen for a second while Trinote is in front, as
/// Trilium's panel does.
@MainActor
final class NotificationSeenTracker {
    private var timers: [String: Task<Void, Never>] = [:]

    func visibilityChanged(item: TriliumNotificationItem, isVisible: Bool, store: NotificationCenterStore) {
        timers[item.listId]?.cancel()
        timers[item.listId] = nil
        guard isVisible, item.isPending else { return }
        timers[item.listId] = Task { [weak self, weak store] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.timers[item.listId] = nil
            guard UIApplication.shared.applicationState == .active else { return }
            store?.noteSeen(item)
        }
    }
}

// MARK: - Rows

private struct NotificationCardRow: View {
    let item: TriliumNotificationItem
    let text: NotificationText
    let sourceLine: String?
    /// The card's note, when this device has it: its icon stands in for a card without one.
    let note: NotificationNoteInfo?
    let canRunHandler: Bool
    let isOnline: Bool
    let isAnswering: Bool
    let onDismissAnyway: () -> Void
    let onSnooze: () -> Void
    let onDismissReminder: () -> Void
    let onMark: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NotificationIconView(
                iconClass: item.icon,
                category: item.category,
                attentionLevel: item.attentionLevel,
                noteIconClass: note?.iconClass,
                noteType: note?.noteType
            )
                .frame(width: 28, height: 28)
                .overlay(alignment: .topLeading) {
                    if item.isUnread {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                            .offset(x: -8, y: -2)
                            .accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(text.title)
                        .font(.subheadline.weight(item.isUnread ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                    Spacer(minLength: 4)
                    if let date = item.raisedDate {
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    }
                }
                if let description = text.description?.nilIfEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(8)
                }
                if text.isPrivateTextHidden {
                    Text(NotificationText.protectedSessionHint)
                        .font(.footnote)
                        .italic()
                        .foregroundStyle(.secondary)
                }
                if let progress = item.progress {
                    NotificationProgressView(progress: progress, label: item.progressLabel)
                }
                Text(infoLine)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                if item.isReminderCard {
                    ReminderCardButtons(
                        item: item,
                        isOnline: isOnline,
                        isAnswering: isAnswering,
                        onSnooze: onSnooze,
                        onDismiss: onDismissReminder,
                        onMark: onMark
                    )
                } else if item.isPersistent, !canRunHandler {
                    Button(role: .destructive, action: onDismissAnyway) {
                        Text(String(localized: "Dismiss Anyway", comment: "Notifications: dismiss a notification that waits for its script (Trilium's wording)"))
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isUnread ? String(localized: "Unread", comment: "Accessibility: the bell has unread notifications") : "")
        // The combined element hides the buttons inside, so they are offered as actions too.
        .accessibilityActions {
            if item.isReminderCard, isOnline, !isAnswering {
                Button(String(localized: "Snooze", comment: "Reminder card: snooze button"), action: onSnooze)
                Button(String(localized: "Dismiss", comment: "Reminder card: dismiss button (Trilium's wording)"), action: onDismissReminder)
                if let onMark { Button(ReminderCardButtons.markCaption, action: onMark) }
            } else if item.isPersistent, !canRunHandler {
                Button(String(localized: "Dismiss Anyway", comment: "Notifications: dismiss a notification that waits for its script (Trilium's wording)"), action: onDismissAnyway)
            }
        }
    }

    private var infoLine: String {
        var parts: [String] = []
        if let date = item.raisedDate {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        parts.append(NotificationText.categoryTitle(item.category))
        if let sourceLine { parts.append(sourceLine) }
        return parts.joined(separator: " · ")
    }
}

private struct TransientNotificationRow: View {
    let transient: TriliumTransientNotification
    let isSessionOpen: Bool
    let isOnline: Bool
    let openReleaseNotes: () -> Void
    let skipVersion: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NotificationIconView(iconClass: transient.icon, category: "general", attentionLevel: "medium")
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(3)
                if let description = description?.nilIfEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
                if let progress = transient.progress {
                    NotificationProgressView(progress: progress, label: transient.progressLabel)
                }
                if transient.isSoftwareUpdate {
                    HStack(spacing: 8) {
                        Button(String(localized: "Release Notes", comment: "Notice of a new Trilium release: open its release notes"), action: openReleaseNotes)
                        if let version = transient.skippableVersion {
                            Button(String(localized: "Skip This Version", comment: "Notice of a new Trilium release: don't mention this release again")) { skipVersion(version) }
                                .disabled(!isOnline)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: transient.isSoftwareUpdate ? .contain : .combine)
    }

    private var title: String {
        (isSessionOpen ? transient.protectedTitle?.nilIfEmpty : nil)
            ?? transient.title?.nilIfEmpty
            ?? NotificationText.categoryTitle("general")
    }

    private var description: String? {
        (isSessionOpen ? transient.protectedDescription?.nilIfEmpty : nil) ?? transient.description
    }
}

/// A notification's progress bar: a share from 0 to 1, or a moving bar while the share isn't known (negative).
private struct NotificationProgressView: View {
    let progress: Double
    let label: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if progress < 0 {
                ProgressView()
                    .progressViewStyle(.linear)
            } else {
                ProgressView(value: min(progress, 1))
            }
            if let label = label?.nilIfEmpty {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A notification's icon: its own Boxicons class, else its category's (Trilium's `CATEGORY_ICONS`).
/// Trilium's rule: the card's own icon, else its note's icon (the note type's when the note has none of its own), else
/// the category's.
struct NotificationIconView: View {
    let iconClass: String?
    let category: String
    let attentionLevel: String
    /// The card's note, when this device has it.
    var noteIconClass: String?
    var noteType: NoteType?

    var body: some View {
        Group {
            if let iconClass, NoteIconView.isRenderable(iconClass) {
                NoteIconView(iconClass: iconClass, fallbackNoteType: .text, size: .regular, foregroundStyle: tint)
            } else if let noteType {
                NoteIconView(iconClass: noteIconClass, fallbackNoteType: noteType, size: .regular, foregroundStyle: tint)
            } else {
                Image(systemName: Self.categorySymbol(category))
                    .font(.body)
                    .foregroundStyle(tint)
            }
        }
        .accessibilityHidden(true)
    }

    private var tint: Color {
        attentionLevel == "high" ? .red : .secondary
    }

    /// SF Symbols standing in for Trilium's `bx-bell`, `bx-alarm`, `bx-shield-quarter` and `bx-download`.
    static func categorySymbol(_ category: String) -> String {
        switch category {
        case "reminder": "alarm"
        case "security": "checkmark.shield"
        case "softwareUpdate": "arrow.down.circle"
        default: "bell"
        }
    }
}

// MARK: - Sources and links

/// Who raised a notification, in Trilium's wording, and the note a `link` names.
enum NotificationSource {
    /// `script:<noteId>` → the script note.
    static func scriptNoteId(producer: String?) -> String? {
        guard let producer, producer.hasPrefix("script:") else { return nil }
        return String(producer.dropFirst("script:".count)).nilIfEmpty
    }

    /// "From the script <title>", "From a frontend script", "Via ETAPI: <name>"; none for Trilium's own producers.
    static func line(producer: String?, etapiTokenName: String?, noteTitle: (String) -> String?) -> String? {
        guard let producer else { return nil }
        if let noteId = scriptNoteId(producer: producer) {
            let title = noteTitle(noteId)?.nilIfEmpty ?? noteId
            return String(localized: "From the script \(title)", comment: "Notifications: source of a card raised by a backend script (Trilium's wording)")
        }
        if producer == "client" {
            return String(localized: "From a frontend script", comment: "Notifications: source of a card raised by a frontend script (Trilium's wording)")
        }
        if producer == "etapi" || producer.hasPrefix("etapi:") {
            if let name = etapiTokenName?.nilIfEmpty {
                return String(localized: "Via ETAPI: \(name)", comment: "Notifications: source of a card raised through ETAPI, with the token's name (Trilium's wording)")
            }
            return String(localized: "Via ETAPI", comment: "Notifications: source of a card raised through ETAPI (Trilium's wording)")
        }
        return nil
    }

    /// Trilium's notice for a producer that reached its daily limit of notifications.
    static func budgetNotice(producer: String, noteTitle: (String) -> String?) -> String {
        if let noteId = scriptNoteId(producer: producer) {
            let title = noteTitle(noteId)?.nilIfEmpty ?? noteId
            return String(localized: "The script \(title) reached its daily limit of notifications, so its new ones are dropped for now.", comment: "Notifications: a backend script reached its daily limit (Trilium's wording)")
        }
        if producer == "client" {
            return String(localized: "A frontend script reached its daily limit of notifications, so its new ones are dropped for now.", comment: "Notifications: a frontend script reached its daily limit (Trilium's wording)")
        }
        return String(localized: "An ETAPI client reached its daily limit of notifications, so its new ones are dropped for now.", comment: "Notifications: an ETAPI client reached its daily limit (Trilium's wording)")
    }

    /// The note of an in-app link (`#root/…/<id>`, `#<id>`, with or without `?…`); nil for an outside URL.
    static func noteId(fromLink link: String) -> String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        if let parsed = TriliumHashLinkNavigation.parse(href: trimmed), let noteId = parsed.noteId?.nilIfEmpty {
            return noteId
        }
        let path = trimmed.dropFirst().split(separator: "?").first.map(String.init) ?? ""
        guard let last = path.split(separator: "/").last.map(String.init),
              !last.isEmpty,
              last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        else { return nil }
        return last
    }
}
