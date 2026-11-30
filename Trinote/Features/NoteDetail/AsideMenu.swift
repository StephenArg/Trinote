import SwiftUI
import UIKit

/// What the editor's aside menu can do to a Trilium v0.108 aside block.
enum AsideMenuAction: Equatable {
    /// `""` is centred, which Trilium saves as no position.
    case position(String)
    /// `""` takes the background colour away.
    case color(String)
    case remove
}

/// The choices of the aside menu, as Trilium's aside toolbar has them: where the box sits and its background colour.
enum AsideOptions {
    struct Position: Equatable {
        let value: String
        let title: String
    }

    struct Swatch: Equatable {
        /// The colour as it is written into the aside's style.
        let value: String
        let name: String
    }

    /// On lines of its own.
    static var breakPositions: [Position] {
        [
            Position(value: "left", title: String(localized: "Align Left", comment: "Included note position")),
            Position(value: "", title: String(localized: "Align Center", comment: "Included note position")),
            Position(value: "right", title: String(localized: "Align Right", comment: "Included note position")),
        ]
    }

    /// With the text running beside it.
    static var wrapPositions: [Position] {
        [
            Position(value: "wrap-left", title: String(localized: "Align Left", comment: "Included note position")),
            Position(value: "wrap-right", title: String(localized: "Align Right", comment: "Included note position")),
        ]
    }

    /// Trilium's Dim grey (the colour of a new aside) and the brighter colours of its text editor palette.
    static var swatches: [Swatch] {
        [
            Swatch(value: "#555555", name: String(localized: "Dim Grey", comment: "Aside background colour")),
            Swatch(value: "#e6e6e6", name: String(localized: "Light Grey", comment: "Aside background colour")),
            Swatch(value: "#e64d4d", name: String(localized: "Red", comment: "Aside background colour")),
            Swatch(value: "#e6994d", name: String(localized: "Orange", comment: "Aside background colour")),
            Swatch(value: "#e6e64d", name: String(localized: "Yellow", comment: "Aside background colour")),
            Swatch(value: "#4de64d", name: String(localized: "Green", comment: "Aside background colour")),
            Swatch(value: "#4de6e6", name: String(localized: "Turquoise", comment: "Aside background colour")),
            Swatch(value: "#4d99e6", name: String(localized: "Blue", comment: "Aside background colour")),
            Swatch(value: "#994de6", name: String(localized: "Purple", comment: "Aside background colour")),
        ]
    }

    /// Whether `stored`, a colour as the aside's style has it, is the swatch `value`. Only the spelling this menu
    /// writes is known: a colour set in Trilium another way ticks nothing.
    static func isColor(_ stored: String, swatch value: String) -> Bool {
        normalized(stored) == normalized(value)
    }

    private static func normalized(_ color: String) -> String {
        color.lowercased().filter { !$0.isWhitespace }
    }

    /// A swatch's colour for drawing it, from its `#rrggbb` value.
    static func color(hex: String) -> Color {
        var value: UInt64 = 0
        Scanner(string: String(hex.dropFirst())).scanHexInt64(&value)
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

struct AsideMenuView: View {
    /// The aside's `data-position`, `""` when centred.
    let position: String
    /// Its background colour as stored, `""` when it has none.
    let color: String
    var onAction: (AsideMenuAction) -> Void
    var onHeightChange: (CGFloat) -> Void

    static let width: CGFloat = 260
    /// A first guess, until the menu has measured itself.
    static let preferredHeight: CGFloat = 470
    private static let rowHeight: CGFloat = 44
    private static let headerHeight: CGFloat = 30
    private static let swatchColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    /// The rows scroll, and their measured height becomes the popover's (see `IncludeEmbedMenuView`).
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header(String(localized: "Break Text", comment: "Included note position group: on lines of its own"))
                ForEach(AsideOptions.breakPositions, id: \.value) { option in
                    row(option.title, isChecked: option.value == position) { onAction(.position(option.value)) }
                }
                header(String(localized: "Wrap Text", comment: "Included note position group: text runs beside it"))
                ForEach(AsideOptions.wrapPositions, id: \.value) { option in
                    row(option.title, isChecked: option.value == position) { onAction(.position(option.value)) }
                }
                Divider()
                header(String(localized: "Background Color", comment: "Aside menu: the colour of the box"))
                swatchGrid
                Divider()
                row(String(localized: "Remove Aside", comment: "Aside menu: takes the box and its content out"), systemImage: "trash", isDestructive: true) {
                    onAction(.remove)
                }
            }
            .padding(.vertical, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                onHeightChange(height)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var swatchGrid: some View {
        LazyVGrid(columns: Self.swatchColumns, spacing: 10) {
            swatch(
                name: String(localized: "No Color", comment: "Aside menu: no background colour"),
                isChecked: color.isEmpty,
                action: { onAction(.color("")) }
            ) {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1)
                    .overlay {
                        Image(systemName: "circle.slash")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
            }
            ForEach(AsideOptions.swatches, id: \.value) { option in
                swatch(
                    name: option.name,
                    isChecked: AsideOptions.isColor(color, swatch: option.value),
                    action: { onAction(.color(option.value)) }
                ) {
                    Circle()
                        .fill(AsideOptions.color(hex: option.value))
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func swatch<Shape: View>(
        name: String,
        isChecked: Bool,
        action: @escaping () -> Void,
        @ViewBuilder shape: () -> Shape
    ) -> some View {
        Button(action: action) {
            shape()
                .frame(width: 34, height: 34)
                .overlay {
                    if isChecked {
                        Circle()
                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                            .padding(-4)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: Self.headerHeight, alignment: .leading)
    }

    private func row(
        _ title: String,
        systemImage: String? = nil,
        isChecked: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(isDestructive ? Color.red : Color.primary)
            .padding(.horizontal, 16)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
}

@MainActor
enum AsideMenuPresenter {
    /// `rect` is in `sourceView`'s coordinates. `onAction` runs after the menu closes.
    static func present(
        position: String,
        color: String,
        from sourceView: UIView,
        rect: CGRect,
        onAction: @escaping (AsideMenuAction) -> Void
    ) {
        IncludeEmbedMenuPresenter.presentMenu(
            from: sourceView,
            rect: rect,
            size: CGSize(width: AsideMenuView.width, height: AsideMenuView.preferredHeight)
        ) { dismissThen, setHeight in
            AsideMenuView(
                position: position,
                color: color,
                onAction: { action in dismissThen { onAction(action) } },
                onHeightChange: setHeight
            )
        }
    }
}
