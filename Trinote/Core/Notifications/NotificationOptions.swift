import Foundation

/// Trilium's synced notification and reminder options (`options_init.ts`), as last read from the server. Kept per
/// server so banners and reminders started in the background (no window, no options read) use them too.
struct NotificationOptions: Codable, Equatable, Sendable {
    static let soundEnabledName = "notificationSoundEnabled"
    static let disabledCategoriesName = "notificationDisabledCategories"
    static let reminderTimeZoneName = "reminderTimeZone"
    static let reminderAllDayTimeName = "reminderAllDayTime"
    /// Only on Trilium's main branch before the release of v0.109, which fixed the default at 10 minutes.
    static let reminderDefaultSnoozeName = "reminderDefaultSnooze"
    /// The release the server's update notice doesn't mention any more (Trilium v0.109+).
    static let skippedUpdateName = "skippedSoftwareUpdateVersion"

    /// Trilium's defaults.
    static let defaultAllDayTime = "09:00"
    static let defaultSnooze = "10m"

    var soundEnabled = true
    var disabledCategories: [String] = []
    /// An IANA zone name; empty until a device sets one (Trilium's web client writes the browser's zone).
    var reminderTimeZone = "" {
        didSet { rawTimeZone = nil }
    }
    var reminderAllDayTime = defaultAllDayTime {
        didSet { rawAllDayTime = nil }
    }
    var reminderDefaultSnooze = defaultSnooze
    /// The server has a default snooze to change.
    var hasDefaultSnooze: Bool?
    /// The two reminder options exactly as the server stores them (empty where it has none), since the ids of
    /// reminder cards hash them so. Nil after this device changed the option: it then stores what it wrote.
    private var rawTimeZone: String?
    private var rawAllDayTime: String?

    init() {}

    init(values: [String: String]) {
        if let sound = values[Self.soundEnabledName] { soundEnabled = sound != "false" }
        disabledCategories = Self.categories(fromJSON: values[Self.disabledCategoriesName])
        reminderTimeZone = values[Self.reminderTimeZoneName]?.trimmingCharacters(in: .whitespaces) ?? ""
        reminderAllDayTime = values[Self.reminderAllDayTimeName]?.nilIfEmpty ?? Self.defaultAllDayTime
        reminderDefaultSnooze = values[Self.reminderDefaultSnoozeName]?.nilIfEmpty ?? Self.defaultSnooze
        hasDefaultSnooze = values[Self.reminderDefaultSnoozeName] != nil
        rawTimeZone = values[Self.reminderTimeZoneName] ?? ""
        rawAllDayTime = values[Self.reminderAllDayTimeName] ?? ""
    }

    /// `reminderTimeZone` as stored, as the ids of reminder cards hash it.
    var storedTimeZone: String { rawTimeZone ?? reminderTimeZone }
    /// `reminderAllDayTime` as stored, as the ids of all-day reminder cards hash it.
    var storedAllDayTime: String { rawAllDayTime ?? reminderAllDayTime }

    /// The reminder zone when it is set and this device knows it.
    var timeZone: TimeZone? {
        reminderTimeZone.isEmpty ? nil : TimeZone(identifier: reminderTimeZone)
    }

    static func categories(fromJSON text: String?) -> [String] {
        guard let data = text?.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return list
    }

    static func categoriesJSON(_ categories: [String]) -> String {
        let data = (try? JSONEncoder().encode(categories)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Kept on the device

    private static func key(profileId: String) -> String { "notifications.options.\(profileId)" }

    static func cached(profileId: String, defaults: UserDefaults = .standard) -> NotificationOptions {
        guard let data = defaults.data(forKey: key(profileId: profileId)),
              let options = try? JSONDecoder().decode(NotificationOptions.self, from: data)
        else { return NotificationOptions() }
        return options
    }

    func save(profileId: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(profileId: profileId))
    }

    static func forget(profileId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileId: profileId))
    }
}
