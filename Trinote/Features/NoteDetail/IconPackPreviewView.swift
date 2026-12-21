import CoreText
import SwiftUI
import UIKit

extension NoteItem {
    /// Trilium's `isIconPack()`: a JSON code or file note labelled `#iconPack` (or `#disabled:iconPack`, which still
    /// previews). The official packs are file notes; packs made by hand are code notes.
    var isIconPackNote: Bool {
        (type == .code || type == .file) && mime.lowercased() == "application/json" && iconPackLabel != nil
    }

    /// The pack's prefix as its label gives it (possibly empty).
    var iconPackPrefix: String? {
        iconPackLabel?.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var iconPackLabel: AttributeItem? {
        attributes.first { $0.type == .label && $0.name == "iconPack" }
            ?? attributes.first { $0.type == .label && $0.name == "disabled:iconPack" }
    }
}

/// What a code note's view needs to show an icon pack note's preview.
struct IconPackNoteInfo {
    /// The prefix from the note's label, for the classes it copies.
    let prefix: String?
    /// The pack's font: the loaded pack's, or the note's font attachment.
    let loadFont: () async -> IconPackFont?
}

/// An icon pack note's icons as a grid, like Trilium's icon pack preview (v0.104+). It follows the note's current JSON,
/// so a disabled, protected or brand-new pack previews too, drawn with the note's own font attachment.
struct IconPackPreviewView: View {
    let content: String
    let info: IconPackNoteInfo

    private enum Manifest {
        case loading
        case invalid
        case parsed(IconPackManifest.Parsed)
    }

    private enum FontState {
        case loading
        case missing
        case loaded(IconPackFont)
    }

    @State private var manifest: Manifest = .loading
    @State private var font: FontState = .loading

    private static let cellSize: CGFloat = 52
    private static let glyphSize: CGFloat = 26

    var body: some View {
        Group {
            switch (manifest, font) {
            case (.invalid, _):
                ContentUnavailableView(
                    String(localized: "Can’t Read This Icon Pack", comment: "Icon pack preview: the note's JSON isn't a usable icon pack manifest"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(String(localized: "Its JSON isn’t valid, or has no list of icons.", comment: "Icon pack preview: why the manifest can't be read"))
                )
            case let (.parsed(parsed), _) where parsed.icons.isEmpty:
                ContentUnavailableView(
                    String(localized: "No Icons", comment: "Icon picker empty"),
                    systemImage: "square.grid.3x3"
                )
            case (_, .missing):
                ContentUnavailableView(
                    String(localized: "Font Not Available", comment: "Icon pack preview: the pack's font couldn't be loaded"),
                    systemImage: "textformat",
                    description: Text(String(localized: "Connect to the server to load this icon pack’s font, or check that the note has a WOFF2, WOFF or TTF attachment.", comment: "Icon pack preview: how to get the font"))
                )
            case let (.parsed(parsed), .loaded(font)):
                grid(parsed, font: font)
            default:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: content) {
            // A big pack's JSON (Material Design Icons is about 1 MB) is read off the main thread.
            let text = content
            let parsed = await Task.detached(priority: .userInitiated) { IconPackManifest.parse(text) }.value
            guard !Task.isCancelled else { return }
            manifest = parsed.map(Manifest.parsed) ?? .invalid
        }
        .task {
            let loaded = await info.loadFont()
            font = loaded.map(FontState.loaded) ?? .missing
        }
    }

    private func grid(_ parsed: IconPackManifest.Parsed, font: IconPackFont) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cellSize, maximum: Self.cellSize + 12), spacing: 8)], spacing: 8) {
                ForEach(parsed.icons, id: \.key) { icon in
                    cell(icon, font: font, metrics: parsed.metrics)
                }
            }
            Text(String(localized: "Icons: \(parsed.icons.count)", comment: "Icon pack preview: how many icons the pack has"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private func cell(_ icon: IconPackIcon, font: IconPackFont, metrics: IconPackMetrics?) -> some View {
        Text(icon.glyph)
            .font(Font(font.font(size: Self.glyphSize) as CTFont))
            .offset(y: font.verticalOffset(size: Self.glyphSize, metrics: metrics))
            .foregroundStyle(.primary)
            .frame(width: Self.cellSize, height: Self.cellSize)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemFill).opacity(0.5)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .contextMenu {
                Text(icon.name)
                if icon.terms.count > 1 {
                    Text(icon.terms.joined(separator: ", "))
                }
                Text(verbatim: Self.codePoints(icon.glyph))
                Button {
                    UIPasteboard.general.string = iconClass(icon)
                } label: {
                    Label(String(localized: "Copy Icon Class", comment: "Icon pack preview: copies the class a note's #iconClass uses for this icon"), systemImage: "doc.on.doc")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(icon.name)
            .accessibilityValue(iconClass(icon))
    }

    /// What `#iconClass` takes for this icon: `<prefix> <key>`.
    private func iconClass(_ icon: IconPackIcon) -> String {
        guard let prefix = info.prefix, !prefix.isEmpty else { return icon.key }
        return "\(prefix) \(icon.key)"
    }

    /// `U+EA3F`, one per character.
    static func codePoints(_ glyph: String) -> String {
        glyph.unicodeScalars.map { "U+" + String(format: "%04X", $0.value) }.joined(separator: " ")
    }
}

/// An icon pack kept as a file note (how Trilium's official packs come): its JSON is loaded, then shown like a code
/// note, with the preview first.
struct IconPackFileNoteView: View {
    let mime: String
    let info: IconPackNoteInfo
    var findControl: FindOnPageControl?
    /// The note's JSON: from what's loaded, the cache, or the server.
    let loadContent: () async -> String?

    @State private var content: String?
    @State private var loaded = false

    var body: some View {
        Group {
            if let content {
                CodeNoteView(content: content, mime: mime, findControl: findControl, iconPack: info)
            } else if loaded {
                ContentUnavailableView(
                    String(localized: "Can’t Read This Icon Pack", comment: "Icon pack preview: the note's JSON isn't a usable icon pack manifest"),
                    systemImage: "icloud.slash",
                    description: Text(String(localized: "Connect to the server to load this icon pack.", comment: "Icon pack file note: its JSON isn't on the device"))
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task {
            content = await loadContent()
            loaded = true
        }
    }
}
