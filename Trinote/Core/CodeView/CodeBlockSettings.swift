import Foundation

/// A code block's own settings, as Trilium v0.109 keeps them on the block. `nil` follows Trilium's options.
struct CodeBlockSettings: Equatable {
    /// Where a block narrower than the text sits. The raw values are Trilium's `data-position`.
    enum Position: String, CaseIterable, Identifiable {
        case center = ""
        case left
        case right
        case wrapLeft = "wrap-left"
        case wrapRight = "wrap-right"

        var id: String { rawValue }
    }

    /// Trilium's height for a block with a fixed size and no height of its own.
    static let defaultHeight = 20.0
    static let heights = 4.0...60.0
    static let widths = 20.0...100.0
    static let tabWidths = [2, 3, 4, 6, 8]

    static var automaticLanguageTitle: String {
        String(localized: "Auto-detected", comment: "Language of a code block that was never chosen: guessed from its text")
    }

    var wrapsLines: Bool?
    var showsLineNumbers: Bool?
    var tabWidth: Int?
    var isFixedSize = false
    var position = Position.center
    /// Percent of the text's width; `nil` is the full width.
    var width: Double?
    /// In lines of the note's text (`em`).
    var height = defaultHeight

    /// Sizes and positions this app has no control for (`300px`), written back until the user changes them.
    private var otherWidth: String?
    private var otherHeight: String?
    private var otherPosition: String?

    init() {}

    /// The `settings` of the editor's `codeBlockMenu` request.
    init(editorValues values: [String: Any]) {
        func text(_ name: String) -> String { (values[name] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        func flag(_ name: String) -> Bool? { ["true": true, "false": false][text(name)] }
        func size(_ name: String, unit: String) -> Double? {
            let value = text(name)
            return value.hasSuffix(unit) ? Double(value.dropLast(unit.count)) : nil
        }
        wrapsLines = flag("wrap")
        showsLineNumbers = flag("lineNumbers")
        tabWidth = Int(text("tabWidth"))
        isFixedSize = !["", "full"].contains(text("boxSize"))
        if let known = Position(rawValue: text("position")) { position = known } else { otherPosition = text("position") }
        if let percent = size("width", unit: "%") { width = percent } else if !text("width").isEmpty { otherWidth = text("width") }
        if let em = size("height", unit: "em") { height = em } else if !text("height").isEmpty { otherHeight = text("height") }
    }

    mutating func setWidth(_ percent: Double) {
        width = percent >= Self.widths.upperBound ? nil : percent.rounded()
        otherWidth = nil
    }

    mutating func setHeight(_ em: Double) {
        height = em.rounded()
        otherHeight = nil
    }

    mutating func setPosition(_ value: Position) {
        position = value
        otherPosition = nil
    }

    /// The argument of the editor's `setCodeBlockSettings`.
    var editorValues: [String: String] {
        func text(_ flag: Bool?) -> String { flag.map { $0 ? "true" : "false" } ?? "" }
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) }
        return [
            "wrap": text(wrapsLines),
            "lineNumbers": text(showsLineNumbers),
            "tabWidth": tabWidth.map(String.init) ?? "",
            "boxSize": isFixedSize ? "resizable" : "full",
            "position": otherPosition ?? position.rawValue,
            "width": otherWidth ?? width.map { number($0) + "%" } ?? "",
            "height": otherHeight ?? number(height) + "em",
        ]
    }
}
