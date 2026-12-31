import Network
import XCTest
@testable import Trinote

/// The realtime connection must be freed once it is replaced, and sockets it already stopped must not reconnect it.
@MainActor
final class TriliumWebSocketLifecycleTests: XCTestCase {
    /// Nothing listens on the discard port, so a socket attempt fails at once and stays on this machine.
    private func makeConnection() -> TriliumWebSocketConnection {
        TriliumWebSocketConnection(
            baseURL: URL(string: "http://127.0.0.1:9")!,
            cookieStorage: HTTPCookieStorage.shared,
            onEvent: {}
        )
    }

    func testAnInvalidatedConnectionIsFreed() async throws {
        weak var weakConnection: TriliumWebSocketConnection?
        do {
            let connection = makeConnection()
            weakConnection = connection
            connection.start()
            connection.invalidate()
        }
        let deadline = Date().addingTimeInterval(5)
        while weakConnection != nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(weakConnection, "its URLSession lets go of it once invalidated")
    }

    func testAnInvalidatedConnectionDoesNotStartAgain() {
        let connection = makeConnection()
        connection.invalidate()

        connection.start()

        XCTAssertNil(connection.currentSocketIdentifier)
    }

    func testTheCloseOfAStoppedSocketDoesNotReconnect() throws {
        let connection = makeConnection()
        defer { connection.invalidate() }
        connection.start()
        let stoppedSocket = try XCTUnwrap(connection.currentSocketIdentifier)
        connection.stop()

        connection.socketDidClose(taskIdentifier: stoppedSocket)

        XCTAssertFalse(connection.isReconnectScheduled)
    }

    func testTheCloseOfTheCurrentSocketReconnects() throws {
        let connection = makeConnection()
        defer { connection.invalidate() }
        connection.start()
        let currentSocket = try XCTUnwrap(connection.currentSocketIdentifier)

        connection.socketDidClose(taskIdentifier: currentSocket)

        XCTAssertTrue(connection.isReconnectScheduled)
    }

    // MARK: - Battery: fewer reconnects, longer waits

    func testEachReconnectInARowWaitsTwiceAsLongUpToFiveMinutes() {
        let delays = (1...10).map(TriliumWebSocketConnection.reconnectDelay(attempt:))
        XCTAssertEqual(delays, [1.5, 3, 6, 12, 24, 48, 96, 192, 300, 300])
        XCTAssertEqual(TriliumWebSocketConnection.reconnectDelay(attempt: 5_000), 300)
    }

    func testAWaitingReconnectRunsAtOnceWhenAsked() throws {
        let connection = makeConnection()
        defer { connection.invalidate() }
        connection.start()
        let firstSocket = try XCTUnwrap(connection.currentSocketIdentifier)
        connection.socketDidClose(taskIdentifier: firstSocket)
        XCTAssertNil(connection.currentSocketIdentifier)

        connection.reconnectNowIfWaiting()

        XCTAssertFalse(connection.isReconnectScheduled)
        let secondSocket = try XCTUnwrap(connection.currentSocketIdentifier)
        XCTAssertNotEqual(secondSocket, firstSocket)

        connection.reconnectNowIfWaiting()
        XCTAssertEqual(connection.currentSocketIdentifier, secondSocket, "nothing waits: the open socket stays")
    }

    func testAQuietConnectionIsPinged() async throws {
        let interval = TriliumWebSocketConnection.keepaliveSeconds
        TriliumWebSocketConnection.keepaliveSeconds = 0.2
        defer { TriliumWebSocketConnection.keepaliveSeconds = interval }
        let server = try await LocalWebSocketServer.start()
        defer { server.stop() }
        let connection = TriliumWebSocketConnection(
            baseURL: server.url, cookieStorage: HTTPCookieStorage.shared, onEvent: {}
        )
        defer { connection.invalidate() }

        connection.start()

        await waitUntil { server.pings >= 3 }
        XCTAssertGreaterThanOrEqual(server.pings, 3)
        XCTAssertEqual(server.connections, 1, "still the same connection")

        connection.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        let pingsWhenStopped = server.pings
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(server.pings, pingsWhenStopped, "a stopped connection sends nothing more")
    }

    func testAConnectionThatWasOnlyCutComesBackWithoutALongGap() async throws {
        let server = try await LocalWebSocketServer.start()
        defer { server.stop() }
        let gaps = Recorder()
        let connection = TriliumWebSocketConnection(
            baseURL: server.url, cookieStorage: HTTPCookieStorage.shared, onEvent: {},
            onReconnected: { gaps.append($0) }
        )
        defer { connection.invalidate() }
        connection.start()
        await waitUntil { server.connections == 1 }
        try await Task.sleep(nanoseconds: 200_000_000)

        server.cutConnections()

        await waitUntil { !gaps.values.isEmpty }
        XCTAssertEqual(gaps.values, [false])
        XCTAssertEqual(server.connections, 2)
    }

    func testAConnectionThatTookSeveralTriesReportsALongGap() async throws {
        let server = try await LocalWebSocketServer.start()
        defer { server.stop() }
        let gaps = Recorder()
        let connection = TriliumWebSocketConnection(
            baseURL: server.url, cookieStorage: HTTPCookieStorage.shared, onEvent: {},
            onReconnected: { gaps.append($0) }
        )
        defer { connection.invalidate() }
        connection.start()
        // Closed before it opened: a failed try.
        connection.socketDidClose(taskIdentifier: try XCTUnwrap(connection.currentSocketIdentifier))
        connection.reconnectNowIfWaiting()

        await waitUntil { !gaps.values.isEmpty }
        XCTAssertEqual(gaps.values, [true])
    }

    // MARK: - Battery: only changes a pull would return

    func testOnlySyncedChangesStartASync() throws {
        func announces(_ json: String) throws -> Bool {
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
            return TriliumWebSocketConnection.announcesSyncedChange(frontendUpdate: try XCTUnwrap(object as? [String: Any]))
        }
        XCTAssertFalse(try announces(#"{"data":{"entityChanges":[{"entityName":"options","isSynced":0}]}}"#))
        XCTAssertFalse(try announces(#"{"data":{"entityChanges":[{"entityName":"options","isSynced":false}]}}"#))
        XCTAssertTrue(try announces(#"{"data":{"entityChanges":[{"entityName":"options","isSynced":0},{"entityName":"notes","isSynced":1}]}}"#))
        XCTAssertTrue(try announces(#"{"data":{"entityChanges":[{"entityName":"notes","isSynced":true}]}}"#))
        XCTAssertTrue(try announces(#"{"data":{"entityChanges":[{"entityName":"notes"}]}}"#), "a server that doesn't say")
        XCTAssertTrue(try announces(#"{"data":{"entityChanges":[]}}"#))
        XCTAssertTrue(try announces(#"{"type":"frontend-update"}"#))
    }

    private func waitUntil(_ seconds: TimeInterval = 6, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    var values: [Bool] { lock.withLock { recorded } }
    func append(_ value: Bool) { lock.withLock { recorded.append(value) } }
}

/// A WebSocket server on this machine that sends nothing by itself, as Trilium's doesn't, and counts the pings it gets.
private final class LocalWebSocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalWebSocketServer")
    private let lock = NSLock()
    private var open: [NWConnection] = []
    private var connectionCount = 0
    private var pingCount = 0

    var connections: Int { lock.withLock { connectionCount } }
    var pings: Int { lock.withLock { pingCount } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }

    private init() throws {
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = false
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
    }

    static func start() async throws -> LocalWebSocketServer {
        let server = try LocalWebSocketServer()
        server.listener.newConnectionHandler = { [weak server] in server?.accept($0) }
        server.listener.start(queue: server.queue)
        let deadline = Date().addingTimeInterval(5)
        while server.listener.port?.rawValue ?? 0 == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return server
    }

    func stop() {
        listener.cancel()
        cutConnections()
    }

    func cutConnections() {
        lock.withLock {
            open.forEach { $0.cancel() }
            open = []
        }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock {
            open.append(connection)
            connectionCount += 1
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] _, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if metadata?.opcode == .ping { self.lock.withLock { self.pingCount += 1 } }
            self.receive(on: connection)
        }
    }
}
