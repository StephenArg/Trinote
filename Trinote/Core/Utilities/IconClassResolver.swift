import UIKit

/// A note or inline icon Trinote can draw: the bundled Boxicons, or an icon pack of the active server.
struct ResolvedIcon {
    /// Trilium's canonical class for it: `bx bx-star`, or `<prefix> <key>`.
    let iconClass: String
    /// The character to draw.
    let glyph: String
    /// The pack; nil for the bundled Boxicons.
    let pack: LoadedIconPack?

    var isBoxicons: Bool { pack == nil }
}

/// Reads Trilium `#iconClass` values (and inline icon classes) for every icon pack: Boxicons through `BoxiconsResolver`,
/// the server's own packs through `IconPackRegistry`.
enum IconClassResolver {

    /// The icon `iconClass` names, or nil when Trinote can't draw it (empty, `bx-empty`, or a pack it doesn't have).
    ///
    /// A class naming a loaded pack's prefix is that pack's icon or nothing, as in Trilium (`.prefix.key::before`), so
    /// Boxicons 3 (`bx3 bx-star`) never turns into the bundled Boxicons 2 glyph of the same name. A pack Trinote hasn't
    /// loaded leaves the class to Boxicons, as before.
    static func resolve(_ iconClass: String?, registry: IconPackRegistry = .shared) -> ResolvedIcon? {
        let tokens = BoxiconsResolver.tokens(from: iconClass)
        guard !tokens.isEmpty else { return nil }
        if !registry.isEmpty {
            for token in tokens where token != IconPackBootstrapParser.bundledPrefix {
                guard let pack = registry.pack(prefix: token) else { continue }
                for key in tokens where key != token {
                    if let glyph = pack.glyphByKey[key] {
                        return ResolvedIcon(iconClass: "\(pack.prefix) \(key)", glyph: glyph, pack: pack)
                    }
                }
                return nil
            }
        }
        guard BoxiconsResolver.isCatalogIcon(iconClass),
              let key = BoxiconsResolver.iconKey(from: iconClass),
              let glyph = BoxiconsResolver.glyphCharacter(from: iconClass)
        else { return nil }
        return ResolvedIcon(iconClass: BoxiconsResolver.triliumIconClass(for: key), glyph: String(glyph), pack: nil)
    }

    /// The canonical class when Trinote can draw it.
    static func usableIconClass(from iconClass: String?) -> String? {
        resolve(iconClass)?.iconClass
    }

    static func isRenderable(_ iconClass: String?) -> Bool {
        resolve(iconClass) != nil
    }

    /// The font and position to draw `icon` with at `size` points (before Dynamic Type), or nil when the bundled
    /// Boxicons font is missing.
    static func drawingFont(for icon: ResolvedIcon, size: CGFloat) -> (font: UIFont, verticalOffset: CGFloat)? {
        if let pack = icon.pack {
            return (pack.font.font(size: size), pack.verticalOffset(size: size))
        }
        guard let font = UIFont(name: BoxiconsCatalog.fontPostScriptName, size: size) else { return nil }
        return (font, 0)
    }
}
