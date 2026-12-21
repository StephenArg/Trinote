import SwiftUI
import UIKit
import CoreText

/// Cached icon data for list rows that resolve from SwiftData (recents, favorites, tabs).
struct NoteRowIconContext: Sendable {
    let iconClass: String?
    let fallbackNoteType: NoteType
}

enum NoteIconSize {
    case compact
    case regular
    case title
    case picker

    var pointSize: CGFloat {
        switch self {
        case .compact: return 16
        case .regular: return 20
        case .title: return 22
        case .picker: return 30
        }
    }

    var relativeTextStyle: Font.TextStyle {
        switch self {
        case .compact: return .callout
        case .regular: return .body
        case .title: return .title2
        case .picker: return .title
        }
    }

    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .compact: return .callout
        case .regular: return .body
        case .title: return .title2
        case .picker: return .title1
        }
    }
}

/// Renders a Trilium note icon from `#iconClass` (Boxicons, or one of the server's icon packs) or falls back to the
/// note-type SF Symbol.
struct NoteIconView: View {
    let iconClass: String?
    let fallbackNoteType: NoteType
    var size: NoteIconSize = .regular
    var foregroundStyle: Color = .primary

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let boxiconsAvailable: Bool = UIFont(name: BoxiconsCatalog.fontPostScriptName, size: 12) != nil

    var body: some View {
        // Reading the revision redraws icons once the server's icon packs are read.
        let _ = IconPackStore.shared.revision
        if let icon = Self.renderableIcon(from: iconClass) {
            if let pack = icon.pack {
                let pointSize = scaledPointSize
                Text(icon.glyph)
                    .font(Font(pack.font.font(size: pointSize) as CTFont))
                    .offset(y: pack.verticalOffset(size: pointSize))
                    .foregroundStyle(foregroundStyle)
            } else {
                Text(icon.glyph)
                    .font(.custom(BoxiconsCatalog.fontPostScriptName, size: size.pointSize, relativeTo: size.relativeTextStyle))
                    .foregroundStyle(foregroundStyle)
            }
        } else {
            Image(systemName: fallbackNoteType.iconName)
                .font(iconFont)
                .foregroundStyle(foregroundStyle)
        }
    }

    /// The icon when its font is there and draws it; otherwise nil (use the note-type fallback).
    static func renderableIcon(from iconClass: String?) -> ResolvedIcon? {
        guard let icon = IconClassResolver.resolve(iconClass) else { return nil }
        if icon.isBoxicons {
            guard boxiconsAvailable, let character = icon.glyph.first, character.isContainedInBoxiconsFont else { return nil }
        }
        return icon
    }

    static func isRenderable(_ iconClass: String?) -> Bool {
        renderableIcon(from: iconClass) != nil
    }

    /// `size` grown with Dynamic Type the way `.custom(_:size:relativeTo:)` grows the Boxicons font.
    private var scaledPointSize: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFontMetrics(forTextStyle: size.uiTextStyle).scaledValue(for: size.pointSize, compatibleWith: traits)
    }

    private var iconFont: Font {
        switch size {
        case .compact: return .callout
        case .regular: return .body
        case .title: return .title2
        case .picker: return .title
        }
    }
}

extension NoteItem {
    /// Note type used when `#iconClass` is absent or not renderable.
    var iconFallbackNoteType: NoteType {
        if isSemanticGeoMap { return .geoMap }
        if isSemanticPresentation { return .presentation }
        if isSemanticKanban { return .kanban }
        if isTriliumCollectionNote { return .collection }
        return type
    }
}

extension ChildNoteSummary {
    var iconFallbackNoteType: NoteType { type }
}

private extension Character {
    var isContainedInBoxiconsFont: Bool {
        guard let font = UIFont(name: BoxiconsCatalog.fontPostScriptName, size: 12) else { return false }
        var utf16 = Array(String(self).utf16)
        guard !utf16.isEmpty else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        return CTFontGetGlyphsForCharacters(font as CTFont, &utf16, &glyphs, utf16.count)
            && glyphs.allSatisfy { $0 != 0 }
    }
}
