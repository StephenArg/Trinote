import SwiftUI

extension CalendarEvent {
    /// The note's `#color`; events without one stay neutral.
    var tint: Color { TriliumNoteColorMapper.swiftUIColor(for: colorLabel) ?? Color(.systemGray) }
}

extension EventCalendarModel.ViewMode {
    var title: String {
        switch self {
        case .day: String(localized: "Day", comment: "Calendar view")
        case .week: String(localized: "Week", comment: "Calendar view")
        case .month: String(localized: "Month", comment: "Calendar view")
        case .year: String(localized: "Year", comment: "Calendar view")
        case .list: String(localized: "List", comment: "Calendar view")
        }
    }

    var systemImage: String {
        switch self {
        case .day: "calendar.day.timeline.left"
        case .week: "calendar"
        case .month: "square.grid.3x3"
        case .year: "square.grid.4x3.fill"
        case .list: "list.bullet"
        }
    }
}

/// Dates and times of the calendar in the device's language.
enum CalendarText {
    static func day(_ day: Int, _ template: String) -> String { TaskDateText.format(day * ReminderIdentity.minutesPerDay, template) }
    static func number(_ day: Int) -> String { String(ReminderIdentity.civilDate(day).2) }
    static func time(_ minutes: Int) -> String { TaskDateText.format(minutes, "jjmm") }

    static func title(mode: EventCalendarModel.ViewMode, focusDay: Int, days: [Int]) -> String {
        switch mode {
        case .day: return day(focusDay, "EEEdMMMy")
        case .month, .list: return day(focusDay, "MMMMy")
        case .year: return day(focusDay, "y")
        case .week:
            let formatter = DateIntervalFormatter()
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateTemplate = "dMMMy"
            func date(_ day: Int?) -> Date { Date(timeIntervalSince1970: TimeInterval(day ?? focusDay) * 86_400) }
            return formatter.string(from: date(days.first), to: date(days.last))
        }
    }

    /// When an occurrence happens on `day`: a part that lies on another day is left out.
    static func times(_ occurrence: CalendarOccurrence, on day: Int) -> String {
        guard !occurrence.event.isAllDay else { return String(localized: "All day", comment: "A calendar event without times") }
        let midnight = day * ReminderIdentity.minutesPerDay
        let startsHere = occurrence.start >= midnight
        let endsHere = occurrence.end <= midnight + ReminderIdentity.minutesPerDay
        switch (startsHere, endsHere) {
        case (true, true): return occurrence.event.end == nil ? time(occurrence.start) : "\(time(occurrence.start)) – \(time(occurrence.end))"
        case (true, false): return "\(time(occurrence.start)) –"
        case (false, true): return "– \(time(occurrence.end))"
        case (false, false): return String(localized: "All day", comment: "A calendar event without times")
        }
    }

    /// Weekday names for a row of days, the shortest there are.
    static func weekday(_ day: Int) -> String {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        return symbols[(CalendarGrid.weekday(day) + 1) % 7]
    }

    static func longWeekday(_ day: Int) -> String {
        let symbols = Calendar.current.shortStandaloneWeekdaySymbols
        return symbols[(CalendarGrid.weekday(day) + 1) % 7]
    }
}

/// An event as a bar over the days it takes: filled for whole days, a dot and its title for a time of day.
struct CalendarBarView: View {
    let bar: CalendarGrid.Bar

    static let height: CGFloat = 17

    private var event: CalendarEvent { bar.occurrence.event }
    private var isFilled: Bool { event.isAllDay || bar.occurrence.lastDay > bar.occurrence.firstDay }

    var body: some View {
        HStack(spacing: 3) {
            if isFilled {
                if !bar.startsEarlier { RoundedRectangle(cornerRadius: 1).fill(event.tint).frame(width: 2.5) }
            } else {
                Circle().fill(event.tint).frame(width: 5, height: 5)
            }
            Text(verbatim: CalendarTitleTemplate.title(of: bar.occurrence))
                .font(.system(size: 11))
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, isFilled ? 2 : 1)
        .padding(.vertical, isFilled ? 2 : 0)
        .frame(height: Self.height - 1)
        .background {
            if isFilled {
                UnevenRoundedRectangle(
                    topLeadingRadius: bar.startsEarlier ? 0 : 4, bottomLeadingRadius: bar.startsEarlier ? 0 : 4,
                    bottomTrailingRadius: bar.endsLater ? 0 : 4, topTrailingRadius: bar.endsLater ? 0 : 4
                )
                .fill(event.tint.opacity(0.22))
            }
        }
        .clipped()
        .opacity(event.isArchived ? 0.55 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CalendarTitleTemplate.title(of: bar.occurrence))
        .accessibilityAddTraits(.isButton)
    }
}

/// An event in the list of a day.
struct CalendarAgendaRow: View {
    let occurrence: CalendarOccurrence
    let day: Int
    let onSelect: (CalendarOccurrence) -> Void

    private var event: CalendarEvent { occurrence.event }

    var body: some View {
        Button { onSelect(occurrence) } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(event.tint).frame(width: 4)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if let icon = event.iconClass {
                            NoteIconView(iconClass: icon, fallbackNoteType: .text, size: .compact, foregroundStyle: .secondary)
                        }
                        Text(verbatim: CalendarTitleTemplate.title(of: occurrence)).font(.body)
                    }
                    HStack(spacing: 5) {
                        Text(verbatim: CalendarText.times(occurrence, on: day))
                        if event.isRecurring { Image(systemName: "repeat").imageScale(.small).accessibilityLabel(String(localized: "Repeats", comment: "Task repeat rule")) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(Array(event.attributes.enumerated()), id: \.offset) { _, attribute in
                        Text(verbatim: "\(attribute.name): \(attribute.value)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(event.isArchived ? 0.55 : 1)
    }
}

/// The events of one day, one under the other.
struct CalendarDayAgenda: View {
    let day: Int
    let occurrences: [CalendarOccurrence]
    let onSelect: (CalendarOccurrence) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: CalendarText.day(day, "EEEEdMMMM"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .accessibilityAddTraits(.isHeader)
                if occurrences.isEmpty {
                    Text(String(localized: "No Events", comment: "A calendar day without events"))
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 8)
                }
                ForEach(occurrences) { CalendarAgendaRow(occurrence: $0, day: day, onSelect: onSelect) }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
