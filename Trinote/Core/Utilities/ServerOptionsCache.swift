import Foundation

/// Some of a server's options, remembered per server so they apply offline too. The active server's are also kept under
/// a key of their own, so that a view can follow them with `@AppStorage` without knowing about servers.
struct ServerOptionsCache<Value: Codable> {
    let name: String

    var activeKey: String { "\(name).active" }
    private func key(profileId: String) -> String { "\(name)-\(profileId)" }

    /// The server became the active one: its remembered options apply until they are read again.
    func activate(profileId: String?, defaults: UserDefaults = .standard) {
        setActive(profileId.flatMap { defaults.string(forKey: key(profileId: $0)) }, defaults: defaults)
    }

    func save(_ value: Value, profileId: String, defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return }
        defaults.set(text, forKey: key(profileId: profileId))
        setActive(text, defaults: defaults)
    }

    func forget(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileId: profileId))
    }

    /// What is stored under `activeKey`, `nil` when nothing (readable) is.
    func value(from text: String?) -> Value? {
        text?.data(using: .utf8).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    /// The active server's.
    func active(defaults: UserDefaults = .standard) -> Value? {
        value(from: defaults.string(forKey: activeKey))
    }

    /// Written only when it differs: every view that follows it redraws when it changes.
    private func setActive(_ text: String?, defaults: UserDefaults) {
        guard defaults.string(forKey: activeKey) != text else { return }
        defaults.set(text, forKey: activeKey)
    }
}
