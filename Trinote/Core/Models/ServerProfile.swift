import Foundation
import SwiftData

@Model
final class ServerProfile {
    @Attribute(.unique) var id: String
    var name: String
    var baseURL: String
    var isActive: Bool
    var dateAdded: Date
    var lastConnected: Date?
    /// How the user last signed in — used to offer SSO reconnect when the session expires.
    var authMethodRaw: String = ServerAuthMethod.password.rawValue
    /// Optional second address for the same server, used on the Wi-Fi networks in `homeWiFiNames` (issue #6, like
    /// Home Assistant's Internal URL). nil or blank: the feature is off and `baseURL` (the External URL) is used
    /// everywhere, exactly as before.
    var internalBaseURL: String?
    /// Wi-Fi network names (SSIDs) on which `internalBaseURL` is tried first.
    var homeWiFiNames: [String] = []
    /// Also try `internalBaseURL` first while a VPN looks active (a guess; see `CurrentNetworkInfo.isVPNActive`).
    var useInternalURLOnVPN: Bool = false

    var authMethod: ServerAuthMethod {
        get { ServerAuthMethod(rawValue: authMethodRaw) ?? .password }
        set { authMethodRaw = newValue.rawValue }
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        baseURL: String,
        isActive: Bool = false,
        dateAdded: Date = .now,
        lastConnected: Date? = nil,
        authMethod: ServerAuthMethod = .password
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.isActive = isActive
        self.dateAdded = dateAdded
        self.lastConnected = lastConnected
        self.authMethodRaw = authMethod.rawValue
    }

    var url: URL? {
        URL(string: normalizedBaseURL)
    }

    var normalizedBaseURL: String {
        Self.normalize(baseURL)
    }

    /// The Internal URL, normalized like `normalizedBaseURL`; nil when none is set.
    var normalizedInternalBaseURL: String? {
        guard let raw = internalBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let normalized = Self.normalize(raw)
        return normalized == normalizedBaseURL ? nil : normalized
    }

    var internalURL: URL? {
        normalizedInternalBaseURL.flatMap(URL.init(string:))
    }

    /// Whether an Internal URL is set. Without one nothing about the network is read and only `url` is used.
    var hasInternalAddress: Bool {
        internalURL != nil
    }

    /// The External URL plus the Internal URL when one is set: every address this server's session may be used on.
    var allBaseURLs: [URL] {
        [url, internalURL].compactMap { $0 }
    }

    static func normalize(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.hasPrefix("http://") && !url.hasPrefix("https://") {
            url = "https://" + url
        }
        while url.hasSuffix("/") {
            url.removeLast()
        }
        return url
    }
}
