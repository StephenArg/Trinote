import XCTest
@testable import Trinote

/// Issue #6: a server's optional Internal URL, used on home Wi-Fi networks, with the External URL as fallback.
@MainActor
final class InternalAddressTests: XCTestCase {
    private let external = URL(string: "https://notes.issue6.test")!
    private let internalURL = URL(string: "http://192.168.77.6:8080")!

    /// Stands in for the phone's network; counts every question so tests can prove nothing was asked.
    private final class FakeNetworkReader: CurrentNetworkReading {
        var wifiName: String?
        var vpn = false
        var access: WiFiNameAccess = .allowed
        var questions = 0

        var wifiNameAccess: WiFiNameAccess {
            questions += 1
            return access
        }

        func currentWiFiName() async -> String? {
            questions += 1
            return wifiName
        }

        func isVPNActive() -> Bool {
            questions += 1
            return vpn
        }

        func requestWiFiNameAccess() async -> WiFiNameAccess {
            questions += 1
            return access
        }
    }

    override func tearDown() {
        let jar = HTTPCookieStorage.shared
        for cookie in jar.cookies ?? [] where cookie.domain.contains("issue6.test") || cookie.domain.contains("192.168.77.6") {
            jar.deleteCookie(cookie)
        }
        super.tearDown()
    }

    private func profile(internal internalAddress: String? = nil, homes: [String] = [], vpn: Bool = false) -> ServerProfile {
        let profile = ServerProfile(name: "Home", baseURL: external.absoluteString)
        profile.internalBaseURL = internalAddress
        profile.homeWiFiNames = homes
        profile.useInternalURLOnVPN = vpn
        return profile
    }

    // MARK: - Profile

    func testInternalAddressIsOffByDefault() {
        let profile = profile()
        XCTAssertNil(profile.internalBaseURL)
        XCTAssertTrue(profile.homeWiFiNames.isEmpty)
        XCTAssertFalse(profile.useInternalURLOnVPN)
        XCTAssertFalse(profile.hasInternalAddress)
        XCTAssertEqual(profile.allBaseURLs, [external])
    }

    func testBlankOrSameInternalAddressCountsAsNone() {
        XCTAssertFalse(profile(internal: "   ").hasInternalAddress)
        XCTAssertFalse(profile(internal: "notes.issue6.test/").hasInternalAddress)
        let set = profile(internal: "http://192.168.77.6:8080/")
        XCTAssertEqual(set.internalURL, internalURL)
        XCTAssertEqual(set.allBaseURLs, [external, internalURL])
    }

    // MARK: - Choosing

    func testWithoutInternalURLTheNetworkIsNeverRead() async {
        let reader = FakeNetworkReader()
        reader.wifiName = "Home"
        reader.vpn = true
        let result = await ServerAddressChooser.candidates(
            for: profile(homes: ["Home"], vpn: true),
            reader: reader,
            internalFailedOn: nil
        )
        XCTAssertEqual(result.addresses, [ServerAddress(url: external, kind: .external)])
        XCTAssertEqual(reader.questions, 0)
    }

    func testHomeWiFiPutsInternalFirstThenExternal() async {
        let reader = FakeNetworkReader()
        reader.wifiName = "Home"
        let result = await ServerAddressChooser.candidates(
            for: profile(internal: internalURL.absoluteString, homes: ["Home"]),
            reader: reader,
            internalFailedOn: nil
        )
        XCTAssertEqual(result.addresses, [
            ServerAddress(url: internalURL, kind: .internal),
            ServerAddress(url: external, kind: .external),
        ])
        XCTAssertEqual(result.networkKey, ServerAddressChooser.NetworkKey(value: "wifi:Home"))
    }

    func testOtherWiFiOrNoNameUsesExternalOnly() async {
        let reader = FakeNetworkReader()
        let profile = profile(internal: internalURL.absoluteString, homes: ["Home"])
        reader.wifiName = "Café"
        var result = await ServerAddressChooser.candidates(for: profile, reader: reader, internalFailedOn: nil)
        XCTAssertEqual(result.addresses.map(\.kind), [.external])
        // No Location access, cellular: iOS gives no name.
        reader.wifiName = nil
        result = await ServerAddressChooser.candidates(for: profile, reader: reader, internalFailedOn: nil)
        XCTAssertEqual(result.addresses.map(\.kind), [.external])
    }

    func testNetworkNamesMatchExactlyAfterTrimming() {
        XCTAssertTrue(ServerAddressChooser.isHomeNetwork(" Home ", homeWiFiNames: ["Home"]))
        XCTAssertFalse(ServerAddressChooser.isHomeNetwork("home", homeWiFiNames: ["Home"]))
        XCTAssertFalse(ServerAddressChooser.isHomeNetwork("", homeWiFiNames: [""]))
    }

    func testVPNOptionOnlyWhenTurnedOn() async {
        let reader = FakeNetworkReader()
        reader.vpn = true
        var result = await ServerAddressChooser.candidates(
            for: profile(internal: internalURL.absoluteString),
            reader: reader,
            internalFailedOn: nil
        )
        XCTAssertEqual(result.addresses.map(\.kind), [.external])
        result = await ServerAddressChooser.candidates(
            for: profile(internal: internalURL.absoluteString, vpn: true),
            reader: reader,
            internalFailedOn: nil
        )
        XCTAssertEqual(result.addresses.map(\.kind), [.internal, .external])
    }

    func testInternalSkippedOnNetworkWhereItFailed() async {
        let reader = FakeNetworkReader()
        reader.wifiName = "Home"
        let profile = profile(internal: internalURL.absoluteString, homes: ["Home"])
        var result = await ServerAddressChooser.candidates(
            for: profile,
            reader: reader,
            internalFailedOn: ServerAddressChooser.NetworkKey(value: "wifi:Home")
        )
        XCTAssertEqual(result.addresses.map(\.kind), [.external])
        // Another home network is tried again.
        result = await ServerAddressChooser.candidates(
            for: profile,
            reader: reader,
            internalFailedOn: ServerAddressChooser.NetworkKey(value: "wifi:Office")
        )
        XCTAssertEqual(result.addresses.map(\.kind), [.internal, .external])
    }

    func testVPNInterfaceGuess() {
        XCTAssertTrue(CurrentNetworkInfo.containsVPNInterface(["en0", "utun4"]))
        XCTAssertTrue(CurrentNetworkInfo.containsVPNInterface(["ipsec0"]))
        XCTAssertFalse(CurrentNetworkInfo.containsVPNInterface(["en0", "pdp_ip0"]))
    }

    // MARK: - Falling back

    private func client(_ url: URL) -> TriliumClient {
        TriliumClient(baseURL: url, otherAddresses: [external, internalURL], externalBaseURL: external)
    }

    func testUnreachableInternalFallsBackToExternal() async throws {
        var tried: [URL] = []
        var timeouts: [TimeInterval] = []
        let result = try await TriliumSessionFactory.restoreSession(
            trying: [ServerAddress(url: internalURL, kind: .internal), ServerAddress(url: external, kind: .external)],
            startingWith: client(internalURL),
            timeout: 12,
            makeClient: { self.client($0) },
            restore: { candidate, timeout in
                tried.append(candidate.baseURL)
                timeouts.append(timeout)
                if candidate.baseURL == self.internalURL { throw APIError.connectionRefused }
            }
        )
        XCTAssertEqual(tried, [internalURL, external])
        XCTAssertEqual(timeouts, [TriliumSessionFactory.internalAddressCheckSeconds, 12])
        XCTAssertEqual(result.address.kind, .external)
        XCTAssertEqual(result.client.baseURL, external)
        XCTAssertTrue(result.internalAddressFailed)
    }

    func testRefusedSessionOnInternalIsNotHiddenByFallback() async {
        var tried: [URL] = []
        do {
            _ = try await TriliumSessionFactory.restoreSession(
                trying: [ServerAddress(url: internalURL, kind: .internal), ServerAddress(url: external, kind: .external)],
                startingWith: client(internalURL),
                timeout: 12,
                makeClient: { self.client($0) },
                restore: { candidate, _ in
                    tried.append(candidate.baseURL)
                    throw APIError.unauthorized
                }
            )
            XCTFail("expected the refusal")
        } catch {
            XCTAssertEqual(tried, [internalURL])
        }
    }

    func testSingleAddressUsesTheGivenClientOnly() async throws {
        let start = TriliumClient(baseURL: external)
        var built = 0
        var timeouts: [TimeInterval] = []
        let result = try await TriliumSessionFactory.restoreSession(
            trying: [ServerAddress(url: external, kind: .external)],
            startingWith: start,
            timeout: 12,
            makeClient: { built += 1; return TriliumClient(baseURL: $0) },
            restore: { _, timeout in timeouts.append(timeout) }
        )
        XCTAssertTrue(result.client === start)
        XCTAssertEqual(built, 0)
        XCTAssertEqual(timeouts, [12])
    }

    // MARK: - Cookies on both addresses

    private func archive(_ cookies: [[HTTPCookiePropertyKey: Any]]) throws -> Data {
        try XCTUnwrap(TriliumCookieArchive.export(cookies: cookies.compactMap(HTTPCookie.init(properties:)), for: external))
    }

    func testSessionMovesToInternalHostAndProxyCookiesStay() throws {
        let data = try archive([
            [.name: "trilium.sid", .value: "s1", .domain: "notes.issue6.test", .path: "/", .secure: "TRUE"],
            [.name: "CF_Authorization", .value: "cf", .domain: "notes.issue6.test", .path: "/", .secure: "TRUE"],
        ])
        let client = client(internalURL)
        TriliumCookieArchive.load(into: .shared, data: data, defaultURL: internalURL, otherAddresses: [external])
        let internalCookies = HTTPCookieStorage.shared.cookies(for: internalURL) ?? []
        XCTAssertEqual(internalCookies.first { $0.name == "trilium.sid" }?.value, "s1")
        XCTAssertFalse(internalCookies.contains { $0.name == "CF_Authorization" })
        XCTAssertFalse(internalCookies.first { $0.name == "trilium.sid" }?.isSecure ?? true, "http address gets the cookie")
        let externalCookies = HTTPCookieStorage.shared.cookies(for: external) ?? []
        XCTAssertTrue(externalCookies.contains { $0.name == "CF_Authorization" })
        XCTAssertEqual(client.externalBaseURL, external)
    }

    func testExportOnInternalKeepsExternalProxyCookies() throws {
        let jar = HTTPCookieStorage.shared
        jar.setCookie(HTTPCookie(properties: [.name: "trilium.sid", .value: "s2", .domain: "192.168.77.6", .path: "/"])!)
        jar.setCookie(HTTPCookie(properties: [.name: "CF_Authorization", .value: "cf", .domain: "notes.issue6.test", .path: "/"])!)
        jar.setCookie(HTTPCookie(properties: [.name: "trilium.sid", .value: "old", .domain: "notes.issue6.test", .path: "/"])!)
        let data = try XCTUnwrap(TriliumCookieArchive.export(from: jar, for: internalURL, otherAddresses: [external]))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let pairs = Set(raw.compactMap { dict -> String? in
            guard let name = dict["Name"] as? String, let value = dict["Value"] as? String else { return nil }
            return "\(name)=\(value)"
        })
        XCTAssertEqual(pairs, ["trilium.sid=s2", "CF_Authorization=cf"])
    }

    func testOneAddressLoadsCookiesAsBefore() throws {
        let data = try archive([[.name: "trilium.sid", .value: "s3", .domain: "notes.issue6.test", .path: "/"]])
        TriliumCookieArchive.load(into: .shared, data: data, defaultURL: external)
        XCTAssertEqual((HTTPCookieStorage.shared.cookies(for: external) ?? []).first { $0.name == "trilium.sid" }?.value, "s3")
        XCTAssertFalse((HTTPCookieStorage.shared.cookies ?? []).contains { $0.domain == "192.168.77.6" })
    }

    func testCloudflareCredentialsNotSentToInternalAddress() async {
        let credentials = CloudflareAccessCredentials(clientId: "id.access", clientSecret: "secret")
        let onInternal = await TriliumSessionFactory.makeClient(
            baseURL: internalURL,
            profileId: "issue6-test",
            persistedCookieData: nil,
            pendingCloudflareAccessCredentials: credentials,
            skipBootstrapWithoutOIDCSession: false,
            addresses: [external, internalURL]
        )
        XCTAssertNil(onInternal.cloudflareAccessCredentials)
        let onExternal = await TriliumSessionFactory.makeClient(
            baseURL: external,
            profileId: "issue6-test",
            persistedCookieData: nil,
            pendingCloudflareAccessCredentials: credentials,
            skipBootstrapWithoutOIDCSession: false,
            addresses: [external, internalURL]
        )
        XCTAssertNotNil(onExternal.cloudflareAccessCredentials)
    }
}
