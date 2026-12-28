import Foundation
import WebKit

/// The texts of the bundled web pages in the app's language. A page asks with the English text (`trinoteText('Undo')`)
/// and gets that back when there is no other. New texts of a page belong in its list here.
enum PageTexts {
    /// Gives a page its texts before its own scripts run. `named` holds those whose translation has a key of its own,
    /// since the same English word means something else in the app.
    @MainActor
    static func script(_ texts: [LocalizedStringResource], named: [String: LocalizedStringResource] = [:]) -> WKUserScript {
        WKUserScript(source: source(texts, named: named), injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    private static func source(_ texts: [LocalizedStringResource], named: [String: LocalizedStringResource] = [:]) -> String {
        let json = (try? JSONEncoder().encode(translations(texts, named: named))).map { String(decoding: $0, as: UTF8.self) }
        return "window.trinotePageTexts = \(json ?? "{}");"
    }

    /// The app's language (`de`, `zh-Hans`) as `window.trinoteLanguage`, for a page that brings its own translations.
    @MainActor
    static var languageScript: WKUserScript { languageScript(Bundle.main.preferredLocalizations.first ?? "en") }

    @MainActor
    static func languageScript(_ language: String) -> WKUserScript {
        WKUserScript(source: "window.trinoteLanguage = '\(language)';", injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// Only the texts that differ from the English ones, so nothing is sent in English.
    static func translations(_ texts: [LocalizedStringResource], named: [String: LocalizedStringResource] = [:]) -> [String: String] {
        var result = named.mapValues { String(localized: $0) }
        for text in texts { result[text.key] = String(localized: text) }
        return result.filter { $0.key != $0.value }
    }

    /// The titles of callouts, in the editor and in the reading view.
    static let callouts: [String: LocalizedStringResource] = [
        "Note": LocalizedStringResource("Note (callout)", defaultValue: "Note", comment: "Title of a callout box that points something out, beside Tip, Important, Caution and Warning"),
        "Tip": LocalizedStringResource("Tip (callout)", defaultValue: "Tip", comment: "Title of a callout box with a hint"),
        "Important": LocalizedStringResource("Important (callout)", defaultValue: "Important", comment: "Title of a callout box"),
        "Caution": LocalizedStringResource("Caution (callout)", defaultValue: "Caution", comment: "Title of a callout box about a risk"),
        "Warning": LocalizedStringResource("Warning (callout)", defaultValue: "Warning", comment: "Title of a callout box"),
    ]

    /// A text as a CSS string, for titles that a style sheet draws.
    static func cssString(_ text: LocalizedStringResource?) -> String {
        let text = text.map { String(localized: $0) } ?? ""
        return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The reading view, whose page is written here in the app: the texts and the function that looks them up.
    static var readingScript: String {
        source(reading).replacingOccurrences(of: "</", with: "<\\/")
            + " function trinoteText(text) { return window.trinotePageTexts[text] || text; }"
    }

    static let reading: [LocalizedStringResource] = [
        LocalizedStringResource("Play audio", comment: "Text editor, VoiceOver: an audio file in the note"),
        LocalizedStringResource("Play video", comment: "Text editor, VoiceOver: a video in the note"),
        LocalizedStringResource("Reorder", comment: "VoiceOver: the handle that drags a to-do item to another place"),
        LocalizedStringResource("Reorder Collapsible Block", comment: "VoiceOver: the handle that drags a collapsible section to another place"),
    ]

    /// `editor.html`.
    @MainActor
    static var editorScript: WKUserScript { script(editor, named: editorNamed) }

    static let editorNamed: [String: LocalizedStringResource] = callouts.merging([
        "Bold": LocalizedStringResource("Bold (text style)", defaultValue: "Bold", comment: "Text editor toolbar: bold text"),
        "Quote": LocalizedStringResource("Quote (text style)", defaultValue: "Quote", comment: "Text editor toolbar: a paragraph set as a quotation"),
        "Align": LocalizedStringResource("Alignment", defaultValue: "Alignment", comment: "Text editor, picture menu: where the picture stands"),
    ]) { $1 }

    static let editor: [LocalizedStringResource] = [
        // The toolbar
        LocalizedStringResource("Loading editor…", comment: "Text editor: shown while it opens"),
        LocalizedStringResource("Hide Keyboard", comment: "Editor: a button that puts the on-screen keyboard away"),
        LocalizedStringResource("Start writing…", comment: "Empty code note editor placeholder"),
        LocalizedStringResource("Undo", comment: "Text editor toolbar"),
        LocalizedStringResource("Redo", comment: "Text editor toolbar"),
        LocalizedStringResource("Italic", comment: "Text editor toolbar"),
        LocalizedStringResource("Underline", comment: "Text editor toolbar"),
        LocalizedStringResource("Strikethrough", comment: "Text editor toolbar"),
        LocalizedStringResource("Superscript", comment: "Text editor toolbar"),
        LocalizedStringResource("Subscript", comment: "Text editor toolbar"),
        LocalizedStringResource("Bullet List", comment: "Text editor toolbar"),
        LocalizedStringResource("Numbered List", comment: "Text editor toolbar"),
        LocalizedStringResource("To-do List", comment: "Text editor toolbar: a list with checkboxes"),
        LocalizedStringResource("Text Color", comment: "Text editor toolbar"),
        LocalizedStringResource("Background Color", comment: "Text editor toolbar: colour behind the text"),
        LocalizedStringResource("Remove Color", comment: "Text editor toolbar: take a text or background colour away"),
        LocalizedStringResource("Image", comment: "Note type"),
        LocalizedStringResource("Link", comment: "Text editor toolbar and menu title: a web link"),
        LocalizedStringResource("Include Note", comment: "Text editor toolbar: show another note inside this one"),
        LocalizedStringResource("Icon", comment: "Text editor toolbar and menu title: a small icon in the text"),
        LocalizedStringResource("Insert", comment: "Text editor toolbar and button: put something into the note"),
        LocalizedStringResource("Insert Table", comment: "Text editor toolbar"),
        LocalizedStringResource("Collapsible Block", comment: "Text editor toolbar: a section with a title that folds its content away"),
        LocalizedStringResource("Horizontal Line", comment: "Text editor toolbar: a line across the note"),
        LocalizedStringResource("Callout", comment: "Text editor toolbar: a coloured box such as Tip or Warning"),
        LocalizedStringResource("Formula (LaTeX)", comment: "Text editor toolbar: a mathematical formula"),
        LocalizedStringResource("Date and Time", comment: "Text editor toolbar and menu item: insert the current date and time"),
        LocalizedStringResource("Sort", comment: "Text editor toolbar: sort a list or paragraphs"),
        LocalizedStringResource("Inline Code", comment: "Text editor toolbar: code within a line of text"),
        LocalizedStringResource("Code Block", comment: "Text editor toolbar"),
        LocalizedStringResource("Align Left", comment: "Text editor toolbar"),
        LocalizedStringResource("Align Center", comment: "Text editor toolbar"),
        LocalizedStringResource("Align Right", comment: "Text editor toolbar"),
        LocalizedStringResource("Justify", comment: "Text editor toolbar and table cells: text aligned at both edges"),
        LocalizedStringResource("Outdent", comment: "Text editor toolbar"),
        LocalizedStringResource("Indent", comment: "Text editor toolbar"),
        LocalizedStringResource("Clear Formatting", comment: "Text editor toolbar: remove bold, colours and so on"),
        LocalizedStringResource("Move Insert Tools to Top", comment: "Text editor toolbar: put the insert buttons in a bar of their own above the note"),
        LocalizedStringResource("Move Insert Tools to Bottom", comment: "Text editor toolbar: put the insert buttons back into the toolbar"),
        LocalizedStringResource("Paragraph Style", comment: "Text editor toolbar: heading or ordinary paragraph"),
        LocalizedStringResource("Paragraph", comment: "Text editor: an ordinary paragraph, not a heading"),
        LocalizedStringResource("Heading %lld", comment: "Text editor: a heading of level 1 to 6"),
        LocalizedStringResource("Font Size", comment: "Text editor toolbar"),
        LocalizedStringResource("Tiny", comment: "Text editor: font size"),
        LocalizedStringResource("Small", comment: "Text editor: font size, and space inside a table cell"),
        LocalizedStringResource("Default", comment: "Text editor: font size"),
        LocalizedStringResource("Big", comment: "Text editor: font size"),
        LocalizedStringResource("Huge", comment: "Text editor: font size"),
        // List styles
        LocalizedStringResource("Disc", comment: "Text editor: bullet style, a filled circle"),
        LocalizedStringResource("Circle", comment: "Text editor: bullet style, an empty circle"),
        LocalizedStringResource("Square", comment: "Text editor: bullet style"),
        LocalizedStringResource("Default bullet", comment: "Text editor: explains the bullet style Disc"),
        LocalizedStringResource("Hollow bullet", comment: "Text editor: explains the bullet style Circle"),
        LocalizedStringResource("Square bullet", comment: "Text editor: explains the bullet style Square"),
        LocalizedStringResource("Numbers", comment: "Text editor: numbered list style 1, 2, 3"),
        LocalizedStringResource("Numbers with Leading Zero", comment: "Text editor: numbered list style 01, 02, 03"),
        LocalizedStringResource("Lowercase Letters", comment: "Text editor: numbered list style a, b, c"),
        LocalizedStringResource("Uppercase Letters", comment: "Text editor: numbered list style A, B, C"),
        LocalizedStringResource("Lowercase Roman Numerals", comment: "Text editor: numbered list style i, ii, iii"),
        LocalizedStringResource("Uppercase Roman Numerals", comment: "Text editor: numbered list style I, II, III"),
        // Date and time
        LocalizedStringResource("Date", comment: "Text editor: insert the current date"),
        LocalizedStringResource("Time", comment: "Text editor: insert the current time"),
        LocalizedStringResource("Long Date", comment: "Text editor: insert the date in words, such as Sunday, 27 December 2026"),
        LocalizedStringResource("Local Date and Time", comment: "Text editor: insert date and time as the device writes them"),
        // Formulas
        LocalizedStringResource("Edit formula", comment: "Text editor, VoiceOver: a formula in the text"),
        LocalizedStringResource("Templates: tap one, then change its letters and numbers", comment: "Text editor: ready-made formulas"),
        LocalizedStringResource("Fraction a/b", comment: "Text editor: ready-made formula"),
        LocalizedStringResource("Greek letters", comment: "Text editor: ready-made formula"),
        LocalizedStringResource("Matrix", comment: "Text editor: ready-made formula"),
        LocalizedStringResource("Preview", comment: "Text editor: how the formula will look"),
        LocalizedStringResource("On a line of its own", comment: "Text editor checkbox: show a formula as a block instead of within the text"),
        LocalizedStringResource("Update", comment: "Text editor button: keep the changed formula"),
        LocalizedStringResource("Remove", comment: "Text editor button: take a link, picture or formula away"),
        LocalizedStringResource("Cancel", comment: "Text editor button"),
        LocalizedStringResource("Apply", comment: "Text editor button: set the link's address"),
        LocalizedStringResource("Error", comment: "Text editor: a formula that can't be read"),
        // Blocks
        LocalizedStringResource("Embedded File", comment: "Text editor: something in the note that only Trilium can edit"),
        LocalizedStringResource("Embedded Media", comment: "Text editor: something in the note that only Trilium can edit"),
        LocalizedStringResource("Embedded Content", comment: "Text editor: something in the note that only Trilium can edit"),
        LocalizedStringResource("Edit in Trilium", comment: "Text editor: beside something only Trilium can edit"),
        LocalizedStringResource("Page Break", comment: "Text editor: where a new page starts when the note is printed"),
        LocalizedStringResource("Aside", comment: "Text editor: a box set apart from the text, as Trilium calls it"),
        LocalizedStringResource("Aside Options", comment: "Text editor, VoiceOver: menu of an aside"),
        LocalizedStringResource("Columns", comment: "Text editor: a block with columns of text"),
        LocalizedStringResource("%lld Columns", comment: "Text editor: insert a block with 2, 3 or 4 columns of text"),
        LocalizedStringResource("Remove Columns and Their Text", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("Tabs", comment: "Text editor: a block whose content is spread over tabs"),
        LocalizedStringResource("Tab title", comment: "Text editor: placeholder for the title of a tab"),
        LocalizedStringResource("Add a Tab", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("Delete This Tab", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("Remove Tabs and Their Text", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("Video or Audio…", comment: "Text editor: insert a video or audio file from the web"),
        LocalizedStringResource("Link to Block…", comment: "Text editor: insert a link to a paragraph of another note"),
        LocalizedStringResource("Note Excerpt…", comment: "Text editor: show some paragraphs of another note in this one"),
        LocalizedStringResource("Remove Excerpt", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("Included", comment: "Text editor: beside the title of a note shown inside this one"),
        LocalizedStringResource("Remove Included Note", comment: "Text editor, VoiceOver"),
        LocalizedStringResource("More Actions", comment: "Text editor, VoiceOver: a menu button"),
        LocalizedStringResource("Title", comment: "Text editor: placeholder for the title of a collapsible block"),
        // Pictures and icons
        LocalizedStringResource("Centered", comment: "Text editor, picture menu"),
        LocalizedStringResource("Left, Text Around", comment: "Text editor, picture menu: at the left with the text flowing around it"),
        LocalizedStringResource("Right, Text Around", comment: "Text editor, picture menu: at the right with the text flowing around it"),
        LocalizedStringResource("Side Image", comment: "Text editor, picture menu: a small picture beside the text"),
        LocalizedStringResource("Left", comment: "Text editor: picture or table text at the left"),
        LocalizedStringResource("Right", comment: "Text editor: picture or table text at the right"),
        LocalizedStringResource("Center", comment: "Text editor: table text in the centre"),
        LocalizedStringResource("Size", comment: "Text editor, picture menu; mind map: size of a node's text"),
        LocalizedStringResource("Original", comment: "Text editor, picture menu: the picture's own size"),
        LocalizedStringResource("Caption", comment: "Text editor, picture menu: a line of text under the picture"),
        LocalizedStringResource("Enter a caption…", comment: "Text editor: placeholder for a picture's caption"),
        LocalizedStringResource("Change Icon…", comment: "Text editor, icon menu"),
        LocalizedStringResource("Transform", comment: "Text editor, icon menu: turn or mirror the icon"),
        LocalizedStringResource("No Transform", comment: "Text editor, icon menu: neither turned nor mirrored"),
        LocalizedStringResource("Rotate 90°", comment: "Text editor, icon menu"),
        LocalizedStringResource("Rotate 180°", comment: "Text editor, icon menu"),
        LocalizedStringResource("Rotate 270°", comment: "Text editor, icon menu"),
        LocalizedStringResource("Flip Horizontally", comment: "Text editor, icon menu: mirror the icon"),
        LocalizedStringResource("Flip Vertically", comment: "Text editor, icon menu: mirror the icon"),
        // Links
        LocalizedStringResource("Link Preview", comment: "Text editor menu title: a web link shown with its title and picture"),
        LocalizedStringResource("Open Link", comment: "Text editor, link menu"),
        LocalizedStringResource("Show As", comment: "Text editor, link menu: title above Inline, Card, Video and Plain Link"),
        LocalizedStringResource("Show as Preview", comment: "Text editor, link menu: title above Inline, Card and Video"),
        LocalizedStringResource("Inline", comment: "Text editor, link menu: the preview within the line of text"),
        LocalizedStringResource("Card", comment: "Text editor, link menu: the preview as a card with a picture"),
        LocalizedStringResource("Video", comment: "Text editor, link menu: the preview as a video to play"),
        LocalizedStringResource("Plain Link", comment: "Text editor, link menu: an ordinary link without a preview"),
        LocalizedStringResource("Note Link", comment: "Text editor menu title: a link to another note"),
        LocalizedStringResource("Link to Blocks", comment: "Text editor menu title: a link to some paragraphs of a note"),
        LocalizedStringResource("Open Note", comment: "Text editor, link menu"),
        LocalizedStringResource("Convert to Excerpt", comment: "Text editor, link menu: show the linked paragraphs instead of the link"),
        LocalizedStringResource("Convert to Included Note", comment: "Text editor, link menu: show the linked note instead of the link"),
        LocalizedStringResource("Remove Link", comment: "Text editor, link menu"),
        LocalizedStringResource("Getting link preview…", comment: "Text editor: short message while a link's title and picture are fetched"),
        LocalizedStringResource("Play audio", comment: "Text editor, VoiceOver: an audio file in the note"),
        LocalizedStringResource("Play video", comment: "Text editor, VoiceOver: a video in the note"),
        // Tables and sorting
        LocalizedStringResource("Column", comment: "Kanban add column short"),
        LocalizedStringResource("Row", comment: "Text editor, table bar: menu for a row"),
        LocalizedStringResource("Insert Column Before", comment: "Text editor, table menu"),
        LocalizedStringResource("Insert Column After", comment: "Text editor, table menu"),
        LocalizedStringResource("Delete Column", comment: "Kanban delete column"),
        LocalizedStringResource("Header Column On or Off", comment: "Text editor, table menu: make the first column a heading, or not"),
        LocalizedStringResource("Sort Rows Ascending", comment: "Text editor, table menu"),
        LocalizedStringResource("Sort Rows Descending", comment: "Text editor, table menu"),
        LocalizedStringResource("Insert Rows Above", comment: "Text editor, table menu"),
        LocalizedStringResource("Insert Rows Below", comment: "Text editor, table menu"),
        LocalizedStringResource("Delete Rows", comment: "Text editor, table menu"),
        LocalizedStringResource("Header Row On or Off", comment: "Text editor, table menu: make the first row a heading, or not"),
        LocalizedStringResource("Merge", comment: "Text editor, table bar: menu to merge or split cells"),
        LocalizedStringResource("Merge Cells", comment: "Text editor, table menu"),
        LocalizedStringResource("Split Cell Vertically", comment: "Text editor, table menu"),
        LocalizedStringResource("Split Cell Horizontally", comment: "Text editor, table menu"),
        LocalizedStringResource("Cell Properties", comment: "Text editor, table bar: colours, alignment and border of a cell"),
        LocalizedStringResource("Select", comment: "Text editor, table bar: menu to select cells"),
        LocalizedStringResource("Select Cells by Tapping", comment: "Text editor, table menu: turn cell selection on or off"),
        LocalizedStringResource("Select All Cells", comment: "Text editor, table menu"),
        LocalizedStringResource("Clear Selection", comment: "Text editor, table menu"),
        LocalizedStringResource("Caption On or Off", comment: "Text editor, table bar: a line of text above the table"),
        LocalizedStringResource("Insert Line Above", comment: "Text editor, table bar: an empty line above the table"),
        LocalizedStringResource("Insert Line Below", comment: "Text editor, table bar: an empty line below the table"),
        LocalizedStringResource("Delete Table", comment: "Text editor, table bar"),
        LocalizedStringResource("Save", comment: "Text editor, table bar"),
        LocalizedStringResource("Horizontal Alignment", comment: "Text editor, cell properties"),
        LocalizedStringResource("Vertical Alignment", comment: "Text editor, cell properties"),
        LocalizedStringResource("Top", comment: "Text editor, cell properties: vertical alignment"),
        LocalizedStringResource("Middle", comment: "Text editor, cell properties: vertical alignment"),
        LocalizedStringResource("Bottom", comment: "Text editor, cell properties: vertical alignment"),
        LocalizedStringResource("Padding", comment: "Text editor, cell properties: space between a cell's text and its border"),
        LocalizedStringResource("None", comment: "Text editor, cell properties: no padding or no border"),
        LocalizedStringResource("Normal", comment: "Text editor, cell properties: padding"),
        LocalizedStringResource("Large", comment: "Text editor, cell properties: padding"),
        LocalizedStringResource("Border", comment: "Text editor, cell properties"),
        LocalizedStringResource("Border Color", comment: "Text editor, cell properties"),
        LocalizedStringResource("Thin", comment: "Text editor, cell properties: a thin border"),
        LocalizedStringResource("Thick", comment: "Text editor, cell properties: a thick border"),
        LocalizedStringResource("Dashed", comment: "Text editor, cell properties: border of short lines"),
        LocalizedStringResource("Dotted", comment: "Text editor, cell properties: border of dots"),
        LocalizedStringResource("Reset Cell Formatting", comment: "Text editor, cell properties"),
        LocalizedStringResource("Sort Ascending", comment: "Text editor, sort menu: A to Z"),
        LocalizedStringResource("Sort Descending", comment: "Text editor, sort menu: Z to A"),
        LocalizedStringResource("Put the caret in a list or a table, or select several paragraphs, to sort them.", comment: "Text editor: short message when there is nothing to sort"),
        LocalizedStringResource("Select cells in one column to sort by it.", comment: "Text editor: short message, sorting a table"),
        LocalizedStringResource("Merged cells reach outside these rows, so they can’t be sorted.", comment: "Text editor: short message, sorting a table"),
        LocalizedStringResource("Some rows were sorted together because merged cells tie them to each other.", comment: "Text editor: short message, sorting a table"),
    ]

    /// `mindmap-editor.html`: the panel for a node.
    @MainActor
    static var mindMapEditorScript: WKUserScript { script(mindMapEditor) }

    static let mindMapEditor: [LocalizedStringResource] = [
        LocalizedStringResource("Loading mind map…", comment: "Mind map: shown while it opens"),
        LocalizedStringResource("Style", comment: "Mind map: the panel's page for how a node looks"),
        LocalizedStringResource("Note", comment: "Mind map: the panel's page for a remark on a node"),
        LocalizedStringResource("Close", comment: "Mind map: close the panel"),
        LocalizedStringResource("Size", comment: "Text editor, picture menu; mind map: size of a node's text"),
        LocalizedStringResource("Text Color", comment: "Text editor toolbar"),
        LocalizedStringResource("Background Color", comment: "Text editor toolbar: colour behind the text"),
        LocalizedStringResource("Branch Color", comment: "Mind map: colour of the lines from a node"),
        LocalizedStringResource("Icons", comment: "Mind map: emoji on a node"),
        LocalizedStringResource("Type or paste an emoji", comment: "Mind map: placeholder"),
        LocalizedStringResource("Image", comment: "Note type"),
        LocalizedStringResource("Add Photo", comment: "Mind map, VoiceOver: put a photo on a node"),
        LocalizedStringResource("Replace Image", comment: "Mind map, VoiceOver"),
        LocalizedStringResource("Remove Image", comment: "Mind map, VoiceOver"),
        LocalizedStringResource("Original Proportions", comment: "Mind map, VoiceOver: a node's picture in its own shape"),
        LocalizedStringResource("Square", comment: "Text editor: bullet style"),
        LocalizedStringResource("Wide", comment: "Mind map, VoiceOver: a node's picture in a wide shape"),
        LocalizedStringResource("Link", comment: "Text editor toolbar and menu title: a web link"),
        LocalizedStringResource("Add a Link", comment: "Mind map: put a web link on a node"),
        LocalizedStringResource("Save", comment: "Text editor, table bar"),
        LocalizedStringResource("Remove", comment: "Text editor button: take a link, picture or formula away"),
        LocalizedStringResource("Tags", comment: "Mind map: short words on a node"),
        LocalizedStringResource("Type a tag and press Return", comment: "Mind map: placeholder"),
        LocalizedStringResource("Add a note for this node", comment: "Mind map: placeholder for a remark on a node"),
        LocalizedStringResource("Mind map error: %@", comment: "Mind map that can't be drawn, with the reason"),
        LocalizedStringResource("Add an Icon", comment: "Mind map, VoiceOver: put an emoji on a node"),
        LocalizedStringResource("Choose Icon…"),
        LocalizedStringResource("Link to a Note", comment: "Canvas editor: title of the note picker"),
        LocalizedStringResource("Open Link"),
        // The menu of a node
        LocalizedStringResource("Add Child", comment: "Mind map menu: a node below the chosen one"),
        LocalizedStringResource("Add Sibling", comment: "Mind map menu: a node beside the chosen one, at the same level"),
        LocalizedStringResource("Add Parent", comment: "Mind map menu: a node between the chosen one and the one above it"),
        LocalizedStringResource("Move Up", comment: "Mind map menu: move the node up among its neighbours"),
        LocalizedStringResource("Move Down", comment: "Mind map menu: move the node down among its neighbours"),
        LocalizedStringResource("Draw an Arrow", comment: "Mind map menu: an arrow from the chosen node to another one"),
        LocalizedStringResource("Draw a Two-Way Arrow", comment: "Mind map menu: an arrow with a head at both ends"),
        LocalizedStringResource("Tap the node the arrow should point to.", comment: "Mind map: shown while an arrow is drawn"),
        LocalizedStringResource("Add a Summary", comment: "Mind map menu: a bracket with a title beside the chosen nodes"),
        LocalizedStringResource("Summary", comment: "Mind map: title a new bracket starts with"),
        LocalizedStringResource("Show Only This Branch", comment: "Mind map menu: hide everything but the chosen node and what is below it"),
        LocalizedStringResource("Show the Whole Map", comment: "Mind map menu: ends Show Only This Branch"),
        LocalizedStringResource("Remove Node", comment: "Mind map menu"),
        LocalizedStringResource("New Node", comment: "Mind map: title a new node starts with"),
        // The buttons on the map
        LocalizedStringResource("Branches on the Left", comment: "Mind map, VoiceOver: layout button"),
        LocalizedStringResource("Branches on the Right", comment: "Mind map, VoiceOver: layout button"),
        LocalizedStringResource("Branches on Both Sides", comment: "Mind map, VoiceOver: layout button"),
        LocalizedStringResource("Branches Below", comment: "Mind map, VoiceOver: layout button"),
        LocalizedStringResource("Full Screen", comment: "Mind map, VoiceOver: button"),
        LocalizedStringResource("Center the Map", comment: "Mind map, VoiceOver: button"),
        LocalizedStringResource("Zoom In", comment: "Mind map, VoiceOver: button"),
        LocalizedStringResource("Zoom Out", comment: "Mind map, VoiceOver: button"),
    ]

    /// The read-only pages for drawings and diagrams.
    @MainActor
    static var viewerScript: WKUserScript { script(viewer) }

    static let viewer: [LocalizedStringResource] = [
        LocalizedStringResource("Rendering canvas…", comment: "Canvas note: shown while it is drawn"),
        LocalizedStringResource("Could not draw the canvas: %@", comment: "Canvas note that can't be drawn, with the reason"),
        LocalizedStringResource("Rendering diagram…", comment: "Mermaid note: shown while it is drawn"),
        LocalizedStringResource("Diagram error: %@", comment: "Mermaid diagram that can't be drawn, with the reason"),
        LocalizedStringResource("Loading mind map…", comment: "Mind map: shown while it opens"),
        LocalizedStringResource("Mind map error: %@", comment: "Mind map that can't be drawn, with the reason"),
        LocalizedStringResource("Open Link"),
    ]
}
