import SwiftUI

/// Trilium's Always Light (`#alwaysLight`, v0.109): a canvas, spreadsheet or handwriting note that keeps its light
/// colours in the dark appearance.
enum AlwaysLight {
    static let labelName = "alwaysLight"

    static var title: String {
        String(localized: "Always Light", comment: "Note menu switch: the note keeps its light colours in the dark appearance (Trilium's wording)")
    }

    /// The notes Trilium offers it for.
    static func applies(to note: NoteItem) -> Bool {
        note.type == .canvas || note.type == .spreadsheet || note.isHandwriting
    }
}

extension NoteItem {
    /// Whether a boolean label holds: the note's own, else one it inherits. `#name=false` turns an inherited one off.
    func isLabelTruthy(_ name: String) -> Bool {
        func label(in attributes: [AttributeItem]) -> AttributeItem? {
            attributes.first { $0.type == .label && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard let label = label(in: attributes) ?? label(in: inheritedAttributes) else { return false }
        return label.value != "false"
    }

    var isAlwaysLight: Bool { AlwaysLight.applies(to: self) && isLabelTruthy(AlwaysLight.labelName) }
}

private struct LightPaper: ViewModifier {
    let isOn: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, isOn ? .light : colorScheme)
            .background { if isOn { Color.white } }
    }
}

extension View {
    /// Draws the content in the light appearance, on white, when `isOn`.
    func lightPaper(_ isOn: Bool) -> some View { modifier(LightPaper(isOn: isOn)) }
}
