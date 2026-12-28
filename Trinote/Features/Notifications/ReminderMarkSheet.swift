import SwiftUI

/// Mark as… on the card of a task's due date (Trilium v0.109+): the states of the task, each with what it does. A
/// choice the server refuses because the task or its notifications changed is offered again, worked out anew.
struct ReminderMarkSheet: View {
    let card: ReminderMarkOffer.Card

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var offer: ReminderMarkOffer?
    /// A choice was refused as out of date.
    @State private var hasChanged = false
    @State private var sending: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let offer {
                    Section {
                        ForEach(offer.choices) { row(for: $0, in: offer) }
                    } header: {
                        header(offer)
                    }
                    .disabled(sending != nil || error != nil)
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .overlay {
                if offer == nil, error == nil { ProgressView() }
            }
            .navigationTitle(String(localized: "Mark as", comment: "Title over the states a task can be marked with (Trilium's wording)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Rows

    private var zone: TimeZone? {
        appState.activeProfile.flatMap { NotificationOptions.cached(profileId: $0.id).timeZone }
    }

    private func header(_ offer: ReminderMarkOffer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(offer.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Text(TaskDateText.weekday(card.occurrence, today: offer.mark.day))
                .font(.subheadline)
            if hasChanged {
                Text(String(localized: "The choices changed. Choose again.", comment: "Mark as…: the task changed before the choice arrived (Trilium's wording)"))
            }
            if let other = offer.otherZone(zone) {
                Text(String(localized: "Times are in \(other.identifier).", comment: "Mark as…: the reminder time zone differs from the device's (Trilium's wording)"))
            }
        }
        .font(.footnote)
        .textCase(nil)
        .padding(.bottom, 6)
    }

    private func row(for choice: ReminderMarkOffer.Choice, in offer: ReminderMarkOffer) -> some View {
        Button {
            Task { await send(choice, in: offer) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                TaskStateBoxView(state: choice.state, size: 20)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.state.displayTitle)
                        .foregroundStyle(.primary)
                    ForEach(offer.lines(for: choice, zone: zone), id: \.self) { line in
                        Text(line)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if sending == choice.id {
                    ProgressView()
                        .controlSize(.small)
                } else if choice.state.name == offer.currentName {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(choice.state.name == offer.currentName ? .isSelected : [])
    }

    // MARK: - Asking and answering

    private static var gone: String {
        String(localized: "This notification is no longer current. Check the task.", comment: "Mark as…: the card was answered or replaced meanwhile (Trilium's wording)")
    }

    private func load() async {
        do {
            if let loaded = try await appState.notificationCenter.markOffer(for: card, states: appState.taskStates.states) {
                offer = loaded
            } else {
                error = Self.gone
                appState.notificationCenter.scheduleRefresh(after: 0)
            }
        } catch {
            self.error = ReminderSnoozeSheet.message(for: error)
        }
    }

    private func send(_ choice: ReminderMarkOffer.Choice, in offer: ReminderMarkOffer) async {
        guard sending == nil else { return }
        sending = choice.id
        defer { sending = nil }
        let store = appState.notificationCenter
        do {
            let undo = try await store.mark(offer.request(for: choice))
            dismiss()
            if let next = choice.plan.next {
                Self.offerUndo(offer: offer, next: next, undo: undo, zone: zone, store: store)
            }
        } catch let refusal as TriliumNotificationAPIError where refusal.isStale {
            await appState.refreshTaskStates()
            self.offer = nil
            await load()
            guard let reloaded = self.offer else { return }
            if reloaded.isSame(as: offer) {
                // The same question again would be refused again.
                error = ReminderSnoozeSheet.message(for: APIError.notFound(""))
            } else {
                hasChanged = true
            }
        } catch {
            // Without an answer the server may have carried it out: a card that still takes a state was not answered.
            do {
                let isWaiting = try await store.markOffer(for: card, states: offer.states) != nil
                self.error = isWaiting ? ReminderSnoozeSheet.message(for: error) : Self.gone
            } catch {
                self.error = String(localized: "Trilium could not confirm the answer. Check the task before you try again.", comment: "Mark as…: the connection was lost while answering (Trilium's wording)")
            }
        }
    }

    /// After a repeating task moved: its next date, with an Undo that restores the task but not the notification.
    private static func offerUndo(
        offer: ReminderMarkOffer, next: TaskPlanner.NextDate, undo: Data, zone: TimeZone?, store: NotificationCenterStore
    ) {
        var date = TaskDateText.weekday(next.localText, today: offer.mark.day)
        if let zone, TaskDateText.differs(next.localText, zone: zone) { date += " (\(zone.identifier))" }
        UndoNoticeCenter.shared.show(
            title: offer.title,
            message: String(localized: "Next: \(date). Undo restores the task, not the notification.", comment: "A repeating task moved from its notification; the date (Trilium's wording)")
        ) {
            do {
                try await store.undoMark(undo)
            } catch {
                let isStale = (error as? TriliumNotificationAPIError)?.isStale == true
                UndoNoticeCenter.shared.show(
                    title: offer.title,
                    message: isStale
                        ? String(localized: "The task changed again, so it was not restored.", comment: "Undo of Mark as… refused (Trilium's wording)")
                        : ReminderSnoozeSheet.message(for: error),
                    undo: nil
                )
            }
        }
    }
}
