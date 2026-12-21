import AppIntents
import SwiftUI
import WidgetKit

// The note widget (issue #49): a chosen note's title and first lines on the Home Screen (small, medium, large) and the
// Lock Screen (rectangular, inline). It shows the copy the app keeps in the App Group; tapping it opens the note.

struct NoteWidgetEntry: TimelineEntry {
    let date: Date
    /// The note picked for the widget; nil until one is.
    let note: WidgetNoteEntity?
    /// Its copy; nil when the app hasn't written one yet.
    let snapshot: NoteWidgetSnapshot?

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

struct NoteWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoteWidgetEntry {
        .sample
    }

    func snapshot(for configuration: NoteWidgetConfigurationIntent, in context: Context) async -> NoteWidgetEntry {
        if context.isPreview, configuration.note == nil { return .sample }
        return entry(for: configuration)
    }

    /// One entry: the app redraws the widget whenever the note's copy changes.
    func timeline(for configuration: NoteWidgetConfigurationIntent, in context: Context) async -> Timeline<NoteWidgetEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }

    private func entry(for configuration: NoteWidgetConfigurationIntent) -> NoteWidgetEntry {
        guard let note = configuration.note else { return NoteWidgetEntry(date: .now, note: nil, snapshot: nil) }
        let snapshot = NoteWidgetStore().readSnapshot(profileId: note.profileId, noteId: note.noteId)
        return NoteWidgetEntry(date: .now, note: note, snapshot: snapshot)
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
            rectangular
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

    // MARK: Lock Screen

    private var inline: some View {
        Label(entry.note == nil && entry.snapshot == nil ? String(localized: "Choose a Note", comment: "Widget without a note picked") : title,
              systemImage: symbol)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if entry.note == nil, entry.snapshot == nil {
                Text("Choose a Note", comment: "Widget without a note picked")
                    .font(.headline)
            } else {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .widgetAccentable()
                if let message {
                    Text(message).font(.caption).lineLimit(2)
                } else {
                    ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { _, line in
                        lineView(line, compact: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Home Screen

    private var maxLines: Int {
        switch family {
        case .systemSmall: return 5
        case .systemMedium: return 5
        default: return 15
        }
    }

    private var lines: [NoteWidgetLine] {
        guard let snapshot = entry.snapshot, snapshot.state == .content else { return [] }
        return snapshot.lines
    }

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

    private var homeScreen: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 4 : 5) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                Text(entry.note == nil && entry.snapshot == nil ? String(localized: "Choose a Note", comment: "Widget without a note picked") : title)
                    .font(.headline)
                    .lineLimit(1)
            }
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(family == .systemSmall ? 4 : 3)
            } else {
                let shown = Array(lines.prefix(maxLines))
                ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                    lineView(line, compact: false)
                }
                if lines.count > shown.count {
                    Text("+\(lines.count - shown.count)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if family != .systemSmall, let snapshot = entry.snapshot, entry.note != nil {
                Text("Updated \(Text(snapshot.updatedAt, style: .time))", comment: "Widget footer: when the note's copy was written")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func lineView(_ line: NoteWidgetLine, compact: Bool) -> some View {
        let font: Font = compact ? .caption : (family == .systemSmall ? .caption : .subheadline)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            switch line.kind {
            case .todo:
                Image(systemName: line.isChecked == true ? "checkmark.square.fill" : "square")
                    .foregroundStyle(line.isChecked == true ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            case .bullet:
                Text(line.marker ?? "•")
                    .foregroundStyle(.secondary)
            case .heading, .paragraph:
                EmptyView()
            }
            Text(line.text)
                .fontWeight(line.kind == .heading ? .semibold : .regular)
                .strikethrough(line.isChecked == true)
                .foregroundStyle(line.isChecked == true ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
        }
        .font(font)
        .padding(.leading, CGFloat(min(line.level, 4)) * 10)
    }
}
