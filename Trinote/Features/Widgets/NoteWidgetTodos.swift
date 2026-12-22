import Foundation
import UIKit
import WidgetKit

/// Ticks and unticks a to-do item in a note's body, as a widget asked (`NoteWidgetTodoToggle`). The item is found by
/// its place among the note's to-do items, counted as `NoteWidgetText` counts them; when the note changed meanwhile
/// and the item there has other text, by its text.
enum NoteWidgetTodoEditor {
    enum Format {
        /// A text note's HTML (Trilium's `ul.todo-list`, or the editor's `ul[data-type="taskList"]`).
        case html
        /// A Markdown note's `- [ ]` and `- [x]` lines.
        case markdown

        init?(noteType: String, mime: String) {
            switch NoteType(serverType: noteType) {
            case .text:
                self = .html
            case .markdown:
                self = .markdown
            case .code where CodeNoteLanguage.isMarkdownMime(mime):
                self = .markdown
            default:
                return nil
            }
        }
    }

    /// `body` with the item ticked or unticked; `body` itself when the item already is; nil when it isn't there.
    static func toggled(_ body: String, format: Format, toggle: NoteWidgetTodoToggle) -> String? {
        switch format {
        case .html: return toggledHTML(body, toggle: toggle)
        case .markdown: return toggledMarkdown(body, toggle: toggle)
        }
    }

    /// The item the widget meant: at its place when the text there is the same, else the first with its text (one not
    /// yet in the state asked for first).
    private static func pick<Item>(
        _ items: [Item], toggle: NoteWidgetTodoToggle,
        index: (Item) -> Int, text: (Item) -> String, isChecked: (Item) -> Bool
    ) -> Item? {
        if let item = items.first(where: { index($0) == toggle.todoIndex && text($0) == toggle.text }) { return item }
        let sameText = items.filter { text($0) == toggle.text }
        return sameText.first(where: { isChecked($0) != toggle.isChecked }) ?? sameText.first
    }

    // MARK: HTML

    struct HTMLItem {
        let index: Int
        /// The item's `<li …>` tag.
        let tagRange: NSRange
        /// Its own content: from after the tag to its end or the list nested in it.
        let contentRange: NSRange
        let text: String
        let isChecked: Bool
    }

    /// The to-do items of `html`, in the order `NoteWidgetText.fromHTML` counts them.
    static func todoItems(html: String) -> [HTMLItem] {
        let masked = maskedHTML(html) as NSString
        let length = masked.length
        var items: [HTMLItem] = []
        var lists: [Bool] = []
        var count = 0
        var open: (index: Int, tag: NSRange, start: Int)?

        func close(at end: Int) {
            guard let current = open else { return }
            open = nil
            let content = NSRange(location: current.start, length: max(0, end - current.start))
            let itemHTML = masked.substring(with: content)
            let tag = masked.substring(with: current.tag)
            let checked = tag.range(of: #"data-checked\s*=\s*"true""#, options: [.regularExpression, .caseInsensitive]) != nil
                || NoteWidgetText.isChecked(itemHTML: itemHTML)
            items.append(HTMLItem(index: current.index, tagRange: current.tag, contentRange: content, text: firstLineText(itemHTML), isChecked: checked))
        }

        for match in NoteWidgetText.blockTagPattern.matches(in: masked as String, range: NSRange(location: 0, length: length)) {
            let isClosing = masked.substring(with: match.range(at: 1)) == "/"
            let tag = masked.substring(with: match.range(at: 2)).lowercased()
            let attributes = masked.substring(with: match.range(at: 3))
            switch tag {
            case "ul", "ol":
                close(at: match.range.location)
                if isClosing {
                    if !lists.isEmpty { lists.removeLast() }
                } else {
                    lists.append(tag == "ul" && (attributes.range(of: "todo-list", options: .caseInsensitive) != nil
                        || attributes.range(of: "taskList", options: .caseInsensitive) != nil))
                }
            case "li":
                close(at: match.range.location)
                if !isClosing, lists.last == true {
                    open = (count, match.range, match.range.location + match.range.length)
                    count += 1
                }
            default:
                continue
            }
        }
        close(at: length)
        return items
    }

    static func toggledHTML(_ html: String, toggle: NoteWidgetTodoToggle) -> String? {
        let items = todoItems(html: html)
        guard let item = pick(items, toggle: toggle, index: \.index, text: \.text, isChecked: \.isChecked) else { return nil }
        guard item.isChecked != toggle.isChecked else { return html }
        let result = NSMutableString(string: html)
        // The checkbox first: it comes after the tag, so the tag's place stays where it was found.
        let content = result.substring(with: item.contentRange)
        if let input = content.range(of: "<input[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            let inputRange = NSRange(input, in: content)
            let tag = (content as NSString).substring(with: inputRange)
            result.replaceCharacters(
                in: NSRange(location: item.contentRange.location + inputRange.location, length: inputRange.length),
                with: checkbox(tag, checked: toggle.isChecked)
            )
        }
        let tag = result.substring(with: item.tagRange)
        result.replaceCharacters(in: item.tagRange, with: listItemTag(tag, checked: toggle.isChecked))
        return result as String
    }

    /// An `<input>` tag ticked (`checked="checked"`, as Trilium writes it) or not.
    static func checkbox(_ tag: String, checked: Bool) -> String {
        var result = tag.replacingOccurrences(
            of: #"\s+checked(\s*=\s*("[^"]*"|'[^']*'|[^\s>]+))?(?=[\s/>])"#, with: "", options: [.regularExpression, .caseInsensitive]
        )
        guard checked else { return result }
        // After `type="checkbox"`, where Trilium writes it.
        if let type = result.range(of: #"type\s*=\s*"checkbox""#, options: [.regularExpression, .caseInsensitive]) {
            result.insert(contentsOf: " checked=\"checked\"", at: type.upperBound)
        } else if let open = result.range(of: "<input", options: .caseInsensitive) {
            result.insert(contentsOf: " checked=\"checked\"", at: open.upperBound)
        }
        return result
    }

    /// An `<li>` tag for Done or None, as a plain tap in Trilium leaves it: a custom state and its tooltip go, and the
    /// editor's `data-checked` follows.
    static func listItemTag(_ tag: String, checked: Bool) -> String {
        var result = tag
        if result.range(of: "data-trilium-task-state", options: .caseInsensitive) != nil {
            for attribute in ["data-trilium-task-state", "title"] {
                result = result.replacingOccurrences(
                    of: #"\s+"# + attribute + #"\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, with: "", options: [.regularExpression, .caseInsensitive]
                )
            }
        }
        return result.replacingOccurrences(
            of: #"data-checked\s*=\s*"(true|false)""#, with: "data-checked=\"\(checked)\"", options: [.regularExpression, .caseInsensitive]
        )
    }

    /// The item's first line, as `NoteWidgetText` makes it: the text of its first block with any text.
    private static func firstLineText(_ itemHTML: String) -> String {
        let ns = itemHTML as NSString
        var position = 0
        var segments: [String] = []
        for match in NoteWidgetText.blockTagPattern.matches(in: itemHTML, range: NSRange(location: 0, length: ns.length)) {
            segments.append(ns.substring(with: NSRange(location: position, length: match.range.location - position)))
            position = match.range.location + match.range.length
        }
        segments.append(ns.substring(from: position))
        for segment in segments {
            let withoutCheckboxes = segment.replacingOccurrences(of: "<input[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
            let text = NoteWidgetText.collapse(NotePlainText.fromHTML(withoutCheckboxes))
            if !text.isEmpty { return NoteWidgetText.clip(text) }
        }
        return ""
    }

    /// `html` with comments, styles and scripts blanked out at the same length, so nothing in them counts as an item
    /// and places found in it are places in `html`.
    private static func maskedHTML(_ html: String) -> String {
        let result = NSMutableString(string: html)
        for pattern in ["<style[^>]*>[\\s\\S]*?</style>", "<script[^>]*>[\\s\\S]*?</script>", "<!--[\\s\\S]*?-->"] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: result as String, range: NSRange(location: 0, length: result.length)) {
                result.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
            }
        }
        return result as String
    }

    // MARK: Markdown

    private static let markdownBox = try! NSRegularExpression(pattern: #"([-*+]\s+)\[([ xX])\]"#)

    static func toggledMarkdown(_ markdown: String, toggle: NoteWidgetTodoToggle) -> String? {
        var lines = markdown.components(separatedBy: "\n")
        struct Item { let line: Int; let index: Int; let text: String; let isChecked: Bool }
        var items: [Item] = []
        var inFence = false
        var count = 0
        for (number, rawLine) in lines.enumerated() {
            let line = MarkdownBlockMarkers.stripping(rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            guard !inFence else { continue }
            let ns = line as NSString
            guard let match = NoteWidgetText.todoPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let text = NoteWidgetText.clip(NoteWidgetText.inline(ns.substring(with: match.range(at: 3))))
            items.append(Item(line: number, index: count, text: text, isChecked: ns.substring(with: match.range(at: 2)) != " "))
            count += 1
        }
        guard let item = pick(items, toggle: toggle, index: \.index, text: \.text, isChecked: \.isChecked) else { return nil }
        guard item.isChecked != toggle.isChecked else { return markdown }
        let line = lines[item.line]
        let ns = line as NSString
        guard let box = markdownBox.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        lines[item.line] = ns.replacingCharacters(in: box.range(at: 2), with: toggle.isChecked ? "x" : " ")
        return lines.joined(separator: "\n")
    }
}

/// Writes a tick from a widget into its note, in the app (`NoteWidgetTodoRouter`), also when iOS started Trinote only
/// for it. The widget can't be tapped again until its action returns, so the action only keeps the tick and shows it
/// (`receive`), and the saving happens after it, under a background task (`drain`).
///
/// With the server in reach and no edit of the note waiting to upload, the note is read from the server, changed and
/// saved there, so a change made elsewhere isn't overwritten. Otherwise the change is made on the device and uploads
/// with the next sync, as a tick in the reading view does. A tick stays in the App Group's list until it's written,
/// so every copy of the note written meanwhile shows it.
@MainActor
enum NoteWidgetTodoSync {
    private static var draining: Task<Void, Never>?

    /// The widget's action: keeps the tick, then lets the widget go while it's written.
    static func receive(_ toggle: NoteWidgetTodoToggle) {
        NoteWidgetStore().addPendingToggle(toggle)
        startDraining()
    }

    /// Writes the waiting ticks, oldest first; ticks that arrive meanwhile join the same pass.
    static func startDraining() {
        guard draining == nil else { return }
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Widget tick") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        draining = Task { @MainActor in
            await drain()
            draining = nil
            if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
        }
    }

    /// Ticks kept while iOS ran them in the widget extension, or left when Trinote was stopped: written once the
    /// session is ready. Doesn't wait for them: a drain under way picks them up.
    static func applyPending() {
        startDraining()
    }

    private static func drain() async {
        let store = NoteWidgetStore()
        // However many arrive meanwhile, a pass ends; a file that can't be written can't keep it going.
        for _ in 0..<100 {
            guard let toggle = store.readPendingToggles().first, !Task.isCancelled else { return }
            // Without the notes' store the tick waits for the next pass.
            guard await apply(toggle) else { return }
            // A newer tick of the same item stays for the next round.
            store.removePendingToggle(toggle)
            NoteWidgetPublisher.shared.republish(noteId: toggle.noteId, profileId: toggle.profileId)
        }
    }

    /// Writes `toggle` into its note; false when the notes' store can't be opened.
    @discardableResult
    static func apply(_ toggle: NoteWidgetTodoToggle) async -> Bool {
        do {
            try await PersistenceManager.initializeShared()
        } catch {
            return false
        }
        let persistence = PersistenceManager.shared
        if !persistence.hasPendingNoteBodyUpload(noteId: toggle.noteId, serverProfileId: toggle.profileId),
           let session = try? await ShortcutSession.acquire(profileId: toggle.profileId) {
            do {
                try await writeOnServer(toggle, session: session, persistence: persistence)
                return true
            } catch {
                Log.sync.warning("A widget's tick couldn't be saved on the server, kept on the device: \(error)")
            }
        }
        writeOnDevice(toggle, persistence: persistence)
        return true
    }

    static func writeOnServer(_ toggle: NoteWidgetTodoToggle, session: ShortcutSession, persistence: PersistenceManager) async throws {
        let client = session.client
        let note = try await client.getNote(toggle.noteId)
        let policy = CacheExclusionPolicy(persistence: persistence)
        guard !note.isDeleted, !note.isProtected, let format = NoteWidgetTodoEditor.Format(noteType: note.type, mime: note.mime) else { return }
        let data = try await client.getNoteContent(toggle.noteId)
        let body = String(decoding: data, as: UTF8.self)
        var saved = body
        var savedNote = note
        if let edited = NoteWidgetTodoEditor.toggled(body, format: format, toggle: toggle), edited != body {
            try await client.updateNoteContent(toggle.noteId, content: Data(edited.utf8), contentType: note.mime)
            saved = edited
            // Its new modification date, so a later edit on the device isn't taken for a conflict.
            savedNote = (try? await client.getNote(toggle.noteId)) ?? note
        }
        // The device's copy follows: the saved body, or the server's when the item had gone.
        try? persistence.cacheNoteIfAllowed(from: savedNote, serverProfileId: toggle.profileId, policy: policy)
        try? persistence.cacheNoteContentIfAllowed(
            toggle.noteId, content: Data(saved.utf8), parentNoteIds: savedNote.parentNoteIds, serverProfileId: toggle.profileId,
            utcDateModified: savedNote.utcDateModified, policy: policy
        )
        try? persistence.commitBatch()
        session.notesChanged([toggle.noteId])
    }

    static func writeOnDevice(_ toggle: NoteWidgetTodoToggle, persistence: PersistenceManager) {
        guard let note = try? persistence.fetchCachedNote(id: toggle.noteId, serverProfileId: toggle.profileId), !note.isProtected,
              let format = NoteWidgetTodoEditor.Format(noteType: note.noteType, mime: note.mime),
              let data = persistence.readablePendingNoteBody(noteId: toggle.noteId, serverProfileId: toggle.profileId) ?? note.readableContent
        else { return }
        let body = String(decoding: data, as: UTF8.self)
        guard let edited = NoteWidgetTodoEditor.toggled(body, format: format, toggle: toggle), edited != body else { return }
        let content = Data(edited.utf8)
        do {
            try persistence.cacheNoteContentIfAllowed(
                toggle.noteId, content: content, parentNoteIds: note.parentNoteIds, serverProfileId: toggle.profileId,
                policy: CacheExclusionPolicy(persistence: persistence)
            )
            try persistence.upsertPendingNoteBodyUpload(noteId: toggle.noteId, body: content, mime: note.mime, serverProfileId: toggle.profileId)
        } catch {
            Log.persistence.error("A widget's tick couldn't be saved on the device: \(error)")
            return
        }
        AppState.current?.backgroundSyncPendingChanges()
    }
}
