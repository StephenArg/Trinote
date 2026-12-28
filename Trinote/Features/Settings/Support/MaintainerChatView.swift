import SwiftUI

/// Settings → Give Feedback: the chats this device has with Trinote's maintainer, or the form to start the first one.
struct MaintainerChatView: View {
    static var title: String {
        String(localized: "Give Feedback", comment: "Settings row and screen title: write to Trinote's maintainer")
    }

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase

    private enum Phase: Equatable {
        case checking, ready
        case unavailable(MaintainerChat.Failure)
    }

    @State private var phase = Phase.checking
    @State private var conversations: [MaintainerChat.Conversation] = []
    @State private var opened: MaintainerChat.Conversation?
    @State private var isStartingNew = false

    var body: some View {
        Group {
            switch phase {
            case .checking:
                ProgressView(String(localized: "Connecting…", comment: "Feedback chat: looking for the server"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            case .unavailable(let failure):
                unavailable(failure)
            case .ready where conversations.isEmpty:
                NewChatForm(onStart: show)
            case .ready:
                list
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        // Again on the way back from a chat, which may have changed or be gone, and when the network is back.
        .task(id: [scenePhase == .active, appState.hasNetwork]) { await watch() }
        .navigationDestination(item: $opened) { conversation in
            MaintainerChatThreadView(conversation: conversation) {
                conversations.removeAll { $0.id == conversation.id }
                opened = nil
            }
        }
        .sheet(isPresented: $isStartingNew) {
            NavigationStack {
                NewChatForm(onStart: show)
                    .navigationTitle(newChatTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel", comment: "Cancel")) { isStartingNew = false }
                        }
                    }
            }
        }
    }

    private var newChatTitle: String {
        String(localized: "New Chat", comment: "Feedback chat: start another chat")
    }

    // MARK: Chats

    private var list: some View {
        List {
            Section {
                Button { isStartingNew = true } label: {
                    Label(newChatTitle, systemImage: "square.and.pencil")
                }
            }

            Section {
                ForEach(conversations) { conversation in
                    Button { opened = conversation } label: { ConversationRow(conversation: conversation) }
                        .buttonStyle(.plain)
                }
            } header: {
                Text(String(localized: "Your Chats", comment: "Feedback chat: header of this device's chats"))
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func show(_ conversation: MaintainerChat.Conversation) {
        isStartingNew = false
        conversations.removeAll { $0.id == conversation.id }
        conversations.insert(conversation, at: 0)
        opened = conversation
    }

    // MARK: Loading

    private func watch() async {
        guard scenePhase == .active else { return }
        await load()
        while phase == .ready, !Task.isCancelled {
            try? await Task.sleep(for: MaintainerChatThreadView.refreshInterval)
            if !Task.isCancelled { await load() }
        }
    }

    private func load() async {
        guard Support.chat.isSupported else {
            phase = .unavailable(.unsupported)
            return
        }
        // Once something is on screen it stays there while this looks for news, and also when that fails: a
        // half-written message mustn't disappear.
        if phase != .ready { phase = .checking }
        do {
            if phase != .ready, await !Support.chat.isOnline() { throw MaintainerChat.Failure.offline }
            let latest = try await Support.chat.conversations()
            guard !Task.isCancelled else { return }
            conversations = latest
            phase = .ready
        } catch {
            guard !Task.isCancelled, phase != .ready else { return }
            phase = .unavailable(error.chatFailure)
        }
    }

    private func unavailable(_ failure: MaintainerChat.Failure) -> some View {
        List {
            Section {
                ContentUnavailableView {
                    Label(
                        failure == .offline
                            ? String(localized: "The Chat Is Offline", comment: "Feedback chat: the server doesn't answer")
                            : String(localized: "The Chat Isn't Available", comment: "Feedback chat: it can't be used here"),
                        systemImage: "bubble.left.and.exclamationmark.bubble.right"
                    )
                } description: {
                    Text(failure.explanation)
                } actions: {
                    if failure != .unsupported {
                        Button(String(localized: "Try Again", comment: "Button")) { Task { await load() } }
                            .buttonStyle(.bordered)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            PublicSupportSection()
        }
        .listStyle(.insetGrouped)
    }
}

private struct ConversationRow: View {
    let conversation: MaintainerChat.Conversation

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.messages.first?.text ?? "")
                    .font(.body.weight(conversation.hasNewReply ? .semibold : .regular))
                    .lineLimit(1)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if conversation.hasNewReply {
                Circle()
                    .fill(.tint)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var status: String {
        let when = conversation.updated.formatted(.relative(presentation: .named))
        let format = if conversation.hasNewReply {
            String(localized: "New reply, %@", comment: "Feedback chat row: an unread reply; %@ is when, like “2 hours ago”")
        } else if conversation.messages.last?.isFromMaintainer == true {
            String(localized: "Reply, %@", comment: "Feedback chat row: the last message is the maintainer's; %@ is when, like “2 hours ago”")
        } else {
            String(localized: "Sent, %@", comment: "Feedback chat row: the last message is the person's own; %@ is when, like “2 hours ago”")
        }
        return String(format: format, locale: .current, when)
    }
}

// MARK: - Starting a chat

private struct NewChatForm: View {
    @Environment(AppState.self) private var appState

    let onStart: (MaintainerChat.Conversation) -> Void

    private static let longestName = 60

    /// Kept through failed tries, so that sending again doesn't start a second chat.
    @State private var draft = MaintainerChat.Draft()
    @State private var name = ""
    @State private var includesVersions = true
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField(
                    String(localized: "What would you like fixed or added?", comment: "Feedback chat: placeholder of the first message"),
                    text: $draft.text,
                    axis: .vertical
                )
                .lineLimit(5...14)
                .accessibilityLabel(messageTitle)
            } header: {
                Text(messageTitle)
            } footer: {
                if let excess = draft.text.chatExcess { Text(excess).foregroundStyle(.red) }
            }

            Section {
                TextField(String(localized: "Anonymous", comment: "Feedback chat: the name when none is given"), text: $name)
                    .textContentType(.nickname)
                    .autocorrectionDisabled()
                    .onChange(of: name) { _, new in
                        // Counted the way the server does.
                        var short = new
                        while short.utf16.count > Self.longestName { short.removeLast() }
                        if short != new { name = short }
                    }
            } header: {
                Text(String(localized: "Your Name", comment: "Feedback chat: the person's own name, optional"))
            } footer: {
                Text(String(localized: "Leave it blank to stay anonymous.", comment: "Feedback chat: under the name"))
            }

            Section {
                Toggle(String(localized: "Allow Replies", comment: "Feedback chat switch: the maintainer may answer"), isOn: $draft.allowsReplies)
                Toggle(String(localized: "Include Versions", comment: "Feedback chat switch: send the versions of the app, iOS and Trilium along"), isOn: $includesVersions)
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(localized: "Replies show up here.", comment: "Feedback chat: where the maintainer's answers appear"))
                    Text(String(
                        format: String(localized: "Versions help with problems. This is all that's sent: %@", comment: "Feedback chat: what Include Versions sends; %@ is like “Trinote 1.26.0 (33), iOS 27.2, iPhone18,1, Trilium 0.109.0”"),
                        locale: .current,
                        versions
                    ))
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(isSending || !draft.text.isEmpty)
        .toolbar {
            // Up here, where the keyboard doesn't cover it.
            ToolbarItem(placement: .confirmationAction) {
                if isSending {
                    ProgressView()
                } else {
                    Button(String(localized: "Send", comment: "Send button")) { Task { await send() } }
                        .disabled(!draft.text.isChatMessage)
                }
            }
        }
        .alert(
            String(localized: "Not Sent", comment: "Feedback chat alert title: sending failed"),
            isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private var messageTitle: String { String(localized: "Message", comment: "Feedback chat: the message field") }

    private var versions: String { SupportVersions.summary(triliumVersion: appState.serverAppInfo?.appVersion) }

    private func send() async {
        isSending = true
        defer { isSending = false }
        draft.name = name.isEmpty ? nil : name
        draft.details = includesVersions ? versions : nil
        do {
            onStart(try await Support.chat.start(draft))
            draft = MaintainerChat.Draft()
            name = ""
        } catch {
            problem = error.chatFailure.explanation
        }
    }
}
