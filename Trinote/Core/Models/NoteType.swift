import Foundation

/// Attributes queued with offline-created notes and applied via `createAttribute` after `createNote`.
struct NoteCreationAttribute: Equatable, Sendable, Hashable {
    var type: String
    var name: String
    var value: String
    var isInheritable: Bool
    /// Also created when a `~template` resolves. Queued attributes are otherwise left to the template, so a
    /// built-in template's own labels aren't duplicated; a value the template can't know (a card's column) sets this.
    var applyAfterTemplate: Bool

    init(type: String, name: String, value: String, isInheritable: Bool = false, applyAfterTemplate: Bool = false) {
        self.type = type
        self.name = name
        self.value = value
        self.isInheritable = isInheritable
        self.applyAfterTemplate = applyAfterTemplate
    }
}

enum NoteType: String, Codable, CaseIterable, Sendable {
    case text
    case code
    /// Client-only create option: a `code` note with Markdown MIME (`text/x-markdown`).
    case markdown
    /// Client-only create option: a Trilium v0.108+ handwriting note, a `code` note of `TriliumHandwriting.mime`.
    /// A note read from the server stays `code`; `NoteItem.isHandwriting` tells it apart.
    case handwriting
    case file
    case image
    case search
    case book
    /// Trilium Next / ETAPI `type: "collection"` — container for Note List views (table, kanban, grid, etc.).
    case collection
    case noteMap = "noteMap"
    case relationMap = "relationMap"
    case render
    case canvas
    case webView = "webView"
    case shortcut
    case doc
    case contentWidget = "contentWidget"
    case launcher
    case mermaid
    case geoMap = "geoMap"
    case mindMap = "mindMap"
    /// Trilium v0.103+ Univer Sheets-backed spreadsheet note. Content is Univer workbook JSON (`application/json`).
    /// Trinote renders this read-only; editing requires the Univer bundle which is not shipped on iOS.
    case spreadsheet
    /// Trilium v0.103+ AI chat note: the transcript as JSON (`{"version":1,"messages":[…]}`, `application/json`).
    /// Trinote draws it with its own chat view (no rich-text editor); chatting needs Trilium v0.105+ (`supportsLlmChat`).
    case llmChat = "llmChat"
    /// Client-only: creates a Trilium `book` with `#calendarRoot` (journal / calendar widget root).
    case calendar
    /// Client-only: creates a Trilium `book` Collection with `#viewType=board` (Kanban).
    case kanban
    /// Client-only: creates a Trilium `book` Collection with `#viewType=presentation`.
    case presentation
    /// A type this version of Trinote doesn't know (Trilium sync 42's `plugin`, or a later one). Shown read-only with
    /// Open in Browser, as Trilium's own clients show an unknown type; `NoteItem.serverTypeName` keeps the real name.
    /// Never a type to create or change to, and never written back.
    case unsupported

    /// The type for the server's `type` name: an unknown name is `.unsupported` (opening it as text could overwrite
    /// it), an empty one `.text`.
    init(serverType: String) {
        if serverType.isEmpty {
            self = .text
        } else if let known = NoteType(rawValue: serverType), known != .unsupported {
            self = known
        } else {
            self = .unsupported
        }
    }

    var displayName: String {
        switch self {
        case .text: return String(localized: "Text", comment: "Note type")
        case .code: return String(localized: "Code", comment: "Note type")
        case .markdown: return String(localized: "Markdown", comment: "Note type")
        case .handwriting: return TriliumHandwriting.displayName
        case .file: return String(localized: "File", comment: "Note type")
        case .image: return String(localized: "Image", comment: "Note type")
        case .search: return String(localized: "Search", comment: "Note type: a saved search")
        case .book: return String(localized: "Book", comment: "Note type: a note that lists its sub-notes")
        case .collection: return String(localized: "Collection", comment: "Note type")
        case .noteMap: return String(localized: "Note Map", comment: "Note menu item and screen title: a picture of the notes around a note")
        case .relationMap: return String(localized: "Relation Map", comment: "Note type")
        case .render: return String(localized: "Render", comment: "Note type: shows what a script note draws")
        case .canvas: return String(localized: "Canvas", comment: "Note type")
        case .webView: return String(localized: "Web View", comment: "Note type")
        case .shortcut: return String(localized: "Shortcut", comment: "Note type")
        case .doc: return String(localized: "Doc", comment: "Note type: a help page of Trilium")
        case .contentWidget: return String(localized: "Content Widget", comment: "Note type of Trilium itself")
        case .launcher: return String(localized: "Launcher", comment: "Note type of Trilium itself: an entry of its launch bar")
        case .mermaid: return String(localized: "Mermaid", comment: "Note type")
        case .geoMap: return String(localized: "Geo Map", comment: "Note type")
        case .mindMap: return String(localized: "Mind Map", comment: "Note type")
        case .spreadsheet: return String(localized: "Spreadsheet", comment: "Note type")
        case .llmChat: return String(localized: "AI Chat", comment: "Note type")
        case .calendar: return String(localized: "Calendar", comment: "Note type")
        case .kanban: return String(localized: "Kanban Board", comment: "Note type")
        case .presentation: return String(localized: "Presentation", comment: "Note type")
        case .unsupported: return String(localized: "Unsupported", comment: "Note type Trinote does not know")
        }
    }

    var iconName: String {
        switch self {
        case .text: return "note.text"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .markdown: return "doc.richtext"
        case .handwriting: return "pencil.and.scribble"
        case .file: return "doc"
        case .image: return "photo"
        case .search: return "magnifyingglass"
        case .book: return "book"
        case .collection: return "square.grid.2x2"
        case .noteMap, .relationMap, .mindMap: return "map"
        case .render: return "globe"
        case .canvas: return "paintpalette"
        case .webView: return "safari"
        case .shortcut: return "link"
        case .doc: return "doc.text"
        case .contentWidget: return "square.grid.2x2"
        case .launcher: return "arrow.up.forward.app"
        case .mermaid: return "chart.bar"
        case .geoMap: return "map"
        case .spreadsheet: return "tablecells"
        case .llmChat: return "bubble.left.and.text.bubble.right"
        case .calendar: return "calendar"
        case .kanban: return "rectangle.split.3x1"
        case .presentation: return "rectangle.on.rectangle"
        case .unsupported: return "puzzlepiece.extension"
        }
    }

    var isEditable: Bool {
        switch self {
        case .text, .code, .markdown, .mermaid, .canvas, .mindMap, .spreadsheet: return true
        default: return false
        }
    }

    var isRenderable: Bool {
        switch self {
        case .text, .code, .markdown, .image, .file, .book, .collection, .render, .mermaid, .mindMap, .geoMap, .spreadsheet, .llmChat, .calendar, .kanban, .presentation:
            return true
        default: return false
        }
    }

    var isAdvanced: Bool {
        switch self {
        case .canvas, .collection, .noteMap, .relationMap, .webView, .contentWidget, .launcher, .mindMap, .geoMap, .spreadsheet, .llmChat, .calendar, .kanban, .presentation:
            return true
        default:
            return false
        }
    }

    /// Note types that support the in-page find bar while viewing (not editing).
    var supportsReadOnlyOnPageFind: Bool {
        switch self {
        case .text, .code, .markdown: return true
        default: return false
        }
    }

    // MARK: - New note creation (offline + Trilium API)

    /// Minimal valid Excalidraw document for an empty canvas note (Trilium desktop compatible).
    static let emptyCanvasNoteJSON = "{\"type\":\"excalidraw\",\"version\":2,\"elements\":[],\"files\":{},\"appState\":{}}"

    /// Minimal MindElixir JSON for an empty mind map note.
    static let emptyMindMapJSON: String = {
        let title = String(localized: "New Mind Map", comment: "Mind map: title of the first node of a new map")
        let topic = (try? JSONEncoder().encode(title)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "{\"nodeData\":{\"id\":\"root\",\"topic\":\(topic),\"root\":true,\"children\":[]}}"
    }()

    /// Minimal Univer Sheets workbook JSON for an empty spreadsheet note.
    /// Wrapped in Trilium's `{ version, workbook }` envelope (matches
    /// `apps/client/src/widgets/type_widgets/spreadsheet/persistence.tsx` in TriliumNext v0.103+).
    /// The inner `workbook` is a minimal Univer `IWorkbookData`; Univer fills in defaults for everything omitted.
    static let emptySpreadsheetJSON = "{\"version\":1,\"workbook\":{\"id\":\"trinote-sheet\",\"sheetOrder\":[\"sheet-1\"],\"sheets\":{\"sheet-1\":{\"id\":\"sheet-1\",\"name\":\"Sheet1\",\"cellData\":{},\"rowCount\":100,\"columnCount\":26}}}}"

    /// MIME type used when creating a new note of this type.
    var creationMime: String {
        switch self {
        case .code: return "text/plain"
        case .markdown: return "text/x-markdown"
        case .handwriting: return TriliumHandwriting.mime
        case .file: return "application/octet-stream"
        case .canvas, .mindMap, .spreadsheet, .llmChat: return "application/json"
        case .geoMap, .kanban, .presentation, .noteMap: return ""
        default: return "text/html"
        }
    }

    /// An AI chat with no messages yet, as Trilium's `createLlmChat` writes it.
    static let emptyLlmChatJSON = "{\"version\":1,\"messages\":[]}"

    /// Minimal Leaflet/Trilium viewport JSON for an empty geo map note (matches desktop `GeoMapTypeWidget` serialization).
    static let emptyGeoMapJSON = "{\"view\":{\"center\":{\"lat\":0,\"lng\":0},\"zoom\":2}}"

    /// Initial body string for `createNote` / offline creation queue.
    var creationInitialContent: String {
        switch self {
        case .canvas: return Self.emptyCanvasNoteJSON
        case .mindMap: return Self.emptyMindMapJSON
        case .geoMap: return Self.emptyGeoMapJSON
        case .spreadsheet: return Self.emptySpreadsheetJSON
        case .llmChat: return Self.emptyLlmChatJSON
        default: return ""
        }
    }

    /// Trilium/API `type` field and SwiftData `noteType`.
    /// Calendar roots, geo maps, kanban boards, and presentations are stored as `book`
    /// (matching Trilium desktop Collection convention).
    /// Markdown is stored as `code` with a Markdown MIME (Trilium v0.103+), handwriting as `code` with its own
    /// (Trilium v0.108+).
    var triliumStorageType: String {
        switch self {
        case .calendar, .geoMap, .kanban, .presentation: return NoteType.book.rawValue
        case .markdown, .handwriting: return NoteType.code.rawValue
        default: return rawValue
        }
    }

    /// Attributes to create on the server after note creation (offline queue).
    /// Calendar roots match Trilium desktop journal: `#calendarRoot`, `#sorted`, `#iconClass`, `~template`, view labels.
    /// Geo maps match Trilium’s Geo Map template: collection, viewType, promoted geolocation schema, icon, subtree visibility, template relation.
    /// Kanban / Presentation prefer `~template` so the server clones starter children; labels are fallbacks when the template is missing.
    var creationInitialAttributes: [NoteCreationAttribute] {
        switch self {
        case .calendar:
            return [
                NoteCreationAttribute(type: "label", name: "calendarRoot", value: ""),
                NoteCreationAttribute(type: "label", name: "sorted", value: ""),
                NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-calendar"),
                NoteCreationAttribute(type: "relation", name: "template", value: "Calendar"),
                NoteCreationAttribute(type: "label", name: "calendar:view", value: "dayGridMonth"),
                NoteCreationAttribute(type: "label", name: "viewType", value: "calendar"),
            ]
        case .geoMap:
            let geolocationSchema = "promoted,alias=Geolocation,single,text"
            return [
                NoteCreationAttribute(type: "label", name: "collection", value: ""),
                NoteCreationAttribute(type: "label", name: "viewType", value: "geoMap"),
                NoteCreationAttribute(type: "label", name: "hidePromotedAttributes", value: ""),
                NoteCreationAttribute(type: "label", name: "label:geolocation", value: geolocationSchema),
                NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-map-alt"),
                NoteCreationAttribute(type: "label", name: "subtreeHidden", value: "false"),
                // Built-in _templates title is "Geo Map" (space); value must match for search resolution before createAttribute.
                NoteCreationAttribute(type: "relation", name: "template", value: "Geo Map"),
                NoteCreationAttribute(type: "label", name: "label:geolocation", value: geolocationSchema, isInheritable: true),
                NoteCreationAttribute(type: "label", name: "hidePromotedAttributes", value: ""),
            ]
        case .kanban:
            return [
                // Prefer the stable built-in note id so resolve/create does not depend on localized titles.
                NoteCreationAttribute(type: "relation", name: "template", value: "_template_board"),
                NoteCreationAttribute(type: "label", name: "collection", value: ""),
                NoteCreationAttribute(type: "label", name: "viewType", value: "board"),
                NoteCreationAttribute(type: "label", name: "hidePromotedAttributes", value: ""),
                NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-columns"),
            ]
        case .presentation:
            return [
                NoteCreationAttribute(type: "relation", name: "template", value: "_template_presentation"),
                NoteCreationAttribute(type: "label", name: "collection", value: ""),
                NoteCreationAttribute(type: "label", name: "viewType", value: "presentation"),
                NoteCreationAttribute(type: "label", name: "iconClass", value: "bx bx-slideshow"),
            ]
        default:
            return []
        }
    }
}
