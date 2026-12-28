import Foundation

/// Whether a server answered when Trinote last checked, kept between launches (UserDefaults, per server profile).
/// A launch away from the server's network (a VPN that is off, say) then starts from the cache at once instead of
/// treating the server as reachable until the launch check gives up.
enum ServerReachabilityMemory {
    private static func key(profileId: String) -> String {
        "trinote.serverUnreachable." + profileId
    }

    static func wasUnreachable(profileId: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(profileId: profileId))
    }

    static func remember(unreachable: Bool, profileId: String, defaults: UserDefaults = .standard) {
        if unreachable {
            defaults.set(true, forKey: key(profileId: profileId))
        } else {
            defaults.removeObject(forKey: key(profileId: profileId))
        }
    }

    static func forget(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileId: profileId))
    }
}

/// The version each server last reported, so what a server's version decides (which note formats it knows, which
/// screens to show) is the same when Trinote starts without a connection.
enum ServerVersionMemory {
    private static func key(profileId: String) -> String {
        "trinote.serverVersion." + profileId
    }

    static func version(profileId: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(profileId: profileId))
    }

    static func remember(_ version: String, profileId: String, defaults: UserDefaults = .standard) {
        guard !version.isEmpty, defaults.string(forKey: key(profileId: profileId)) != version else { return }
        defaults.set(version, forKey: key(profileId: profileId))
    }

    static func forget(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileId: profileId))
    }
}
