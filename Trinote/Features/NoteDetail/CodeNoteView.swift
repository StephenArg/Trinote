import SwiftUI
import UIKit

/// Re-renders Markdown when its text or the server's task states change.
private struct MarkdownRenderKey: Equatable {
    let content: String
    let states: [TaskStateDefinition]
}

private enum CodeNoteTextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct CodeNoteView: View {
    let content: String
    let mime: String
    /// Server base URL so relative `api/…` links in Markdown preview resolve like text notes.
    var baseURL: URL?
    var findControl: FindOnPageControl?
    /// Opens a Trilium note when a rendered Markdown internal hash link is tapped.
    var onNoteLinkTapped: ((String) -> Void)?
    /// A rendered Markdown link pointing inside a note (a block or a bookmark).
    var onNoteJumpLinkTapped: ((String, NoteJumpTarget) -> Void)?
    /// Loads attachment bytes for Markdown hash links that target `viewMode=attachments`.
    var loadAttachmentPreview: ((String) async -> AttachmentPreviewItem?)?
    /// Called when the user picks a new language from the MIME pill.
    var onMimeSelected: ((String) -> Void)?
    /// Sets the `index`-th Markdown to-do item to a task state (writes its symbol into the source).
    var onTaskStateSet: ((_ index: Int, _ stateName: String) -> Void)?
    /// Edit States in the state menu.
    var onEditTaskStates: (() -> Void)?
    /// The state menu opened.
    var onTaskStateMenuShown: (() -> Void)?
    /// The task states the rendered Markdown draws and offers.
    var taskStates: TaskStateWebConfig = .plain
    /// Matches text-note checkbox toggles: lets `HTMLNoteView` skip a full reload when only a task state changed.
    var checkboxOnlyRevision: Int = 0
    /// The Run button's title (Trilium's `#executeTitle`, else "Run"); the button shows only with `onRun`.
    var runTitle: String?
    /// Runs the note (script notes only).
    var onRun: (() -> Void)?
    /// When nothing follows this view on the page: the page's own space after it (the floating buttons' clearance,
    /// which takes the body's background too). The body then reaches down to the bottom of the screen. Nil keeps the
    /// body as tall as its text.
    var fillReserve: CGFloat?
    /// Set for an icon pack note (Trilium v0.102+): the JSON gets a Source / Preview switch, the preview a grid of its icons.
    var iconPack: IconPackNoteInfo?

    @ChosenCodeTheme() private var codeTheme
    @State private var bodyWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat = 160
    @State private var renderedHTML: String = ""
    @State private var showLanguagePicker = false
    /// Source, Split or Preview for Markdown notes, remembered across notes. Preview first, since reading is what this
    /// view is for.
    @AppStorage("markdownReadingViewMode") private var markdownModeRaw = MarkdownViewMode.preview.rawValue
    /// Source or Preview for icon pack notes, remembered across them; the preview first, as in Trilium.
    @AppStorage("iconPackReadingViewMode") private var iconPackModeRaw = MarkdownViewMode.preview.rawValue
    /// Last markdown we fully converted into `renderedHTML` (for state-change-only skip).
    @State private var lastConvertedMarkdown: String?
    /// The task states `renderedHTML` was converted with.
    @State private var lastConvertedStates: [TaskStateDefinition]?
    /// What's visible from the top of this view down, with the note at the top, and the controls' height: Split fills
    /// what's left, so both halves are on screen together.
    @State private var spaceBelow: CGFloat = 0
    @State private var controlsHeight: CGFloat = 0

    @Environment(AppState.self) private var appState: AppState?

    private func wikiLinkTitles(in markdown: String) -> [String: String] {
        appState?.cachedNoteTitles(MarkdownToNoteHTML.wikiLinkNoteIds(in: markdown)) ?? [:]
    }

    private var isMarkdown: Bool {
        CodeNoteLanguage.isMarkdownMime(mime)
    }

    private var markdownMode: MarkdownViewMode {
        MarkdownViewMode.stored(markdownModeRaw, offering: MarkdownViewMode.readingModes, fallback: .preview)
    }

    private var markdownModeBinding: Binding<MarkdownViewMode> {
        Binding(get: { markdownMode }, set: { markdownModeRaw = $0.rawValue })
    }

    private static let iconPackModes: [MarkdownViewMode] = [.source, .preview]

    private var iconPackMode: MarkdownViewMode {
        MarkdownViewMode.stored(iconPackModeRaw, offering: Self.iconPackModes, fallback: .preview)
    }

    private var iconPackModeBinding: Binding<MarkdownViewMode> {
        Binding(get: { iconPackMode }, set: { iconPackModeRaw = $0.rawValue })
    }

    /// What the body shows: always the source for code.
    private var shownMode: MarkdownViewMode {
        if iconPack != nil { return iconPackMode }
        return isMarkdown ? markdownMode : .source
    }

    /// The body's least height when it fills the screen: the visible space below the controls, less what follows.
    private var bodyFillHeight: CGFloat {
        guard let fillReserve, spaceBelow > 1 else { return 0 }
        return max(0, spaceBelow - controlsHeight - fillReserve)
    }

    /// Split's height: the visible space below the controls, so the two halves fit on screen together.
    private var splitHeight: CGFloat {
        guard spaceBelow > 1 else { return 480 }
        return max(320, spaceBelow - controlsHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    // Only where the language can change (not an icon pack kept as a file note).
                    if onMimeSelected != nil {
                        Button {
                            showLanguagePicker = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(CodeNoteLanguage.displayTitle(for: mime))
                                    .font(.caption.weight(.medium))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityLabel(String(localized: "Code language", comment: "Accessibility: code note language pill"))
                        .accessibilityHint(String(localized: "Changes the note’s language", comment: "Accessibility hint for language pill"))
                    }
                    Spacer()
                    if let onRun {
                        Button(action: onRun) {
                            Label(runTitle ?? String(localized: "Run", comment: "Button that runs a script note"), systemImage: "play.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityHint(String(localized: "Runs the script and shows its output", comment: "Accessibility hint for the Run button"))
                    }
                    Button {
                        UIPasteboard.general.string = content
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityLabel("Copy code to clipboard")
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                if iconPack != nil {
                    MarkdownViewModePicker(
                        mode: iconPackModeBinding,
                        modes: Self.iconPackModes,
                        label: String(localized: "Icon Pack View", comment: "Accessibility: the control that switches an icon pack note between its JSON and its icons")
                    )
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                } else if isMarkdown {
                    MarkdownViewModePicker(mode: markdownModeBinding, modes: MarkdownViewMode.readingModes)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if abs(height - controlsHeight) > 0.5 { controlsHeight = height }
            }

            switch shownMode {
            case .preview:
                if let iconPack {
                    IconPackPreviewView(content: content, info: iconPack)
                        .frame(minHeight: bodyFillHeight, alignment: .top)
                        .background(Color(.secondarySystemGroupedBackground))
                } else {
                    renderedView(findControl: findControl)
                        .frame(minHeight: bodyFillHeight, alignment: .top)
                        .background(Color(.secondarySystemGroupedBackground))
                }
            case .source:
                sourceView(findControl: findControl)
            case .split:
                // Find on page searches the rendered side, as in Preview.
                MarkdownSplitLayout(sourceScrollsItself: false) {
                    sourceView(findControl: nil, fillsHeight: true)
                } preview: {
                    ScrollView {
                        renderedView(findControl: findControl)
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                }
                .frame(height: splitHeight)
            }
        }
        .background {
            if shownMode == .split || fillReserve != nil {
                NoteSpaceBelowReader { space in
                    if abs(space - spaceBelow) > 0.5 { spaceBelow = space }
                }
            }
        }
        .task(id: MarkdownRenderKey(content: content, states: taskStates.states)) {
            guard isMarkdown else {
                renderedHTML = ""
                lastConvertedMarkdown = nil
                return
            }
            let source = content
            let states = taskStates.states
            // Task-state changes already updated the live DOM; skip reconvert+reload to avoid flicker.
            if let previous = lastConvertedMarkdown, lastConvertedStates == states,
               MarkdownToNoteHTML.equalsIgnoringTaskMarkers(previous, source) {
                lastConvertedMarkdown = source
                return
            }
            // Convert on the calling executor so the first paint is real HTML (async left a blank flash).
            let html = MarkdownToNoteHTML.convert(source, options: .markdownNote(taskStates: states, noteTitles: wikiLinkTitles(in: source)))
            renderedHTML = html
            lastConvertedMarkdown = source
            lastConvertedStates = states
        }
        .onChange(of: markdownModeRaw) { _, _ in
            // State changes leave `renderedHTML` intentionally stale (live DOM already matches). Reconvert
            // when the rendered side comes back so a remounted WebView shows the saved markers.
            guard isMarkdown, markdownMode != .source else { return }
            let source = content
            let states = taskStates.states
            let titles = wikiLinkTitles(in: source)
            Task {
                let html = await Task.detached(priority: .userInitiated) {
                    MarkdownToNoteHTML.convert(source, options: .markdownNote(taskStates: states, noteTitles: titles))
                }.value
                renderedHTML = html
                lastConvertedMarkdown = source
                lastConvertedStates = states
            }
        }
        .onPreferenceChange(CodeNoteTextWidthKey.self) { w in
            bodyWidth = w
            viewportHeight = CodeNoteView.naturalCodeBodyHeight(text: content, availableWidth: w)
        }
        .onChange(of: content) { _, new in
            viewportHeight = CodeNoteView.naturalCodeBodyHeight(text: new, availableWidth: bodyWidth)
        }
        .sheet(isPresented: $showLanguagePicker) {
            CodeNoteLanguagePickerSheet(
                currentMime: mime,
                onSelect: { selected in
                    showLanguagePicker = false
                    guard selected != mime else { return }
                    onMimeSelected?(selected)
                }
            )
        }
    }

    /// The Markdown rendered through the text-note web view (tables, Mermaid, to-do styles, find on page).
    private func renderedView(findControl: FindOnPageControl?) -> some View {
        HTMLNoteView(
            html: renderedHTML.isEmpty ? "<p></p>" : renderedHTML,
            baseURL: baseURL,
            checkboxOnlyRevision: checkboxOnlyRevision,
            onNoteLinkTapped: onNoteLinkTapped,
            onNoteJumpLinkTapped: onNoteJumpLinkTapped,
            onTaskStateSet: onTaskStateSet,
            onEditTaskStates: onEditTaskStates,
            onTaskStateMenuShown: onTaskStateMenuShown,
            loadAttachmentPreview: loadAttachmentPreview,
            findControl: findControl,
            listInteractionEnabled: onTaskStateSet != nil,
            taskStates: taskStates,
            allowListReorder: false,
            allowCollapsibleReorder: false,
            detectsData: true
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    /// - Parameter fillsHeight: In Split the text view takes its pane's height and scrolls inside it; otherwise it's as
    ///   tall as its text, and the note scrolls.
    private func sourceView(findControl: FindOnPageControl?, fillsHeight: Bool = false) -> some View {
        CodeReadonlyTextView(
            text: content,
            mime: mime,
            theme: codeTheme,
            findControl: findControl
        )
        .frame(maxWidth: .infinity)
        .frame(height: fillsHeight ? nil : max(viewportHeight, bodyFillHeight))
        .frame(maxHeight: fillsHeight ? .infinity : nil)
        .background {
            GeometryReader { g in
                Color.clear.preference(key: CodeNoteTextWidthKey.self, value: g.size.width)
            }
        }
        .background(CodeThemeBackground())
    }

    /// Width from `GeometryReader` is often `0` on the first pass; using that for measurement forces a ~`minH` frame until a second pass, which can never arrive. Fall back to the window width (minus a typical inset) for **measurement** only; the real width still applies once layout settles.
    private static func widthForTextMeasurement(geometryWidth: CGFloat) -> CGFloat {
        if geometryWidth > 1 {
            return geometryWidth
        }
        let window = AppDelegate.foregroundWindowFrameInScreen.width
        return max(280, window - 64)
    }

    /// Read-only code body height. Uses `UITextView`’s `sizeThatFits` to match `CodeReadonlyTextView` (NSString `boundingRect` often over-estimates and leaves a blank band at the bottom).
    private static func naturalCodeBodyHeight(text: String, availableWidth: CGFloat) -> CGFloat {
        let minH: CGFloat = 120
        let w = widthForTextMeasurement(geometryWidth: availableWidth)
        let h = textViewMeasureHeight(matching: text, width: w)
        return max(minH, h)
    }

    private static func textViewMeasureHeight(matching text: String, width: CGFloat) -> CGFloat {
        let tv = UITextView()
        tv.isScrollEnabled = false
        tv.isEditable = false
        tv.font = UIFont.monospacedSystemFont(ofSize: 17, weight: .regular)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        tv.text = text
        let sz = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return ceil(sz.height)
    }
}

// MARK: - Language picker

/// The language list as its own sheet: full height from the start, and it stays put while the list scrolls (Cancel
/// closes it).
struct CodeNoteLanguagePickerSheet: View {
    let currentMime: String
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CodeNoteLanguageList(currentMime: currentMime, onSelect: onSelect)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", comment: "Dismiss language picker")) {
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }
}

/// The New Note sheets' Language row, shown when the type is Code: the language new code notes get, kept for the
/// next one.
struct NewNoteCodeLanguageRow: View {
    @AppStorage(NewCodeNoteLanguage.storageKey) private var mime = NewCodeNoteLanguage.plainText
    @State private var showsPicker = false

    var body: some View {
        LabeledContent(String(localized: "Language", comment: "Code note language picker title")) {
            Button {
                showsPicker = true
            } label: {
                HStack(spacing: 4) {
                    Text(CodeNoteLanguage.displayTitle(for: mime))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $showsPicker) {
            CodeNoteLanguagePickerSheet(currentMime: mime) { picked in
                mime = picked
                showsPicker = false
            }
        }
    }
}

/// Trilium's code languages, searchable, with the note's current one ticked. Used by the language pill on code
/// notes and by Change Note Type.
struct CodeNoteLanguageList: View {
    let currentMime: String
    /// Offers a first row that leaves the language to be guessed; it selects an empty MIME type.
    var automaticTitle: String?
    var isAutomatic = false
    var onSelect: (String) -> Void

    @State private var query = ""

    private var filtered: [CodeNoteLanguage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return CodeNoteLanguage.defaults }
        return CodeNoteLanguage.defaults.filter {
            $0.title.lowercased().contains(q) || $0.mime.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            if !currentMime.isEmpty,
               !CodeNoteLanguage.defaults.contains(where: { $0.mime.caseInsensitiveCompare(currentMime) == .orderedSame }) {
                Section {
                    languageRow(
                        title: CodeNoteLanguage.displayTitle(for: currentMime),
                        mime: currentMime,
                        isCurrent: true
                    )
                } header: {
                    Text(String(localized: "Current", comment: "Code language picker: current MIME not in defaults"))
                }
            }
            if let automaticTitle, query.isEmpty {
                Section { languageRow(title: automaticTitle, mime: "", isCurrent: isAutomatic) }
            }
            Section {
                ForEach(filtered) { lang in
                    languageRow(
                        title: lang.title,
                        mime: lang.mime,
                        isCurrent: lang.mime.caseInsensitiveCompare(currentMime) == .orderedSame
                    )
                }
            }
        }
        .searchable(
            text: $query,
            prompt: String(localized: "Search languages", comment: "Code language picker search prompt")
        )
        .navigationTitle(String(localized: "Language", comment: "Code note language picker title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func languageRow(title: String, mime: String, isCurrent: Bool) -> some View {
        Button {
            onSelect(mime)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if !mime.isEmpty {
                        Text(mime)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isCurrent {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

// MARK: - Read-only monospaced text with optional in-page find

private struct CodeReadonlyTextView: UIViewRepresentable {
    let text: String
    let mime: String
    let theme: CodeTheme?
    var findControl: FindOnPageControl?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .monospacedSystemFont(ofSize: 17, weight: .regular)
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        tv.textContainer.lineFragmentPadding = 0
        tv.isScrollEnabled = true
        tv.alwaysBounceVertical = false
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = true
        context.coordinator.textView = tv
        context.coordinator.show(text, mime: mime, theme: theme, findControl: findControl)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.textView = uiView
        context.coordinator.show(text, mime: mime, theme: theme, findControl: findControl)
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.colouring?.cancel()
    }

    @MainActor
    final class Coordinator {
        private struct Shown: Equatable {
            let text: String
            let mime: String
            let theme: CodeTheme?
        }

        weak var textView: UITextView?
        private(set) var colouring: Task<Void, Never>?
        private var shown: Shown?
        private var baseAttributedText = NSAttributedString()
        private weak var findControl: FindOnPageControl?

        /// The text at once, and its colours when they are ready.
        func show(_ text: String, mime: String, theme: CodeTheme?, findControl: FindOnPageControl?) {
            self.findControl = findControl
            let wanted = Shown(text: text, mime: mime, theme: theme)
            if wanted != shown {
                colouring?.cancel()
                colouring = nil
                shown = wanted
                if let coloured = CodeSyntaxHighlighter.cached(text, mime: mime, theme: theme) {
                    draw(coloured)
                } else {
                    draw(CodeSyntaxHighlighter.plain(text, theme: theme))
                    colouring = Task { [weak self] in
                        guard let coloured = await CodeSyntaxHighlighter.highlighted(text, mime: mime, theme: theme),
                              let self, !Task.isCancelled, self.shown == wanted else { return }
                        self.draw(coloured)
                        self.register(text)
                    }
                }
            }
            register(text)
        }

        private func draw(_ attributed: NSAttributedString) {
            baseAttributedText = attributed
            guard let textView else { return }
            let selection = textView.selectedRange
            textView.attributedText = attributed
            if selection.length > 0, NSMaxRange(selection) <= attributed.length { textView.selectedRange = selection }
        }

        /// Re-finds when the text is a new one, keeping the active match.
        private func register(_ text: String) {
            guard let textView else { return }
            findControl?.registerCodeTextView(textView, plainText: text, baseAttributedText: baseAttributedText)
        }
    }
}

/// The strip under a code body that reaches the bottom of the screen, in the body's own background.
struct CodeBodyClearance: View {
    let mime: String
    let isIconPack: Bool
    @AppStorage("markdownReadingViewMode") private var markdownModeRaw = MarkdownViewMode.preview.rawValue
    @AppStorage("iconPackReadingViewMode") private var iconPackModeRaw = MarkdownViewMode.preview.rawValue

    var body: some View {
        if showsCode { CodeThemeBackground() } else { Color(.secondarySystemGroupedBackground) }
    }

    private var showsCode: Bool {
        if isIconPack { return iconPackModeRaw == MarkdownViewMode.source.rawValue }
        return !CodeNoteLanguage.isMarkdownMime(mime) || markdownModeRaw == MarkdownViewMode.source.rawValue
    }
}

#Preview {
    CodeNoteView(content: """
    func hello() {
        print("Hello, world!")
    }
    """, mime: "text/x-swift")
}

#Preview("Markdown") {
    CodeNoteView(content: """
    # Hello

    Some **bold** and *italic* text with [a link](https://example.com).

    | A | B |
    |---|---|
    | 1 | 2 |

    ```mermaid
    flowchart LR
      A --> B
    ```

    - [x] done
    - [ ] todo

    - one
      - nested
    """, mime: "text/x-markdown")
}
