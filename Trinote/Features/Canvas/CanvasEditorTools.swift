import SwiftUI

enum CanvasEditorSheet: String, Identifiable {
    case showNote, linkNote, libraries
    var id: String { rawValue }
}

/// Excalidraw's own tools and panels that the + menu opens (`canvasBridge.run`).
enum CanvasEditorCommand: String {
    case frame, embeddable, mermaid, library, search, zoomToFit
}

/// What a canvas looks like behind its drawing, saved with it.
struct CanvasLook: Equatable {
    static let transparent = "transparent"

    var background = transparent
    var showsGrid = false

    init(background: String = transparent, showsGrid: Bool = false) {
        self.background = background
        self.showsGrid = showsGrid
    }

    init?(message: Any) {
        guard let fields = message as? [String: Any], let background = fields["background"] as? String else { return nil }
        self.init(background: background, showsGrid: fields["grid"] as? Bool ?? false)
    }

    struct Background: Identifiable {
        let color: String
        let name: String
        var id: String { color }
    }

    /// Excalidraw's own choices, after none.
    static var backgrounds: [Background] {
        [
            Background(color: transparent, name: String(localized: "Transparent", comment: "Canvas background: none")),
            Background(color: "#ffffff", name: String(localized: "White", comment: "Canvas background color")),
            Background(color: "#f8f9fa", name: String(localized: "Gray", comment: "Canvas background color")),
            Background(color: "#f5faff", name: String(localized: "Blue", comment: "Canvas background color")),
            Background(color: "#fffce8", name: String(localized: "Yellow", comment: "Canvas background color")),
            Background(color: "#fdf8f6", name: String(localized: "Beige", comment: "Canvas background color"))
        ]
    }
}

/// The app's language as Excalidraw names it.
enum CanvasLanguage {
    static var current: String { code(for: Bundle.main.preferredLocalizations.first ?? "en") }

    static func code(for localization: String) -> String {
        let codes = [
            "ar": "ar-SA", "cs": "cs-CZ", "de": "de-DE", "es": "es-ES", "fr": "fr-FR", "hi": "hi-IN", "hu": "hu-HU",
            "it": "it-IT", "pl": "pl-PL", "ru": "ru-RU", "zh-Hans": "zh-CN", "zh-Hant": "zh-TW"
        ]
        return codes[localization] ?? "en"
    }
}

/// The + in the toolbar while a canvas is edited.
struct CanvasInsertMenu: View {
    @ObservedObject var bridge: CanvasEditorBridge

    var body: some View {
        Menu {
            Section(String(localized: "Insert", comment: "Canvas editor: menu of things to put on the canvas")) {
                item(String(localized: "Note…", comment: "Canvas editor, Insert menu: show a note on the canvas"), "note.text") { bridge.sheet = .showNote }
                item(String(localized: "Link to Note…", comment: "Canvas editor, Insert menu: link the selected shapes to a note, or add its title as a link"), "link") { bridge.sheet = .linkNote }
                item(String(localized: "Frame", comment: "Canvas editor, Insert menu: a frame that groups shapes"), "rectangle.dashed") { bridge.run(.frame) }
                item(String(localized: "Web Embed", comment: "Canvas editor, Insert menu: a video or web page on the canvas"), "globe") { bridge.run(.embeddable) }
                item(String(localized: "Mermaid Diagram…", comment: "Canvas editor, Insert menu: draw a diagram from Mermaid code"), "flowchart") { bridge.run(.mermaid) }
            }
            Section(String(localized: "Library", comment: "Canvas editor: the library of saved shapes")) {
                item(String(localized: "Show Library", comment: "Canvas editor: open the library of saved shapes"), "books.vertical") { bridge.run(.library) }
                item(String(localized: "Browse Libraries…", comment: "Canvas editor: list Excalidraw's public libraries"), "square.and.arrow.down") { bridge.sheet = .libraries }
            }
            Section(String(localized: "Canvas", comment: "Canvas editor: menu section about the whole drawing")) {
                item(String(localized: "Find…", comment: "Canvas editor: find text in the drawing"), "magnifyingglass") { bridge.run(.search) }
                item(String(localized: "Zoom to Fit", comment: "Canvas editor: show the whole drawing"), "arrow.up.left.and.arrow.down.right") { bridge.run(.zoomToFit) }
                Picker(selection: background) {
                    ForEach(CanvasLook.backgrounds) { Text($0.name).tag($0.color) }
                } label: {
                    Label(String(localized: "Background", comment: "Canvas editor: background color"), systemImage: "paintpalette")
                }
                .pickerStyle(.menu)
                Toggle(isOn: grid) {
                    Label(String(localized: "Show Grid", comment: "Canvas editor: grid behind the drawing"), systemImage: "grid")
                }
            }
        } label: {
            Image(systemName: "plus")
        }
        .menuOrder(.fixed)
        .accessibilityLabel(String(localized: "Insert", comment: "Canvas editor: menu of things to put on the canvas"))
    }

    private func item(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: systemImage) }
    }

    /// A color chosen in Excalidraw's own picker isn't in the list, so nothing is marked then.
    private var background: Binding<String> {
        Binding(get: { bridge.look.background }, set: { bridge.setLook(CanvasLook(background: $0, showsGrid: bridge.look.showsGrid)) })
    }

    private var grid: Binding<Bool> {
        Binding(get: { bridge.look.showsGrid }, set: { bridge.setLook(CanvasLook(background: bridge.look.background, showsGrid: $0)) })
    }
}

/// The note picker and the library browser behind the + menu, and the library's one warning.
struct CanvasEditorSheets: ViewModifier {
    @ObservedObject var bridge: CanvasEditorBridge
    @ObservedObject var library: CanvasLibraryStore
    let noteId: String
    let picture: (String) async -> CanvasNotePicture?

    func body(content: Content) -> some View {
        content
            .sheet(item: $bridge.sheet) { sheet in
                switch sheet {
                case .showNote:
                    notePicker(String(localized: "Show a Note on the Canvas", comment: "Canvas editor: title of the note picker")) { pickedId, _ in
                        Task { bridge.insertNote(pickedId, picture: await picture(pickedId)) }
                    }
                case .linkNote:
                    notePicker(String(localized: "Link to a Note", comment: "Canvas editor: title of the note picker")) { pickedId, title in
                        bridge.linkNote(pickedId, title: title)
                    }
                case .libraries:
                    CanvasLibraryBrowserView { await bridge.addLibrary($0) }
                }
            }
            .alert(
                String(localized: "Library Not Saved", comment: "Canvas editor: alert title"),
                isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })
            ) {
                Button(String(localized: "OK", comment: "Dismiss an alert"), role: .cancel) {}
            } message: {
                Text(library.problem ?? "")
            }
    }

    private func notePicker(_ title: String, onPick: @escaping (String, String) -> Void) -> some View {
        NotePickerSheet(
            excludeNoteId: noteId,
            navigationTitleOverride: title,
            hidesEmbeddedTreeToolbar: true,
            hidesEmbeddedTreeRootHeader: true,
            hidesEmbeddedTreeTabsBar: true
        ) { pickedId, title in
            guard pickedId != noteId else { return }
            onPick(pickedId, title)
        }
    }
}
