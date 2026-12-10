import XCTest
@testable import Trinote

/// Trilium sync 42's WebSocket: the CSRF admission frame, its 4403 refusal, and the notification messages.
final class TriliumWebSocketNotificationTests: XCTestCase {
    private func message(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
    }

    // MARK: - Admission

    func testAdmissionFrameIsTheCsrfTokenMessage() throws {
        let text = try XCTUnwrap(TriliumWebSocketConnection.admissionMessage(token: #"a"b\c"#))
        XCTAssertEqual(text, #"{"token":"a\"b\\c","type":"csrf-token"}"#)
        let decoded = message(text)
        XCTAssertEqual(decoded["type"] as? String, "csrf-token")
        XCTAssertEqual(decoded["token"] as? String, #"a"b\c"#)
    }

    func testRecognisesTheCsrfRefusal() {
        XCTAssertTrue(TriliumWebSocketConnection.isCsrfRefusal(closeCode: 4403, reason: nil))
        XCTAssertTrue(TriliumWebSocketConnection.isCsrfRefusal(closeCode: nil, reason: Data("CSRF token refused".utf8)))
        XCTAssertFalse(TriliumWebSocketConnection.isCsrfRefusal(closeCode: 1000, reason: nil))
        XCTAssertFalse(TriliumWebSocketConnection.isCsrfRefusal(closeCode: 1006, reason: Data("going away".utf8)))
        XCTAssertFalse(TriliumWebSocketConnection.isCsrfRefusal(closeCode: nil, reason: nil))
    }

    // MARK: - Notification messages

    func testFrontendUpdateCountsOnlyForNotificationTables() {
        let notes = message(#"{"type":"frontend-update","data":{"lastSyncedPush":3,"entityChanges":[{"entityName":"notes","entityId":"a"}]}}"#)
        XCTAssertNil(TriliumWebSocketConnection.notificationSignal(from: notes))

        for table in ["notifications", "notification_marks", "notification_private_texts", "notification_channel_records"] {
            let update = message(#"{"type":"frontend-update","data":{"entityChanges":[{"entityName":"notes"},{"entityName":"\#(table)"}]}}"#)
            guard case .listChanged = TriliumWebSocketConnection.notificationSignal(from: update) else {
                return XCTFail("\(table) should change the list")
            }
        }
    }

    func testListChangingMessages() {
        for type in ["notifications-due", "protectedSessionLogin"] {
            guard case .listChanged = TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"\#(type)"}"#)) else {
                return XCTFail(type)
            }
        }
        guard case .alert(let id) = TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"notification-alert","notificationId":"g7"}"#)) else {
            return XCTFail()
        }
        XCTAssertEqual(id, "g7")
        guard case .listChanged = TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"notification-alert"}"#)) else {
            return XCTFail("an alert without an id still reads the list")
        }
        XCTAssertNil(TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"reminder-summary","count":2}"#)))
        XCTAssertNil(TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"ping"}"#)))
    }

    func testReadsTransientNotifications() {
        let signal = TriliumWebSocketConnection.notificationSignal(from: message(#"""
        {"type":"transient-notifications","seq":5,"removed":["t0"],
         "changed":[{"id":"t1","title":"Export","progress":0.4,"progressLabel":"40 %","futureField":true}]}
        """#))
        guard case let .transients(seq, changed, removed) = signal else { return XCTFail("\(String(describing: signal))") }
        XCTAssertEqual(seq, 5)
        XCTAssertEqual(removed, ["t0"])
        XCTAssertEqual(changed.map(\.id), ["t1"])
        XCTAssertEqual(changed.first?.progress, 0.4)

        // One this build can't read reads the list again rather than applying half of it.
        let unreadable = TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"transient-notifications","seq":6,"changed":[{"title":"no id"}]}"#))
        guard case .listChanged = unreadable else { return XCTFail() }
        XCTAssertNil(TriliumWebSocketConnection.notificationSignal(from: message(#"{"type":"transient-notifications"}"#)))
    }
}
