import SwiftUI

/// All reminders (Trilium v0.109's list of reminders): overdue, upcoming, dismissed and switched off, with search. Opened
/// from the notification list.
struct RemindersView: View {
    /// Opens a note where the notification list does; nil lets this screen push it.
    var openNote: ((_ noteId: String, _ title: String) -> Void)?

    @Environment(AppState.self) private var appState
    @State private var model: RemindersListModel?

    var body: some View {
        Group {
            if let model {
                RemindersList(model: model, openNote: openNote)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(String(localized: "Reminders", comment: "Reminders list title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { if model == nil { model = RemindersListModel(appState: appState) } }
    }
}

private struct RemindersList: View {
    @Bindable var model: RemindersListModel
    let openNote: ((String, String) -> Void)?

    @Environment(AppState.self) private var appState
    @State private var openedEntry: ReminderListEntry?
    @State private var snoozed: ReminderListEntry?
    @State private var rescheduleRequest: ReminderRescheduleRequest?
    @State private var markCard: ReminderMarkOffer.Card?
    @State private var deleted: ReminderListEntry?
    @State private var edited: ReminderListEntry?

    /// What the list is read again for: another search, a change on the server, a new connection.
    private struct LoadKey: Equatable {
        let search: String
        let revision: Int
        let listRevision: Int
        let isOnline: Bool
    }

    private var store: NotificationCenterStore { appState.notificationCenter }

    var body: some View {
        List {
            notices
            ForEach(model.sections, id: \.status) { status, page in
                Section {
                    ForEach(page.entries) { row($0) }
                    if page.hasMore { moreRow(status) }
                } header: {
                    Text(verbatim: "\(status.title) (\((model.counts[status.rawValue] ?? page.entries.count).formatted()))")
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay { emptyState }
        .searchable(text: $model.search, prompt: Text(String(localized: "Search Reminders", comment: "Reminders list: search field")))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { filterMenu }
        }
        .refreshable { await model.load() }
        .task(id: LoadKey(
            search: model.search, revision: store.remindersRevision, listRevision: store.revision, isOnline: appState.isOnline
        )) {
            // The search waits for the last key; the WebSocket's messages arrive in bursts.
            if model.hasLoaded { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await model.load()
        }
        .modifier(RemindersListSheets(
            model: model, snoozed: $snoozed, rescheduleRequest: $rescheduleRequest, markCard: $markCard, deleted: $deleted, edited: $edited
        ))
        .navigationDestination(item: $openedEntry) { entry in
            NoteDetailView(noteId: entry.noteId, title: model.title(of: entry), startInEditMode: false)
        }
    }

    // MARK: - Around the list

    @ViewBuilder
    private var notices: some View {
        if model.isShowingSavedList {
            notice(
                appState.isOnline ? model.loadError ?? "" : String(localized: "Offline — showing the last list", comment: "Notifications: offline, the saved list is shown"),
                "wifi.slash"
            )
        }
        if model.isCategoryOff {
            notice(String(localized: "Reminder notifications are off. The list still shows the reminders.", comment: "Reminders list: the category is switched off (Trilium's wording)"), "bell.slash")
        }
        if let zone = model.zone, zone.secondsFromGMT() != TimeZone.current.secondsFromGMT() {
            notice(
                String(
                    format: String(localized: "Times are in %@, the reminder time zone.", comment: "Reminder form: the reminder time zone differs from the device's; %@ is a time zone name"),
                    zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
                ),
                "globe"
            )
        }
    }

    @ViewBuilder
    private func notice(_ text: String, _ symbol: String) -> some View {
        if !text.isEmpty {
            Label(text, systemImage: symbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.hasLoaded, model.loadError == nil {
            ProgressView()
        } else if model.sections.isEmpty {
            if let error = model.loadError, !model.isShowingSavedList {
                ContentUnavailableView {
                    Label(error, systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(String(localized: "Try Again", comment: "Retry button")) { Task { await model.load() } }
                }
            } else if !model.search.isEmpty {
                ContentUnavailableView.search(text: model.search)
            } else if model.zone == nil, appState.isOnline {
                ContentUnavailableView(
                    String(localized: "No Reminder Time Zone", comment: "Reminders list: empty because the server has no time zone for reminders"),
                    systemImage: "globe",
                    description: Text(String(localized: "Set a time zone for reminders in Settings → Notifications to see them.", comment: "Reminders list: the server has no time zone for reminders"))
                )
            } else {
                ContentUnavailableView(String(localized: "No Reminders", comment: "Reminders list: empty"), systemImage: "alarm")
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker(String(localized: "Show", comment: "Reminders list: which reminders to show"), selection: $model.filter) {
                Text(String(localized: "All", comment: "Reminders list: every status")).tag(RemindersListModel.Status?.none)
                ForEach(RemindersListModel.Status.allCases) { status in
                    Text(status.title).tag(Optional(status))
                }
            }
        } label: {
            Image(systemName: model.filter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(String(localized: "Filter", comment: "Accessibility: filter menu"))
        .accessibilityValue(model.filter?.title ?? "")
    }

    private func moreRow(_ status: RemindersListModel.Status) -> some View {
        Button {
            Task { await model.loadMore(status) }
        } label: {
            HStack {
                Spacer()
                if model.loadingMore.contains(status) {
                    ProgressView()
                } else {
                    Text(String(localized: "Show More", comment: "Notifications: load the next page (Trilium's wording)"))
                }
                Spacer()
            }
        }
        .disabled(!appState.isOnline)
    }

    // MARK: - Rows

    private func row(_ entry: ReminderListEntry) -> some View {
        Button { open(entry) } label: {
            ReminderListRow(entry: entry, title: model.title(of: entry), info: model.titles[entry.noteId])
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            if entry.card != nil { dismissButton(entry).tint(.blue) }
        }
        .swipeActions(edge: .trailing) {
            deleteButton(entry).tint(.red)
        }
        .contextMenu {
            Button { open(entry) } label: {
                Label(String(localized: "Open Note", comment: "Open a note"), systemImage: "doc.text")
            }
            if entry.card != nil {
                Section {
                    dismissButton(entry)
                    Button { snoozed = entry } label: {
                        Label(String(localized: "Snooze…", comment: "Reminders list: snooze a reminder (Trilium's wording)"), systemImage: "zzz")
                    }
                    if let card = entry.markCard {
                        Button { markCard = card } label: {
                            Label(ReminderCardButtons.markCaption, systemImage: "checkmark.square")
                        }
                    }
                }
                .disabled(!appState.isOnline)
            }
            Section {
                Button { edited = entry } label: {
                    Label(String(localized: "Edit Reminders…", comment: "Reminders list: change the reminders of the note"), systemImage: "pencil")
                }
                deleteButton(entry)
            }
            .disabled(!appState.isOnline)
        }
    }

    private func dismissButton(_ entry: ReminderListEntry) -> some View {
        Button { dismiss(entry) } label: {
            Label(String(localized: "Dismiss", comment: "Reminder card: dismiss button (Trilium's wording)"), systemImage: "checkmark")
        }
    }

    private func deleteButton(_ entry: ReminderListEntry) -> some View {
        // No destructive role: a swipe with it takes the row away before the question is answered.
        Button { deleted = entry } label: {
            Label(String(localized: "Delete…", comment: "Delete, after a question"), systemImage: "trash")
        }
    }

    private func open(_ entry: ReminderListEntry) {
        if let openNote {
            openNote(entry.noteId, model.title(of: entry))
        } else {
            openedEntry = entry
        }
    }

    private func dismiss(_ entry: ReminderListEntry) {
        guard let card = entry.card else { return }
        Task {
            do {
                if let request = try await store.dismissReminder(card) {
                    rescheduleRequest = request
                } else {
                    await model.load()
                }
            } catch {
                model.errorMessage = ReminderSnoozeSheet.message(for: error)
                await model.load()
            }
        }
    }
}

/// The sheets and alerts of the list, apart from its body.
private struct RemindersListSheets: ViewModifier {
    @Bindable var model: RemindersListModel
    @Binding var snoozed: ReminderListEntry?
    @Binding var rescheduleRequest: ReminderRescheduleRequest?
    @Binding var markCard: ReminderMarkOffer.Card?
    @Binding var deleted: ReminderListEntry?
    @Binding var edited: ReminderListEntry?

    @Environment(AppState.self) private var appState

    private var store: NotificationCenterStore { appState.notificationCenter }

    func body(content: Content) -> some View {
        content
            .sheet(item: $snoozed) { entry in
                if let card = entry.card {
                    ReminderSnoozeSheet(
                        loadPrompt: { try await store.reminderPrompt(for: card) },
                        snooze: { try await store.snoozeReminder(card, duration: $0) }
                    )
                }
            }
            .sheet(item: $rescheduleRequest) { request in
                ReminderRescheduleSheet(request: request) { try await store.dismissReminder(request, movingTo: $0) }
            }
            .sheet(item: $markCard) { ReminderMarkSheet(card: $0) }
            .sheet(item: $edited) { entry in
                NoteRemindersSheet(noteId: entry.noteId, title: model.title(of: entry), attributeId: entry.attributeId)
            }
            .alert(
                deleted.map { String(localized: "Delete Reminder of “\(model.title(of: $0))”?", comment: "Reminders list: confirm deleting; the note's title") } ?? "",
                isPresented: Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } }), presenting: deleted
            ) { entry in
                Button(String(localized: "Delete", comment: "Delete"), role: .destructive) { Task { await model.remove(entry) } }
                Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {}
            } message: { entry in
                let details = [entry.datesText, entry.reminder.description?.nilIfEmpty].compactMap { $0 }.joined(separator: " • ")
                if entry.reminder.recurrence == nil {
                    Text(details)
                } else {
                    Text(details + "\n" + String(localized: "It repeats: all its dates are deleted.", comment: "Reminders list: deleting a repeating reminder"))
                }
            }
            .alert(
                String(localized: "Error", comment: "Generic error alert title"),
                isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
            ) {
                Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }
}

/// One reminder: its note, the dates of the occurrence, its description and what sets it apart.
private struct ReminderListRow: View {
    let entry: ReminderListEntry
    let title: String
    let info: NotificationNoteInfo?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NoteIconView(iconClass: info?.iconClass, fallbackNoteType: info?.noteType ?? .text, size: .regular, foregroundStyle: .secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(2)
                Text(entry.datesText)
                    .font(.subheadline)
                    .foregroundStyle(entry.status == RemindersListModel.Status.overdue.rawValue ? Color.red : .secondary)
                if let description = entry.reminder.description?.nilIfEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                let facts = facts
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var facts: [String] {
        let reminder = entry.reminder
        var facts: [String] = []
        if reminder.isDueDate { facts.append(String(localized: "Due Date", comment: "The due date of a task")) }
        if entry.hasBothNotifications == true {
            facts.append(reminder.isAboutEnd
                ? String(localized: "End", comment: "Reminder form: the notification about the end")
                : String(localized: "Start", comment: "Reminder form: the notification about the start"))
        }
        if let until = entry.snoozedUntil.flatMap(TriliumNotificationConstants.parseDate) {
            let text = until.formatted(date: .abbreviated, time: .shortened)
            facts.append(String(localized: "Snoozed until \(text)", comment: "Reminders list: when a snooze ends (Trilium's wording)"))
        }
        if let rule = reminder.recurrence.flatMap(ReminderRepeat.parse) { facts.append(RepeatRuleSection.summary(rule)) }
        switch reminder.priorityLevel {
        case "high": facts.append(String(localized: "High Priority", comment: "Priority of a task or reminder"))
        case "low": facts.append(String(localized: "Low Priority", comment: "Priority of a task or reminder"))
        default: break
        }
        return facts
    }
}
