import CryptoKit
import DeviceCheck
import Foundation

/// Chats between the person using this app and its maintainer, on a server of the
/// maintainer's own: https://github.com/StephenArg/Maintainer-Chat
///
/// There is no account. Each chat has a random key that only this device holds, in its
/// Keychain, and the server lets in only genuine copies of the app. This folder needs
/// nothing else from the project, so it can be copied into another app as it is.
public actor MaintainerChat {
    private static let textLimit = 4000
    /// The most chats the server opens in one request.
    private static let openLimit = 50

    /// The longest message the server takes.
    public nonisolated let longestText = MaintainerChat.textLimit

    private let server: URL?
    private let app: String
    private let storage: any MaintainerChatStorage
    private let proof: any MaintainerChatProof
    private let session: URLSession
    private var token: (text: String, ends: Date)?
    private var signingIn: Task<String, Error>?

    /// - Parameter server: Its address, https. Without one the chat counts as offline.
    public init(
        server: URL?,
        app: String = Bundle.main.bundleIdentifier ?? "",
        storage: any MaintainerChatStorage = MaintainerChatKeychain(),
        proof: any MaintainerChatProof = AppAttestProof(),
        configuration: URLSessionConfiguration = .ephemeral
    ) {
        self.server = server.flatMap { Self.isSafe($0) ? $0 : nil }
        self.app = app
        self.storage = storage
        self.proof = proof
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    /// Everything here is private, so it never goes over plain http, whatever the app
    /// allows for other servers. The simulator may talk to the Mac it runs on.
    private static func isSafe(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        #if targetEnvironment(simulator)
        return ["localhost", "127.0.0.1"].contains(url.host())
        #else
        return false
        #endif
    }

    /// False where the app can't prove that it is genuine, such as an iPhone app on a Mac.
    public nonisolated var isSupported: Bool { !proof.isNeeded || proof.isSupported }

    // MARK: - Reading

    /// Whether the server answers. Tells it nothing about this device's chats.
    public func isOnline() async -> Bool {
        guard let request = try? request("v1/status", timeout: 6),
              let (data, response) = try? await session.data(for: request, delegate: NoRedirects()),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return false }
        // A hotel's sign-in page answers with 200 as well.
        return (try? JSONDecoder().decode(Status.self, from: data))?.online == true
    }

    /// This device's chats, the latest first. Doesn't contact the server when there are none.
    public func conversations() async throws -> [Conversation] {
        let saved = Array(try storage.load().chats.suffix(Self.openLimit))
        guard !saved.isEmpty else { return [] }
        let answer: OpenAnswer = try await send("v1/chats/open", OpenRequest(chats: saved.map(\.key)))
        // One that the server doesn't know stays saved: it may be back once the maintainer
        // has restored a backup.
        return zip(saved, answer.chats)
            .compactMap { saved, chat in chat.map { Conversation(key: saved.key, seen: saved.seen, chat: $0) } }
            .sorted { $0.updated > $1.updated }
    }

    /// One chat as it is now.
    public func conversation(_ key: String) async throws -> Conversation {
        let answer: OpenAnswer = try await send("v1/chats/open", OpenRequest(chats: [key]))
        guard let chat = answer.chats.first ?? nil else { throw Failure.gone }
        return try conversation(key, chat)
    }

    /// Remembers that the replies so far have been read.
    public func markSeen(_ conversation: Conversation) throws {
        try update { contents in
            guard let index = contents.chats.firstIndex(where: { $0.key == conversation.key }) else { return }
            contents.chats[index].seen = max(contents.chats[index].seen, conversation.replyCount)
        }
    }

    // MARK: - Writing

    /// Starts a chat. Sending the same draft again after a failure doesn't make a second one.
    public func start(_ draft: Draft) async throws -> Conversation {
        // Saved first: with the key lost, nobody could open the chat again.
        try update { contents in
            if !contents.chats.contains(where: { $0.key == draft.key }) {
                contents.chats.append(.init(key: draft.key, seen: 0))
            }
        }
        let chat: Chat = try await send("v1/chats", StartRequest(
            chat: draft.key, id: draft.messageId, name: draft.name, text: draft.text,
            details: draft.details, replies: draft.allowsReplies
        ))
        return try conversation(draft.key, chat)
    }

    /// - Parameter id: The same for each try at sending this message, so it arrives once.
    public func add(_ text: String, id: UUID, to key: String) async throws -> Conversation {
        let chat: Chat = try await send("v1/chats/messages", MessageRequest(chat: key, id: id, text: text))
        return try conversation(key, chat)
    }

    public func setAllowsReplies(_ allowed: Bool, in key: String) async throws -> Conversation {
        let chat: Chat = try await send("v1/chats/replies", RepliesRequest(chat: key, replies: allowed))
        return try conversation(key, chat)
    }

    /// Deletes a chat here and on the server.
    public func delete(_ key: String) async throws {
        do {
            let _: Nothing = try await send("v1/chats/delete", KeyRequest(chat: key))
        } catch Failure.gone {
            // The maintainer was first.
        }
        try update { $0.chats.removeAll { $0.key == key } }
    }

    private func conversation(_ key: String, _ chat: Chat) throws -> Conversation {
        let seen = try storage.load().chats.first { $0.key == key }?.seen ?? 0
        return Conversation(key: key, seen: seen, chat: chat)
    }

    private func update(_ change: (inout MaintainerChatContents) -> Void) throws {
        var contents = try storage.load()
        let before = contents
        change(&contents)
        if contents != before { try storage.save(contents) }
    }

    // MARK: - Signing in

    private func currentToken() async throws -> String {
        if let token, token.ends > .now { return token.text }
        // Screens may ask at the same time. They share one sign-in.
        if let signingIn { return try await signingIn.value }
        let task = Task { try await signIn() }
        signingIn = task
        defer { signingIn = nil }
        return try await task.value
    }

    private func signIn() async throws -> String {
        guard proof.isNeeded else {
            return try await openSession { SessionRequest(app: app, challenge: $0, unverified: true) }
        }
        guard proof.isSupported else { throw Failure.unsupported }
        do {
            return try await proveAndOpenSession()
        } catch Failure.unknownKey {
            // Installed again, or the server started anew. A new key takes care of both.
            try update { $0.attestKey = nil }
            return try await proveAndOpenSession()
        }
    }

    private func proveAndOpenSession() async throws -> String {
        let key = try await attestedKey()
        return try await openSession { challenge in
            let assertion = try await self.proof.assertion(key: key, hash: Self.hash("session:" + challenge))
            return SessionRequest(app: self.app, challenge: challenge, keyId: key, assertion: assertion)
        }
    }

    private func openSession(_ body: (String) async throws -> SessionRequest) async throws -> String {
        let challenge: Challenge = try await post("v1/challenge", Nothing())
        let answer: SessionAnswer = try await post("v1/session", try await body(challenge.challenge))
        // A minute early, so it doesn't run out on the way.
        token = (answer.token, Date.now.addingTimeInterval(answer.expiresIn - 60))
        return answer.token
    }

    /// The key that Apple has vouched for, made on first use.
    private func attestedKey() async throws -> String {
        let saved = try storage.load().attestKey
        if let saved, saved.isAttested { return saved.id }
        let id: String
        if let saved {
            id = saved.id
        } else {
            id = try await proof.makeKey()
            try update { $0.attestKey = .init(id: id, isAttested: false) }
        }
        do {
            let challenge: Challenge = try await post("v1/challenge", Nothing())
            let attestation = try await proof.attestation(key: id, hash: Self.hash("attest:" + challenge.challenge))
            let _: Nothing = try await post("v1/attest", AttestRequest(
                app: app, keyId: id, attestation: attestation, challenge: challenge.challenge
            ))
        } catch {
            // Apple asks to try again with the same key when its own server was the problem.
            // After anything else the key is used up.
            if (error as? DCError)?.code != .serverUnavailable { try update { $0.attestKey = nil } }
            throw error
        }
        try update { $0.attestKey = .init(id: id, isAttested: true) }
        return id
    }

    private static func hash(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    // MARK: - Requests

    /// A request that needs a session, with one more try when the server has forgotten it.
    private func send<Answer: Decodable>(_ path: String, _ body: some Encodable) async throws -> Answer {
        do {
            let token = try await currentToken()
            do {
                return try await post(path, body, token: token)
            } catch Failure.signedOut {
                if self.token?.text == token { self.token = nil }
                return try await post(path, body, token: try await currentToken())
            }
        } catch let error as DCError {
            throw Failure(error)
        }
    }

    private func post<Answer: Decodable>(
        _ path: String, _ body: some Encodable, token: String? = nil
    ) async throws -> Answer {
        var request = try request(path, timeout: 20)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects())
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Failure(status: status, code: (try? JSONDecoder().decode(ErrorAnswer.self, from: data))?.error)
        }
        do {
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch {
            throw Failure.server
        }
    }

    private func request(_ path: String, timeout: TimeInterval) throws -> URLRequest {
        guard let server else { throw Failure.offline }
        return URLRequest(url: server.appending(path: path), timeoutInterval: timeout)
    }
}

/// A redirect would send a chat's key to somewhere else, or over http.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
