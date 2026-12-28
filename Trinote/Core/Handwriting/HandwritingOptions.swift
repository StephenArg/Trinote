import Foundation

/// Trilium's synced options for handwriting: the colours to pick from, and the hand that writes.
struct HandwritingOptions: Codable, Equatable {
    static let colorsName = "handwritingColors"
    static let handName = "handwritingHand"
    static let cache = ServerOptionsCache<HandwritingOptions>(name: "handwritingOptions")

    /// Trilium's own ink colours (`DEFAULT_COLOR_PALETTE`); the pen also has the theme's text colour.
    static let defaultColors = [
        "#e64d4d", "#e6994d", "#e5e64d", "#99e64d", "#4de64d", "#4de699", "#4de5e6", "#4d99e6", "#4d4de6", "#994de6", "#e64db3",
    ]

    /// `nil` for Trilium's own; an empty list leaves only the text colour and a custom one.
    var colors: [String]?
    var isLeftHanded = false

    var palette: [String] { colors ?? Self.defaultColors }

    init(colors: [String]? = nil, isLeftHanded: Bool = false) {
        self.colors = colors
        self.isLeftHanded = isLeftHanded
    }

    init(values: [String: String]) {
        colors = Self.colors(from: values[Self.colorsName] ?? "")
        isLeftHanded = values[Self.handName] == "left"
    }

    /// The option's `#rrggbb` colours in lower case, each once. `nil` when it is unset, unreadable or has none usable.
    static func colors(from text: String) -> [String]? {
        guard let data = text.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        if list.isEmpty { return [] }
        var seen = Set<String>()
        let colors = list.compactMap { ($0 as? String)?.lowercased() }
            .filter { $0.wholeMatch(of: /#[0-9a-f]{6}/) != nil && seen.insert($0).inserted }
        return colors.isEmpty ? nil : colors
    }

    /// What `PUT /api/options` takes.
    var optionValues: [String: String] {
        let text = colors.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        return [Self.colorsName: text ?? "", Self.handName: isLeftHanded ? "left" : "right"]
    }
}

/// The colours and thicknesses last used, kept on the device.
struct InkToolSettings: Codable, Equatable {
    private static let key = "handwritingInkSettings"
    /// The thinnest and the thickest ink.
    static let sizes = 1.0...12.0

    /// `nil` is the theme's text colour.
    var penColor: String?
    var penSize = 3.0
    var highlighterColor = "#e5e64d"
    var highlighterSize = 4.0
    /// The colour last picked with the colour picker.
    var customColor: String?

    static func saved(defaults: UserDefaults = .standard) -> InkToolSettings {
        guard let data = defaults.data(forKey: key), var settings = try? JSONDecoder().decode(InkToolSettings.self, from: data) else { return InkToolSettings() }
        if !sizes.contains(settings.penSize) { settings.penSize = InkToolSettings().penSize }
        if !sizes.contains(settings.highlighterSize) { settings.highlighterSize = InkToolSettings().highlighterSize }
        return settings
    }

    func save(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
