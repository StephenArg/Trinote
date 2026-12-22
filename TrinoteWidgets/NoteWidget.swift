import AppIntents
import SwiftUI
import UIKit
import WidgetKit

// The note widget (issue #49): a chosen note's title and first lines on the Home Screen (small, medium, large) and the
// Lock Screen (rectangular, inline). It shows the copy the app keeps in the App Group; tapping it opens the note.

struct NoteWidgetEntry: TimelineEntry {
    let date: Date
    /// The note picked for the widget; nil until one is.
    let note: WidgetNoteEntity?
    /// Its copy; nil when the app hasn't written one yet.
    let snapshot: NoteWidgetSnapshot?
    /// The Lock Screen's frosted panel behind the note.
    var showsLockScreenBackground = true
    /// The first line shown, scrolled with the arrows.
    var scrollOffset = 0

    /// The widget gallery's example: a shopping list.
    static var sample: NoteWidgetEntry {
        let lines = [
            NoteWidgetLine(kind: .todo, text: String(localized: "Milk", comment: "Widget gallery example: shopping list item"), isChecked: true),
            NoteWidgetLine(kind: .todo, text: String(localized: "Bread", comment: "Widget gallery example: shopping list item"), isChecked: false),
            NoteWidgetLine(kind: .todo, text: String(localized: "Apples", comment: "Widget gallery example: shopping list item"), isChecked: false),
            NoteWidgetLine(kind: .todo, text: String(localized: "Coffee", comment: "Widget gallery example: shopping list item"), isChecked: false),
        ]
        let snapshot = NoteWidgetSnapshot(
            noteId: "", profileId: "",
            title: String(localized: "Shopping List", comment: "Widget gallery example: note title"),
            symbol: "note.text", typeLabel: "", state: .content, lines: lines, updatedAt: .now
        )
        return NoteWidgetEntry(date: .now, note: nil, snapshot: snapshot)
    }
}

/// A widget size's name in the scroll positions' keys.
func noteWidgetFamilyKey(_ family: WidgetFamily) -> String {
    switch family {
    case .systemSmall: return "small"
    case .systemMedium: return "medium"
    case .systemLarge: return "large"
    case .systemExtraLarge: return "extraLarge"
    case .accessoryRectangular: return "rectangular"
    case .accessoryInline: return "inline"
    case .accessoryCircular: return "circular"
    default: return "other"
    }
}

struct NoteWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoteWidgetEntry {
        .sample
    }

    func snapshot(for configuration: NoteWidgetConfigurationIntent, in context: Context) async -> NoteWidgetEntry {
        if context.isPreview, configuration.note == nil { return .sample }
        return entry(for: configuration, family: context.family)
    }

    /// One entry: the app redraws the widget whenever the note's copy changes, and a scroll arrow when tapped.
    func timeline(for configuration: NoteWidgetConfigurationIntent, in context: Context) async -> Timeline<NoteWidgetEntry> {
        Timeline(entries: [entry(for: configuration, family: context.family)], policy: .never)
    }

    private func entry(for configuration: NoteWidgetConfigurationIntent, family: WidgetFamily) -> NoteWidgetEntry {
        guard let note = configuration.note else {
            return NoteWidgetEntry(date: .now, note: nil, snapshot: nil, showsLockScreenBackground: configuration.lockScreenBackground)
        }
        let store = NoteWidgetStore()
        let snapshot = store.readSnapshot(profileId: note.profileId, noteId: note.noteId)
        let key = NoteWidgetStore.scrollKey(profileId: note.profileId, noteId: note.noteId, family: noteWidgetFamilyKey(family))
        return NoteWidgetEntry(
            date: .now, note: note, snapshot: snapshot,
            showsLockScreenBackground: configuration.lockScreenBackground,
            scrollOffset: store.scrollOffset(key: key)
        )
    }
}

struct NoteWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: NoteWidgetKinds.note, intent: NoteWidgetConfigurationIntent.self, provider: NoteWidgetProvider()) { entry in
            NoteWidgetView(entry: entry)
        }
        .configurationDisplayName(Text("Note", comment: "Widget gallery: name of the note widget"))
        .description(Text("Shows a note, such as a shopping list. Tap it to open the note.", comment: "Widget gallery: description of the note widget"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Views

struct NoteWidgetView: View {
    let entry: NoteWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            .widgetURL(url)
            .containerBackground(for: .widget) {
                Color(.systemBackground)
            }
    }

    private var url: URL? {
        guard let note = entry.note else { return nil }
        return NoteWidgetURL.url(profileId: note.profileId, noteId: note.noteId)
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            inline
        case .accessoryRectangular:
            if entry.showsLockScreenBackground {
                rectangular
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background {
                        AccessoryWidgetBackground()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
            } else {
                rectangular
            }
        default:
            homeScreen
        }
    }

    private var title: String {
        entry.snapshot?.title ?? entry.note?.title ?? ""
    }

    private var symbol: String {
        entry.snapshot?.symbol ?? entry.note?.symbol ?? "note.text"
    }

    // MARK: Lines and scrolling

    private var lines: [NoteWidgetLine] {
        guard let snapshot = entry.snapshot, snapshot.state == .content else { return [] }
        return snapshot.lines
    }

    /// The lines shown at a time and where they start.
    private struct Page {
        /// How many lines fit.
        let visible: Int
        /// The first line shown.
        let offset: Int
        /// Where the last page starts.
        let limit: Int
    }

    private func page(visible: Int) -> Page {
        let visible = max(1, visible)
        let limit = max(0, lines.count - visible)
        return Page(visible: visible, offset: min(max(0, entry.scrollOffset), limit), limit: limit)
    }

    private func shownLines(_ page: Page) -> [(offset: Int, line: NoteWidgetLine)] {
        let end = min(lines.count, page.offset + page.visible)
        guard page.offset < end else { return [] }
        return (page.offset..<end).map { ($0, lines[$0]) }
    }

    /// A note longer than what fits: arrows page through it.
    private func scrolls(_ page: Page) -> Bool {
        entry.note != nil && message == nil && lines.count > page.visible
    }

    /// A text style's line height at the widget's text size: what decides how many lines fit.
    private func lineHeight(_ style: UIFont.TextStyle) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight
    }

    private static let buttonSize = CGSize(width: 26, height: 22)

    @ViewBuilder
    private func scrollButton(_ direction: Int, page: Page) -> some View {
        let isUp = direction < 0
        let canMove = isUp ? page.offset > 0 : page.offset < page.limit
        if let note = entry.note {
            // A page at a time, the last line shown staying in sight.
            let key = NoteWidgetStore.scrollKey(profileId: note.profileId, noteId: note.noteId, family: noteWidgetFamilyKey(family))
            Button(intent: ScrollNoteWidgetIntent(key: key, delta: direction * max(1, page.visible - 1), limit: page.limit)) {
                Image(systemName: isUp ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canMove ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .disabled(!canMove)
            .accessibilityLabel(isUp
                ? Text("Scroll Up", comment: "Widget button: show the note's previous lines")
                : Text("Scroll Down", comment: "Widget button: show the note's next lines"))
        }
    }

    /// Opens the whole note in Trinote, in any widget size (a link wouldn't in the small one).
    @ViewBuilder
    private var openButton: some View {
        if let note = entry.note {
            Button(intent: OpenNoteIntent(note: note)) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.subheadline)
                    .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel(Text("Open in Trinote", comment: "Widget button: open the whole note in the app"))
        }
    }

    // MARK: Lock Screen

    private var inline: some View {
        Label(entry.note == nil && entry.snapshot == nil ? String(localized: "Choose a Note", comment: "Widget without a note picked") : title,
              systemImage: symbol)
    }

    private var rectangular: some View {
        GeometryReader { proxy in
            let row = lineHeight(.caption1) + 1
            rectangular(page: page(visible: Int((proxy.size.height - lineHeight(.headline)) / row)))
        }
    }

    private func rectangular(page: Page) -> some View {
        HStack(alignment: .top, spacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
                if entry.note == nil, entry.snapshot == nil {
                    Text("Choose a Note", comment: "Widget without a note picked")
                        .font(.headline)
                } else {
                    rectangularTitle
                    if let message {
                        Text(message).font(.caption).lineLimit(2)
                    } else {
                        ForEach(shownLines(page), id: \.offset) { _, line in
                            lineView(line, compact: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if scrolls(page) {
                VStack(spacing: 0) {
                    scrollButton(-1, page: page)
                    Spacer(minLength: 0)
                    scrollButton(1, page: page)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The note's title, which opens the whole note; its arrow says so.
    @ViewBuilder
    private var rectangularTitle: some View {
        let label = HStack(spacing: 3) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            Image(systemName: "arrow.up.forward.app")
                .font(.caption2)
        }
        if let note = entry.note {
            Button(intent: OpenNoteIntent(note: note)) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Open in Trinote", comment: "Widget button: open the whole note in the app"))
        } else {
            label
        }
    }

    // MARK: Home Screen

    /// What stands in for the lines when there are none to show.
    private var message: String? {
        if entry.note == nil, entry.snapshot == nil {
            return String(localized: "Touch and hold the widget, then choose Edit Widget to pick a note.", comment: "Widget without a note picked")
        }
        guard let snapshot = entry.snapshot else {
            return String(localized: "Open Trinote to show this note here.", comment: "Widget: the note's copy isn't written yet")
        }
        switch snapshot.state {
        case .content:
            return snapshot.lines.isEmpty ? String(localized: "This note is empty.", comment: "Widget: a note without text") : nil
        case .noText:
            return snapshot.typeLabel
        case .protected:
            return String(localized: "Open Trinote to read it.", comment: "Widget: a protected note")
        case .unavailable:
            return String(localized: "This note is no longer on this device.", comment: "Widget: a deleted or signed-out note")
        }
    }

    private var homeSpacing: CGFloat { family == .systemSmall ? 4 : 5 }

    private var homeLineStyle: UIFont.TextStyle { family == .systemSmall ? .caption1 : .subheadline }

    private var showsFooter: Bool { family != .systemSmall && entry.snapshot != nil && entry.note != nil }

    /// The small widget has no room for the arrows beside its title: they get a row of their own at the bottom.
    private var arrowsAtBottom: Bool { family == .systemSmall }

    /// How many lines fit in `height`: the stack is the title row, the lines, a spacer and the footer (or the
    /// small widget's arrows), with its spacing between each.
    private func homeVisibleCount(height: CGFloat, scrolling: Bool) -> Int {
        let header = max(lineHeight(.headline), Self.buttonSize.height)
        var footer = showsFooter ? lineHeight(.caption2) + homeSpacing : 0
        if arrowsAtBottom, scrolling { footer = Self.buttonSize.height + homeSpacing }
        let row = lineHeight(homeLineStyle) + homeSpacing
        return Int((height - header - footer - homeSpacing) / row)
    }

    private func homePage(height: CGFloat) -> Page {
        let all = page(visible: homeVisibleCount(height: height, scrolling: false))
        // The small widget's arrows take a line's room, so only a note that needs them gives it up.
        guard arrowsAtBottom, lines.count > all.visible else { return all }
        return page(visible: homeVisibleCount(height: height, scrolling: true))
    }

    private var homeScreen: some View {
        GeometryReader { proxy in
            homeScreen(page: homePage(height: proxy.size.height))
        }
    }

    private func homeScreen(page: Page) -> some View {
        VStack(alignment: .leading, spacing: homeSpacing) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                Text(entry.note == nil && entry.snapshot == nil ? String(localized: "Choose a Note", comment: "Widget without a note picked") : title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    if scrolls(page), !arrowsAtBottom {
                        scrollButton(-1, page: page)
                        scrollButton(1, page: page)
                    }
                    openButton
                }
            }
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(family == .systemSmall ? 4 : 3)
            } else {
                ForEach(shownLines(page), id: \.offset) { _, line in
                    lineView(line, compact: false)
                }
            }
            Spacer(minLength: 0)
            if arrowsAtBottom, scrolls(page) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    scrollButton(-1, page: page)
                    scrollButton(1, page: page)
                }
            }
            if showsFooter, let snapshot = entry.snapshot {
                Text("Updated \(Text(snapshot.updatedAt, style: .time))", comment: "Widget footer: when the note's copy was written")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: A line

    @ViewBuilder
    private func lineView(_ line: NoteWidgetLine, compact: Bool) -> some View {
        let font: Font = compact ? .caption : (family == .systemSmall ? .caption : .subheadline)
        Group {
            if line.kind == .todo, let todoIndex = line.todoIndex, let note = entry.note {
                // A to-do row ticks and unticks; the rest of the widget opens the note.
                Toggle(
                    isOn: line.isChecked == true,
                    intent: ToggleNoteWidgetTodoIntent(
                        profileId: note.profileId, noteId: note.noteId, todoIndex: todoIndex, text: line.text,
                        isChecked: line.isChecked != true
                    )
                ) {
                    Text(line.text)
                }
                .toggleStyle(NoteWidgetCheckboxStyle())
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    switch line.kind {
                    case .todo:
                        NoteWidgetCheckbox(isChecked: line.isChecked == true)
                    case .bullet:
                        Text(line.marker ?? "•")
                            .foregroundStyle(.secondary)
                    case .heading, .paragraph:
                        EmptyView()
                    }
                    NoteWidgetLineText(text: Text(line.text), isChecked: line.isChecked == true, isHeading: line.kind == .heading)
                }
            }
        }
        .font(font)
        .padding(.leading, CGFloat(min(line.level, 4)) * 10)
    }
}

/// A to-do item's box.
private struct NoteWidgetCheckbox: View {
    let isChecked: Bool

    var body: some View {
        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
            .foregroundStyle(isChecked ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
    }
}

/// A line's text: a ticked item's struck through and dimmed, a heading's bold.
private struct NoteWidgetLineText: View {
    let text: Text
    let isChecked: Bool
    var isHeading = false

    var body: some View {
        text
            .fontWeight(isHeading ? .semibold : .regular)
            .strikethrough(isChecked)
            .foregroundStyle(isChecked ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .lineLimit(1)
    }
}

/// A to-do row in a widget: the whole row is the toggle, drawn as Trinote's box and text.
private struct NoteWidgetCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            NoteWidgetCheckbox(isChecked: configuration.isOn)
            configuration.label
                .strikethrough(configuration.isOn)
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
