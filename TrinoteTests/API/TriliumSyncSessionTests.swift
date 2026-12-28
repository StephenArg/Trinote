import Foundation
import XCTest
@testable import Trinote

/// Trilium sync 42's sync login (`POST /api/login/sync`) and document-secret fetch (`GET /api/setup/sync-seed`).
final class TriliumSyncSessionTests: XCTestCase {

    // MARK: - Login body

    /// The vector of Trilium's own `crypto.hmac` test, computed with node:crypto.
    func testHashIsTriliumsHMACOfTheTimestamp() {
        XCTAssertEqual(
            TriliumSyncSession.hash(documentSecret: "secret", timestamp: "message"),
            "i19IcCmVwVmMVz2x4hhmqbgl1KeU0WnXBgoDYFeWNgs="
        )
    }

    func testTimestampIsUTCWithMillisecondsAndASpace() {
        let date = Date(timeIntervalSince1970: 1_765_281_600.125)
        XCTAssertEqual(TriliumSyncSession.timestamp(for: date), "2025-12-09 12:00:00.125Z")
    }

    func testLoginBodyNamesTrinotesSyncVersionAndThePullCursor() throws {
        let body = TriliumSyncSession.loginBody(timestamp: "t", hash: "h", pullCursor: 9042)
        XCTAssertEqual(body["timestamp"] as? String, "t")
        XCTAssertEqual(body["hash"] as? String, "h")
        XCTAssertEqual(body["syncVersion"] as? Int, 42)
        XCTAssertEqual(body["pullCursor"] as? Int64, 9042)

        XCTAssertNil(TriliumSyncSession.loginBody(timestamp: "t", hash: "h", pullCursor: nil)["pullCursor"])
        XCTAssertNil(TriliumSyncSession.loginBody(timestamp: "t", hash: "h", pullCursor: 0)["pullCursor"], "no cursor before the first pull")
    }

    // MARK: - Login refusals

    private func refusal(_ status: Int, _ body: String) -> SyncLoginRefusal? {
        TriliumSyncSession.loginRefusal(status: status, body: Data(body.utf8))
    }

    func testReadsRefusedSyncLogins() {
        XCTAssertEqual(
            refusal(400, #"{"message":"Non-matching sync versions, local is version 43, remote is 42. It is recommended to run same version of Trilium on both sides of sync."}"#),
            .versionMismatch(serverVersion: 43)
        )
        XCTAssertEqual(refusal(400, #"{"message":"Sync login credentials are incorrect. It looks like you're trying to sync two different initialized documents which is not possible."}"#), .wrongDocumentSecret)
        XCTAssertEqual(refusal(401, #"{"message":"Auth request time is out of sync, please check that both client and server have correct time. The difference between clocks has to be smaller than 5 minutes."}"#), .clockSkew)
        XCTAssertEqual(refusal(401, "Sync session not found"), .sessionRefused)
        XCTAssertNil(refusal(400, #"{"message":"Something else"}"#))
        XCTAssertNil(refusal(500, #"{"message":"Non-matching sync versions"}"#))
        XCTAssertNil(refusal(200, "{}"))
    }

    func testReadsTheServersSyncVersionFromItsMessage() {
        XCTAssertEqual(TriliumSyncSession.serverSyncVersion(in: "Non-matching sync versions, local is version 44, remote is 42."), 44)
        XCTAssertNil(TriliumSyncSession.serverSyncVersion(in: "Non-matching sync versions"))
    }

    // MARK: - Cookies

    func testKeepsTriliumsOwnCookiesOutOfSyncRequests() {
        XCTAssertTrue(TriliumSyncSession.isTriliumCookie("trilium.sid"))
        XCTAssertTrue(TriliumSyncSession.isTriliumCookie("_csrf"))
        XCTAssertTrue(TriliumSyncSession.isTriliumCookie("appSession"))
        XCTAssertTrue(TriliumSyncSession.isTriliumCookie("appSession.0"))
        XCTAssertFalse(TriliumSyncSession.isTriliumCookie("CF_Authorization"))
        XCTAssertFalse(TriliumSyncSession.isTriliumCookie("_oauth2_proxy"))
    }

    // MARK: - Sync seed

    func testSeedHeadersCarryThePasswordAndATrimmedCode() {
        let headers = TriliumSyncSession.seedHeaders(password: "pa:ss wörd", totp: " 123456 ")
        XCTAssertEqual(headers["trilium-cred"], Data("trinote:pa:ss wörd".utf8).base64EncodedString())
        XCTAssertEqual(headers["trilium-totp"], "123456")
        XCTAssertNil(TriliumSyncSession.seedHeaders(password: "p", totp: "  ")["trilium-totp"])
        XCTAssertNil(TriliumSyncSession.seedHeaders(password: "p", totp: nil)["trilium-totp"])
    }

    func testParsesTheSeedsDocumentIdAndSecret() {
        let json = #"{"options":[null,{"name":"documentId","value":"doc1"},{"name":"documentSecret","value":"s3cret"}],"syncVersion":42}"#
        let seed = TriliumSyncSession.parseSeed(Data(json.utf8))
        XCTAssertEqual(seed?.documentId, "doc1")
        XCTAssertEqual(seed?.documentSecret, "s3cret")

        XCTAssertNil(TriliumSyncSession.parseSeed(Data(#"{"options":[{"name":"documentId","value":"doc1"}]}"#.utf8)))
        XCTAssertNil(TriliumSyncSession.parseSeed(Data(#"{"options":[{"name":"documentSecret","value":""}]}"#.utf8)))
        XCTAssertNil(TriliumSyncSession.parseSeed(Data("Incorrect password".utf8)))
    }

    func testReadsTheSeedsPlainTextRefusals() {
        func refusal(_ status: Int, _ text: String) -> APIError {
            TriliumSyncSession.seedRefusal(status: status, body: Data(text.utf8))
        }
        guard case .totpRequired = refusal(401, "TOTP token is required") else { return XCTFail() }
        guard case .totpInvalid = refusal(401, "Incorrect TOTP token") else { return XCTFail() }
        guard case .syncLoginRefused(.wrongPassword) = refusal(401, "Incorrect password") else { return XCTFail() }
        guard case .syncLoginRefused(.noPassword) = refusal(400, "Password has not been set yet. Please set a password and try again.") else {
            return XCTFail()
        }
        guard case .secondFactorRefused(.unreadable) = refusal(401, "The second factor cannot be checked. Restart the server with TRILIUM_RESET_SECOND_FACTOR to remove it.") else {
            return XCTFail()
        }
        guard case .secondFactorRefused(.wait(let until)) = refusal(429, "Too many wrong codes. Try again after 2026-12-09T12:30:00.000Z.") else {
            return XCTFail()
        }
        XCTAssertNotNil(until)
        guard case .notFound = refusal(404, "") else { return XCTFail() }
        guard case .syncLoginRefused(.serverMessage("Not ready")) = refusal(400, "Not ready") else { return XCTFail() }
        guard case .serverError(statusCode: 502, message: nil) = refusal(502, "<html>Bad gateway</html>") else { return XCTFail() }
    }

    // MARK: - Second-factor refusals at sign-in

    func testLoginReasonsBecomeSecondFactorRefusals() {
        let wait = TriliumClient.detectLoginFailure(
            from: Data(#"{"success":false,"factor":"totp","reason":"wait","waitUntil":1765281600000}"#.utf8),
            submittedTotpToken: true
        )
        XCTAssertEqual(wait, .refused(.wait(until: Date(timeIntervalSince1970: 1_765_281_600))))
        XCTAssertEqual(
            TriliumClient.detectLoginFailure(from: Data(#"{"success":false,"factor":"totp","reason":"step-ahead"}"#.utf8), submittedTotpToken: true),
            .refused(.stepAhead(until: nil))
        )
        XCTAssertEqual(
            TriliumClient.detectLoginFailure(from: Data(#"{"success":false,"factor":"totp","reason":"unreadable"}"#.utf8), submittedTotpToken: false),
            .refused(.unreadable)
        )
        XCTAssertEqual(
            TriliumClient.detectLoginFailure(from: Data(#"{"success":false,"factor":"totp","reason":"removed"}"#.utf8), submittedTotpToken: true),
            .refused(.removed)
        )
        // Without a reason, a wrong code is still a wrong code.
        XCTAssertEqual(
            TriliumClient.detectLoginFailure(from: Data(#"{"success":false,"factor":"totp"}"#.utf8), submittedTotpToken: true),
            .invalid
        )
        XCTAssertEqual(
            TriliumClient.detectLoginFailure(from: Data(#"{"success":false,"factor":"totp","reason":"later-reason"}"#.utf8), submittedTotpToken: false),
            .required
        )
    }

    func testOnlyAnUnreadableSecondFactorStopsCodeEntry() {
        XCTAssertTrue(SecondFactorRefusal.unreadable.blocksCodeEntry)
        XCTAssertFalse(SecondFactorRefusal.removed.blocksCodeEntry, "the reset words go in the code field")
        XCTAssertFalse(SecondFactorRefusal.wait(until: nil).blocksCodeEntry)
    }

    // MARK: - Gate

    func testSyncSessionGateFollowsTheSyncVersion() {
        func info(_ sync: Int?) -> AppInfoResponse {
            AppInfoResponse(appVersion: "0.108.0", dbVersion: 248, syncVersion: sync, buildDate: nil, buildRevision: nil, dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil)
        }
        XCTAssertTrue(TriliumServerCompatibility.usesSyncV42(info(42)))
        XCTAssertTrue(TriliumServerCompatibility.usesSyncV42(info(43)))
        XCTAssertFalse(TriliumServerCompatibility.usesSyncV42(info(41)))
        XCTAssertFalse(TriliumServerCompatibility.usesSyncV42(info(nil)))
        XCTAssertFalse(TriliumServerCompatibility.usesSyncV42(nil))
        XCTAssertFalse(TriliumServerCompatibility.usesV0109(info(42)), "Trilium's main branch before the release of v0.109")
        XCTAssertEqual(TriliumSyncProtocol.version, 42)
    }
}
