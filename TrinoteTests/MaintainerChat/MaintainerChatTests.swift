import CryptoKit
import DeviceCheck
import XCTest
@testable import Trinote

final class MaintainerChatTests: XCTestCase {
    private var server: FakeServer!
    private var storage: MemoryStorage!
    private var proof: FakeProof!

    override func setUp() {
        super.setUp()
        server = FakeServer()
        storage = MemoryStorage()
        proof = FakeProof()
        let server = server!
        ChatStubProtocol.handler = { server.answer($0) }
    }

    override func tearDown() {
        ChatStubProtocol.handler = nil
        super.tearDown()
    }

    private func makeChat(server: String? = "https://chat.test") -> MaintainerChat {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatStubProtocol.self]
        return MaintainerChat(
            server: server.flatMap(URL.init), app: "com.example.app",
            storage: storage, proof: proof, configuration: configuration
        )
    }

    private func assertFails(
        _ expected: MaintainerChat.Failure, line: UInt = #line, _ work: () async throws -> some Any
    ) async {
        do {
            _ = try await work()
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? MaintainerChat.Failure, expected, line: line)
        }
    }

    // MARK: - Chats

    func testNothingIsSentAboutADeviceWithoutChats() async throws {
        let chat = makeChat()
        let isOnline = await chat.isOnline()
        XCTAssertTrue(isOnline)
        let conversations = try await chat.conversations()
        XCTAssertEqual(conversations, [])
        XCTAssertEqual(server.paths, ["/v1/status"])
        XCTAssertEqual(proof.keysMade, 0)
    }

    func testAnotherPageAnsweringIsNotOnline() async {
        server.page = "<html>Welcome to the hotel</html>"
        let isOnline = await makeChat().isOnline()
        XCTAssertFalse(isOnline)
    }

    func testStartsAChatAndFindsItAgain() async throws {
        let draft = MaintainerChat.Draft(name: "Sam", text: "Hello", details: "Version 1")
        let started = try await makeChat().start(draft)
        XCTAssertEqual(started.messages.map(\.text), ["Hello"])
        XCTAssertEqual(started.name, "Sam")
        XCTAssertFalse(started.hasNewReply)
        XCTAssertEqual(Data(base64Encoded: started.key)?.count, 32)
        XCTAssertEqual(server.paths, ["/v1/challenge", "/v1/attest", "/v1/challenge", "/v1/session", "/v1/chats"])

        // After a relaunch: the same App Attest key, so Apple isn't asked again.
        server.paths = []
        let found = try await makeChat().conversations()
        XCTAssertEqual(found, [started])
        XCTAssertEqual(server.paths, ["/v1/challenge", "/v1/session", "/v1/chats/open"])
        XCTAssertEqual(proof.keysMade, 1)
    }

    func testEveryChatHasItsOwnKey() {
        XCTAssertNotEqual(MaintainerChat.Draft().key, MaintainerChat.Draft().key)
    }

    func testSendingADraftAgainAfterALostAnswerMakesOneChat() async throws {
        let chat = makeChat()
        let draft = MaintainerChat.Draft(text: "Hello")
        server.losesNextAnswer = "/v1/chats"
        await assertFails(.server) { try await chat.start(draft) }
        XCTAssertEqual(storage.contents.chats.map(\.key), [draft.key], "saved before sending")
        let started = try await chat.start(draft)
        XCTAssertEqual(started.messages.count, 1)
        XCTAssertEqual(storage.contents.chats.count, 1)
        XCTAssertEqual(server.chats.count, 1)
    }

    func testRepliesAreNewUntilSeen() async throws {
        let chat = makeChat()
        let key = try await chat.start(.init(text: "Hello")).key
        server.reply("Hi!", to: key)
        let latest = try await chat.conversations()
        XCTAssertEqual(latest.first?.hasNewReply, true)
        XCTAssertEqual(latest.first?.messages.map(\.isFromMaintainer), [false, true])
        try await chat.markSeen(latest[0])
        let seen = try await chat.conversation(key)
        XCTAssertFalse(seen.hasNewReply)
        server.reply("One more", to: key)
        let again = try await chat.conversation(key)
        XCTAssertTrue(again.hasNewReply)
    }

    func testAddsAndTurnsRepliesOff() async throws {
        let chat = makeChat()
        let key = try await chat.start(.init(text: "Hello")).key
        let added = try await chat.add("More", id: UUID(), to: key)
        XCTAssertEqual(added.messages.map(\.text), ["Hello", "More"])
        let changed = try await chat.setAllowsReplies(false, in: key)
        XCTAssertFalse(changed.allowsReplies)
    }

    func testDeleting() async throws {
        let chat = makeChat()
        let first = try await chat.start(.init(text: "One")).key
        let second = try await chat.start(.init(text: "Two")).key

        ChatStubProtocol.handler = nil
        await assertFails(.offline) { try await chat.delete(first) }
        XCTAssertEqual(storage.contents.chats.count, 2, "still there, so it can be deleted later")
        let server = server!
        ChatStubProtocol.handler = { server.answer($0) }

        try await chat.delete(first)
        XCTAssertNil(server.chats[first])
        XCTAssertEqual(storage.contents.chats.map(\.key), [second])

        server.chats[second] = nil // The maintainer deleted it.
        let left = try await chat.conversations()
        XCTAssertEqual(left, [])
        await assertFails(.gone) { try await chat.conversation(second) }
        await assertFails(.gone) { try await chat.add("Hello?", id: UUID(), to: second) }
        try await chat.delete(second)
        XCTAssertEqual(storage.contents.chats, [])
    }

    func testSavedKeysAreNotReplacedWhenTheyCannotBeRead() async throws {
        let chat = makeChat()
        _ = try await chat.start(.init(text: "Hello"))
        let before = storage.contents
        storage.isLocked = true
        do {
            _ = try await chat.start(.init(text: "Another"))
            XCTFail("Expected an error")
        } catch {}
        XCTAssertEqual(storage.contents, before)
    }

    // MARK: - Signing in

    func testProvesTheChallenges() async throws {
        _ = try await makeChat().start(.init(text: "Hello"))
        XCTAssertEqual(proof.hashes, [
            Data(SHA256.hash(data: Data("attest:challenge-1".utf8))),
            Data(SHA256.hash(data: Data("session:challenge-2".utf8))),
        ])
    }

    func testScreensAskingAtOnceShareOneSignIn() async throws {
        let chat = makeChat()
        _ = try await makeChat().start(.init(text: "Hello"))
        server.paths = []
        async let one = chat.conversations()
        async let two = chat.conversations()
        let counts = try await [one.count, two.count]
        XCTAssertEqual(counts, [1, 1])
        XCTAssertEqual(server.paths.filter { $0 == "/v1/session" }.count, 1)
    }

    func testSignsInAgainWhenTheSessionIsGone() async throws {
        let chat = makeChat()
        _ = try await chat.start(.init(text: "Hello"))
        server.token = "another"
        let conversations = try await chat.conversations()
        XCTAssertEqual(conversations.count, 1)
    }

    func testMakesANewKeyWhenTheOldOneIsNoLongerKnown() async throws {
        _ = try await makeChat().start(.init(text: "Hello"))
        // The server started anew.
        server.knownKeys = []
        let conversations = try await makeChat().conversations()
        XCTAssertEqual(conversations.count, 1)
        XCTAssertEqual(proof.keysMade, 2)
        // The app was installed again. The Keychain remembers the key, App Attest doesn't.
        proof.lostKeys = ["key-2"]
        _ = try await makeChat().conversations()
        XCTAssertEqual(proof.keysMade, 3)
        XCTAssertEqual(storage.contents.attestKey, .init(id: "key-3", isAttested: true))
    }

    func testKeepsTheKeyOnlyWhileAppleIsDown() async throws {
        proof.attestError = DCError(.serverUnavailable)
        await assertFails(.appleUnavailable) { try await makeChat().start(.init(text: "Hello")) }
        XCTAssertEqual(storage.contents.attestKey, .init(id: "key-1", isAttested: false))
        proof.attestError = DCError(.invalidKey)
        await assertFails(.notVerified) { try await makeChat().start(.init(text: "Hello")) }
        XCTAssertNil(storage.contents.attestKey)
        proof.attestError = nil
        _ = try await makeChat().start(.init(text: "Hello"))
        XCTAssertEqual(storage.contents.attestKey, .init(id: "key-2", isAttested: true))
    }

    func testADeviceWithoutAppAttest() async {
        proof.isSupported = false
        let chat = makeChat()
        XCTAssertFalse(chat.isSupported)
        await assertFails(.unsupported) { try await chat.start(.init(text: "Hello")) }
        proof.isNeeded = false
        XCTAssertTrue(chat.isSupported)
        _ = try? await chat.start(.init(text: "Hello"))
        XCTAssertEqual(server.chats.count, 1)
        XCTAssertEqual(proof.keysMade, 0)
    }

    func testARefusedApp() async {
        server.refusesApp = true
        await assertFails(.notVerified) { try await makeChat().start(.init(text: "Hello")) }
    }

    // MARK: - The connection

    func testNeverUsesPlainHttp() async {
        for address in ["http://chat.test", "ftp://chat.test", nil] {
            let chat = makeChat(server: address)
            let isOnline = await chat.isOnline()
            XCTAssertFalse(isOnline)
            await assertFails(.offline) { try await chat.start(.init(text: "Hello")) }
        }
        XCTAssertEqual(server.paths, [])
    }

    // MARK: - Trinote's side

    func testWhatIncludeVersionsSends() {
        XCTAssertEqual(
            SupportVersions.summary(version: "1.26.0", build: "33", system: "iOS 27.2", model: "iPhone18,1", triliumVersion: "0.109.0"),
            "Trinote 1.26.0 (33), iOS 27.2, iPhone18,1, Trilium 0.109.0"
        )
        XCTAssertEqual(
            SupportVersions.summary(version: nil, build: nil, system: "iPadOS 18.0", model: "", triliumVersion: nil),
            "Trinote ? (?), iPadOS 18.0"
        )
    }

    func testWhatCanBeSent() {
        XCTAssertFalse("".isChatMessage)
        XCTAssertFalse(" \n ".isChatMessage)
        XCTAssertTrue("Hi".isChatMessage)
        let longest = String(repeating: "a", count: Support.chat.longestText)
        XCTAssertTrue(longest.isChatMessage)
        XCTAssertNil(longest.chatExcess)
        XCTAssertFalse((longest + "b").isChatMessage)
        XCTAssertNotNil((longest + "b").chatExcess)
    }

    func testAddresses() {
        for url in [Support.gitHub, Support.issues, Support.discord, Support.buyMeACoffee] {
            XCTAssertEqual(url.scheme, "https")
        }
        XCTAssertEqual(Support.chatServer?.scheme, "https")
    }

    func testWhatTheAnswersMean() {
        let cases: [(Int, String?, MaintainerChat.Failure)] = [
            (401, "session", .signedOut), (401, nil, .server), (403, "app", .notVerified), (404, "chat", .gone),
            (404, nil, .server), (409, "key", .unknownKey), (409, "chat", .server), (429, "limit", .tooMany),
            (302, nil, .server), (500, "server", .server), (502, nil, .offline), (503, "busy", .offline),
        ]
        for (status, code, failure) in cases {
            XCTAssertEqual(MaintainerChat.Failure(status: status, code: code), failure, "\(status) \(code ?? "")")
        }
    }
}

// MARK: - Stand-ins

private final class ChatStubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class MemoryStorage: MaintainerChatStorage, @unchecked Sendable {
    var contents = MaintainerChatContents()
    var isLocked = false

    func load() throws -> MaintainerChatContents {
        if isLocked { throw MaintainerChatKeychain.Failure(status: errSecInteractionNotAllowed) }
        return contents
    }

    func save(_ contents: MaintainerChatContents) throws { self.contents = contents }
}

private final class FakeProof: MaintainerChatProof, @unchecked Sendable {
    var isNeeded = true
    var isSupported = true
    var keysMade = 0
    var hashes: [Data] = []
    var attestError: DCError?
    var lostKeys: Set<String> = []

    func makeKey() async throws -> String {
        keysMade += 1
        return "key-\(keysMade)"
    }

    func attestation(key: String, hash: Data) async throws -> Data {
        if let attestError { throw attestError }
        hashes.append(hash)
        return Data("attestation".utf8)
    }

    func assertion(key: String, hash: Data) async throws -> Data {
        if lostKeys.contains(key) { throw MaintainerChat.Failure.unknownKey }
        hashes.append(hash)
        return Data("assertion".utf8)
    }
}

/// Answers like the real one: https://github.com/StephenArg/Maintainer-Chat#routes
private final class FakeServer: @unchecked Sendable {
    struct Chat {
        var name: String?
        var replies: Bool
        var messages: [[String: Any]]
    }

    private let lock = NSLock()
    private var challenges = 0
    private var clock = 1_800_000_000_000.0
    var paths: [String] = []
    var chats: [String: Chat] = [:]
    var knownKeys: Set<String> = []
    var token = "token"
    var page: String?
    var losesNextAnswer: String?
    var refusesApp = false

    func reply(_ text: String, to key: String) {
        lock.withLock { chats[key]?.messages.append(message(UUID().uuidString, text, "maintainer")) }
    }

    func answer(_ request: URLRequest) -> (HTTPURLResponse, Data) {
        lock.withLock {
            let path = request.url!.path()
            paths.append(path)
            var (status, body) = respond(path, request)
            if losesNextAnswer == path {
                losesNextAnswer = nil
                (status, body) = (500, [:])
            }
            let data = page.map { Data($0.utf8) } ?? (try! JSONSerialization.data(withJSONObject: body))
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
    }

    private func respond(_ path: String, _ request: URLRequest) -> (Int, [String: Any]) {
        if path == "/v1/status" { return (200, ["online": true]) }
        let body = request.json
        switch path {
        case "/v1/challenge":
            challenges += 1
            return (200, ["challenge": "challenge-\(challenges)"])
        case "/v1/attest":
            if refusesApp { return (403, ["error": "attestation"]) }
            knownKeys.insert(body["keyId"] as! String)
            return (200, [:])
        case "/v1/session":
            if body["unverified"] == nil, !knownKeys.contains(body["keyId"] as! String) { return (409, ["error": "key"]) }
            return (200, ["token": token, "expiresIn": 3600])
        default:
            break
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else {
            return (401, ["error": "session"])
        }
        if path == "/v1/chats/open" {
            return (200, ["chats": (body["chats"] as! [String]).map { chats[$0].map(json) as Any? ?? NSNull() }])
        }
        let key = body["chat"] as! String
        if path == "/v1/chats", chats[key] == nil {
            chats[key] = Chat(
                name: body["name"] as? String, replies: body["replies"] as! Bool,
                messages: [message(body["id"] as! String, body["text"] as! String, "user")]
            )
        }
        guard chats[key] != nil else { return (404, ["error": "chat"]) }
        switch path {
        case "/v1/chats/messages": chats[key]!.messages.append(message(body["id"] as! String, body["text"] as! String, "user"))
        case "/v1/chats/replies": chats[key]!.replies = body["replies"] as! Bool
        case "/v1/chats/delete":
            chats[key] = nil
            return (200, [:])
        default: break
        }
        return (200, json(chats[key]!))
    }

    private func message(_ id: String, _ text: String, _ from: String) -> [String: Any] {
        clock += 1000
        return ["id": id, "at": clock, "text": text, "from": from]
    }

    private func json(_ chat: Chat) -> [String: Any] {
        ["name": chat.name ?? NSNull(), "replies": chat.replies, "created": clock, "messages": chat.messages]
    }
}

private extension URLRequest {
    /// A stub sees the body as a stream only.
    var json: [String: Any] {
        guard let stream = httpBodyStream else { return [:] }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
