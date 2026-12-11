import AppIntents
import SwiftUI

/// Settings → Shortcuts: where Trinote's Shortcuts actions are, how to put Add to Today's Journal on the Action
/// Button, and the journal captures still waiting on this device.
struct ShortcutsSettingsSection: View {
    @Environment(AppState.self) private var appState
    @State private var waitingCount = 0

    var body: some View {
        Section {
            ShortcutsLink()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            if waitingCount > 0 {
                NavigationLink {
                    WaitingJournalCapturesView()
                        .environment(appState)
                } label: {
                    LabeledContent(
                        String(localized: "Shortcuts text waiting", comment: "Settings → Shortcuts: text saved on the device by a Shortcut, not yet added"),
                        value: String(waitingCount)
                    )
                }
            }
        } header: {
            Text(String(localized: "Shortcuts", comment: "Settings section: Siri and Shortcuts actions"))
        } footer: {
            // Side effects sit on the footer, as in `AISettingsSection`: List draws a plain Section reliably.
            Text(String(
                localized: "Trinote's actions in the Shortcuts app: Add to Today's Journal (optionally in a workspace's own journal), Append to Note, Create Note and Open Today's Journal. To add to your journal with the Action Button, choose Settings → Action Button → Shortcut, then Add to Today's Journal.",
                comment: "Settings → Shortcuts footer (with Append to Note)"
            ))
            .task(id: appState.activeProfile?.id) {
                await reloadWaitingCount()
            }
            .onReceive(NotificationCenter.default.publisher(for: .trinoteJournalCapturesChanged).receive(on: RunLoop.main)) { _ in
                Task { await reloadWaitingCount() }
            }
        }
    }

    private func reloadWaitingCount() async {
        guard let profileId = appState.activeProfile?.id else {
            waitingCount = 0
            return
        }
        waitingCount = await JournalCaptureQueue.shared.count(profileId: profileId)
    }
}

/// The journal captures kept on this device: each is added to the journal day it was captured on once Trinote can
/// reach the server. They can be added now or deleted.
struct WaitingJournalCapturesView: View {
    @Environment(AppState.self) private var appState
    @State private var entries: [JournalCapture.Entry] = []
    /// Each capture's text, readable; missing for text sealed while protected notes are locked (`CaptureSeal`).
    @State private var readableTexts: [UUID: String] = [:]
    @State private var isAdding = false

    var body: some View {
        List {
            Section {
                if entries.isEmpty {
                    Text(String(localized: "Nothing is waiting.", comment: "Waiting journal captures: the list is empty"))
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        if let text = readableTexts[entry.id] {
                            Text(text)
                                .lineLimit(6)
                                .textSelection(.enabled)
                        } else {
                            Label(
                                String(localized: "Encrypted until you unlock protected notes", comment: "Waiting Shortcuts text: text for a protected note, sealed on the device until protected notes are unlocked"),
                                systemImage: "lock.fill"
                            )
                            .foregroundStyle(.secondary)
                        }
                        Text(Self.destination(of: entry) + " · " + entry.capturedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let lastError = entry.lastError {
                            Text(lastError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .onDelete(perform: delete)
            } footer: {
                Text(String(
                    localized: "Saved by Add to Today's Journal or Append to Note while the server couldn't be reached, the login had expired, or protected notes were locked. Journal text is added to the day it was captured on.",
                    comment: "Waiting Shortcuts text footer (with Append to Note)"
                ))
            }
        }
        .navigationTitle(String(localized: "Shortcuts text waiting", comment: "Settings → Shortcuts: text saved on the device by a Shortcut, not yet added"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isAdding {
                    ProgressView()
                } else {
                    Button(String(localized: "Add Now", comment: "Waiting journal captures: add them to the journal now")) {
                        Task { await addNow() }
                    }
                    .disabled(!appState.isOnline || entries.isEmpty)
                }
            }
        }
        .task { await reload() }
        .onChange(of: appState.protectedSessionActive) {
            // Sealed text reads once protected notes are unlocked, and hides again when they lock.
            Task { await reload() }
        }
    }

    /// Where the text goes: the note Append to Note picked, or the journal.
    static func destination(of entry: JournalCapture.Entry) -> String {
        if entry.targetNoteId != nil {
            return String(
                format: String(localized: "To “%@”", comment: "Waiting Shortcuts text: the note it will be appended to; %@ is its title"),
                locale: .current,
                entry.targetTitle ?? NoteItem.protectedTitlePlaceholder
            )
        }
        return String(localized: "To today's journal", comment: "Waiting Shortcuts text: it goes to the journal day it was captured on")
    }

    private func reload() async {
        guard let profileId = appState.activeProfile?.id else {
            entries = []
            return
        }
        let queue = JournalCaptureQueue.shared
        let pending = await queue.pending(profileId: profileId)
        var texts: [UUID: String] = [:]
        for entry in pending {
            texts[entry.id] = await queue.readableText(of: entry)
        }
        entries = pending
        readableTexts = texts
    }

    private func addNow() async {
        isAdding = true
        await appState.flushShortcutJournalCaptures()
        await reload()
        isAdding = false
    }

    private func delete(at offsets: IndexSet) {
        let ids = offsets.map { entries[$0].id }
        entries.remove(atOffsets: offsets)
        Task {
            for id in ids {
                try? await JournalCaptureQueue.shared.remove(id: id)
            }
        }
    }
}
