import CoreLocation
import Foundation
import NetworkExtension

/// Whether iOS will tell Trinote the Wi-Fi network's name. It does only with Location access (precise), and only
/// with the Access WiFi Information entitlement.
enum WiFiNameAccess: Equatable {
    case allowed
    /// Location access hasn't been asked for yet.
    case notAsked
    /// Location access is off for Trinote, restricted, or off for the whole phone.
    case denied
    /// Approximate location only: iOS then withholds the Wi-Fi name.
    case approximate
}

/// What the Internal URL choice needs to know about the network the phone is on (issue #6). Read only for a server
/// that has an Internal URL; a protocol so tests can stand in for the phone.
@MainActor
protocol CurrentNetworkReading: AnyObject {
    var wifiNameAccess: WiFiNameAccess { get }
    /// The current Wi-Fi network's name, or nil when not on Wi-Fi or iOS won't say.
    func currentWiFiName() async -> String?
    /// A best guess at whether a VPN is on.
    func isVPNActive() -> Bool
    /// Asks for When-In-Use location access when it hasn't been asked yet, then returns the outcome.
    func requestWiFiNameAccess() async -> WiFiNameAccess
}

@MainActor
final class CurrentNetworkInfo: NSObject, CurrentNetworkReading, CLLocationManagerDelegate {
    static let shared = CurrentNetworkInfo()

    /// Created on first use, so a server without an Internal URL never touches Core Location.
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var accessWaiters: [CheckedContinuation<WiFiNameAccess, Never>] = []

    var wifiNameAccess: WiFiNameAccess {
        switch manager.authorizationStatus {
        case .notDetermined:
            return .notAsked
        case .authorizedWhenInUse, .authorizedAlways:
            return manager.accuracyAuthorization == .reducedAccuracy ? .approximate : .allowed
        default:
            return .denied
        }
    }

    func currentWiFiName() async -> String? {
        guard wifiNameAccess == .allowed else { return nil }
        let network = await NEHotspotNetwork.fetchCurrent()
        let ssid = network?.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        return ssid?.isEmpty == false ? ssid : nil
    }

    /// iOS has no public "is a VPN on" call. The system proxy settings list a scoped entry for each active network
    /// interface, and VPN tunnels show up there as `utun`, `ipsec`, `ppp`, `tap` or `tun` interfaces. A widely used
    /// guess, not a guarantee; it only matters when the server's "Use Internal URL While a VPN Is On" is on.
    func isVPNActive() -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any]
        else { return false }
        return Self.containsVPNInterface(Array(scoped.keys))
    }

    nonisolated static func containsVPNInterface(_ interfaceNames: [String]) -> Bool {
        let prefixes = ["utun", "ipsec", "ppp", "tap", "tun"]
        return interfaceNames.contains { name in
            let lower = name.lowercased()
            return prefixes.contains { lower.hasPrefix($0) }
        }
    }

    func requestWiFiNameAccess() async -> WiFiNameAccess {
        guard wifiNameAccess == .notAsked else { return wifiNameAccess }
        return await withCheckedContinuation { continuation in
            accessWaiters.append(continuation)
            guard accessWaiters.count == 1 else { return }
            // Continues in `locationManagerDidChangeAuthorization`.
            manager.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let access = self.wifiNameAccess
            guard access != .notAsked, !self.accessWaiters.isEmpty else { return }
            let waiters = self.accessWaiters
            self.accessWaiters = []
            for waiter in waiters {
                waiter.resume(returning: access)
            }
        }
    }
}

// MARK: - Choosing the address

enum ServerAddressKind: String, Equatable {
    case external
    case `internal`
}

struct ServerAddress: Equatable {
    let url: URL
    let kind: ServerAddressKind
}

/// Which of a server's addresses to try, in order (issue #6, like Home Assistant's Internal URL).
enum ServerAddressChooser {
    /// The network the choice was made on, for remembering that the Internal URL didn't answer there.
    struct NetworkKey: Equatable {
        let value: String
    }

    /// External only, unless an Internal URL is set and the phone is on one of the home networks (or on a VPN with
    /// the VPN option on), when the Internal URL comes first, unless it already failed on this network. The External
    /// URL is always last, so it is the fallback.
    static func candidates(
        externalURL: URL,
        internalURL: URL?,
        homeWiFiNames: [String],
        useInternalURLOnVPN: Bool,
        wifiName: String?,
        isVPNActive: Bool,
        internalFailedOnThisNetwork: Bool
    ) -> [ServerAddress] {
        let external = ServerAddress(url: externalURL, kind: .external)
        guard let internalURL, internalURL != externalURL, !internalFailedOnThisNetwork else { return [external] }
        let onHomeWiFi = wifiName.map { isHomeNetwork($0, homeWiFiNames: homeWiFiNames) } ?? false
        let onVPN = useInternalURLOnVPN && isVPNActive
        guard onHomeWiFi || onVPN else { return [external] }
        return [ServerAddress(url: internalURL, kind: .internal), external]
    }

    /// Exact match after trimming, as Home Assistant does: network names are case-sensitive.
    static func isHomeNetwork(_ wifiName: String, homeWiFiNames: [String]) -> Bool {
        let name = wifiName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return homeWiFiNames.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == name }
    }

    /// The addresses to try for `profile` on the current network. Without an Internal URL this is the External URL
    /// alone, and `reader` is never asked anything (no Wi-Fi name read, no Location use, no VPN guess).
    @MainActor
    static func candidates(
        for profile: ServerProfile,
        reader: CurrentNetworkReading,
        internalFailedOn failedKey: NetworkKey?
    ) async -> (addresses: [ServerAddress], networkKey: NetworkKey?) {
        guard let externalURL = profile.url else { return ([], nil) }
        guard profile.hasInternalAddress, let internalURL = profile.internalURL else {
            return ([ServerAddress(url: externalURL, kind: .external)], nil)
        }
        let homeNames = profile.homeWiFiNames
        let wifiName = homeNames.isEmpty ? nil : await reader.currentWiFiName()
        let isVPN = profile.useInternalURLOnVPN ? reader.isVPNActive() : false
        let key: NetworkKey?
        if let wifiName {
            key = NetworkKey(value: "wifi:\(wifiName)")
        } else if isVPN {
            key = NetworkKey(value: "vpn")
        } else {
            key = nil
        }
        let addresses = candidates(
            externalURL: externalURL,
            internalURL: internalURL,
            homeWiFiNames: homeNames,
            useInternalURLOnVPN: profile.useInternalURLOnVPN,
            wifiName: wifiName,
            isVPNActive: isVPN,
            internalFailedOnThisNetwork: key != nil && key == failedKey
        )
        return (addresses, key)
    }
}
