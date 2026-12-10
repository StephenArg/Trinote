import SwiftUI

/// Snooze on a reminder card: the reminder's own delay first, a few common ones, or any delay Trilium reads.
struct ReminderSnoozeSheet: View {
    let loadPrompt: () async throws -> ReminderPromptInfo
    let snooze: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var prompt: ReminderPromptInfo?
    @State private var custom = ""
    @State private var error: String?
    @State private var isSending = false

    private static let presets = ["5m", "15m", "1h", "1d"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let ownDelay = prompt.flatMap({ ReminderDuration.parse($0.snooze, kind: .snooze) }) {
                        delayButton(ownDelay.serverText, label: ownDelay.displayText, detail: String(localized: "This reminder’s delay", comment: "Snooze sheet: the delay the reminder itself asks for"))
                    }
                    ForEach(Self.presets, id: \.self) { preset in
                        if let duration = ReminderDuration.parse(preset, kind: .snooze),
                           duration.serverText != prompt.flatMap({ ReminderDuration.parse($0.snooze, kind: .snooze) })?.serverText {
                            delayButton(preset, label: duration.displayText, detail: nil)
                        }
                    }
                } footer: {
                    Text(String(localized: "Snooze for how long? For example 10m, 1h 30m or 1d.", comment: "Snooze sheet: explanation (Trilium's wording)"))
                }
                Section {
                    HStack {
                        TextField(prompt?.snooze ?? "10m", text: $custom)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { send(custom) }
                        Button(String(localized: "Snooze", comment: "Reminder card: snooze button")) {
                            send(custom)
                        }
                        .disabled(ReminderDuration.parse(custom, kind: .snooze) == nil || isSending)
                    }
                } header: {
                    Text(String(localized: "Other Delay", comment: "Snooze sheet: section for typing a delay"))
                } footer: {
                    if !custom.trimmingCharacters(in: .whitespaces).isEmpty, ReminderDuration.parse(custom, kind: .snooze) == nil {
                        Text(String(localized: "Enter a delay such as 10m, 1h 30m or 1d.", comment: "Snooze refused: unreadable delay (Trilium's wording)"))
                            .foregroundStyle(.red)
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(String(localized: "Snooze Reminder", comment: "Snooze sheet title (Trilium's wording)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
                if isSending {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
            .task {
                do {
                    prompt = try await loadPrompt()
                } catch {
                    self.error = Self.message(for: error)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func delayButton(_ duration: String, label: String, detail: String?) -> some View {
        Button {
            send(duration)
        } label: {
            HStack {
                Text(label)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isSending)
    }

    private func send(_ text: String) {
        guard let duration = ReminderDuration.parse(text, kind: .snooze), !isSending else { return }
        isSending = true
        error = nil
        Task {
            defer { isSending = false }
            do {
                try await snooze(duration.serverText)
                dismiss()
            } catch {
                self.error = Self.message(for: error)
            }
        }
    }

    static func message(for error: Error) -> String {
        if let refusal = error as? TriliumNotificationAPIError {
            return refusal.localizedDescription
        }
        if case .networkUnavailable = APIError.from(error) {
            return ReminderAnswerText.needsServer
        }
        return String(localized: "The reminder could not be answered.", comment: "Reminder answer failed (Trilium's wording)")
    }
}

/// After Dismiss, for a reminder that asks for one: a new date (and time) to move it, or its calendar entry, to.
/// Closing leaves the reminder dismissed, as in Trilium.
struct ReminderRescheduleSheet: View {
    let reschedule: ReminderDismissResponse.Reschedule
    let send: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var hasTime: Bool
    @State private var error: String?
    @State private var isSending = false

    init(reschedule: ReminderDismissResponse.Reschedule, send: @escaping (String) async throws -> Void) {
        self.reschedule = reschedule
        self.send = send
        let parsed = ReminderStart.parse(reschedule.start)
        _date = State(initialValue: parsed?.date ?? .now)
        _hasTime = State(initialValue: parsed?.hasTime ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        String(localized: "Date", comment: "Reschedule sheet: date picker"),
                        selection: $date,
                        displayedComponents: hasTime ? [.date, .hourAndMinute] : [.date]
                    )
                    Toggle(String(localized: "Time", comment: "Reschedule sheet: the reminder has a time of day"), isOn: $hasTime)
                } header: {
                    Text(reschedule.isEntryDate
                        ? String(localized: "Move this calendar entry and the reminders that use its date to:", comment: "Reschedule sheet (Trilium's wording)")
                        : String(localized: "Move this reminder to:", comment: "Reschedule sheet (Trilium's wording)"))
                        .textCase(nil)
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(String(localized: "Reschedule Reminder", comment: "Reschedule sheet title (Trilium's wording)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Not Now", comment: "Reschedule sheet: close and leave the reminder dismissed")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button(String(localized: "Move", comment: "Reschedule sheet: move the reminder to the date")) { submit() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func submit() {
        isSending = true
        error = nil
        let start = ReminderStart.text(for: date, hasTime: hasTime)
        Task {
            defer { isSending = false }
            do {
                try await send(start)
                dismiss()
            } catch {
                // A passed or unwritable date keeps the sheet open for another one.
                self.error = ReminderSnoozeSheet.message(for: error)
            }
        }
    }
}

/// The Snooze and Dismiss buttons of a reminder card.
struct ReminderCardButtons: View {
    let item: TriliumNotificationItem
    let isOnline: Bool
    let isAnswering: Bool
    let onSnooze: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: onSnooze) {
                    Label(caption(for: "snooze") ?? String(localized: "Snooze", comment: "Reminder card: snooze button"), systemImage: "zzz")
                }
                Button(action: onDismiss) {
                    Label(caption(for: "dismiss") ?? String(localized: "Dismiss", comment: "Reminder card: dismiss button (Trilium's wording)"), systemImage: "checkmark")
                }
                if isAnswering {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!isOnline || isAnswering)
            if !isOnline {
                Text(ReminderAnswerText.needsServer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
    }

    private func caption(for actionId: String) -> String? {
        item.actions?.first { $0.id == actionId }?.caption?.nilIfEmpty
    }
}

enum ReminderAnswerText {
    static var needsServer: String {
        String(localized: "Snooze and Dismiss need a connection to the server.", comment: "Reminder card: answers need the server")
    }
}
