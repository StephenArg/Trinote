import SwiftUI

/// Twelve small months, with a dot under each day that has events. A month opens on a tap.
struct EventCalendarYearView: View {
    let model: EventCalendarModel

    var body: some View {
        let year = ReminderIdentity.civilDate(model.focusDay).0
        let colors = dayColors
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(1...12, id: \.self) { month in
                    let first = ReminderIdentity.dayNumber(year: year, month: month, day: 1)
                    Button { model.go(to: monthTarget(first), mode: .month) } label: { small(first, colors: colors) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(CalendarText.day(first, "MMMMy"))
                }
            }
            .padding()
        }
    }

    private func monthTarget(_ first: Int) -> Int {
        CalendarGrid.monthStart(model.today) == first ? model.today : first
    }

    /// The first event's colour for each day that has one.
    private var dayColors: [Int: Color] {
        var colors: [Int: Color] = [:]
        let days = model.visibleDays
        for occurrence in model.occurrences {
            for day in max(occurrence.firstDay, days.lowerBound)...max(occurrence.firstDay, days.lowerBound, min(occurrence.lastDay, days.upperBound - 1)) where colors[day] == nil {
                colors[day] = occurrence.event.tint
            }
        }
        return colors
    }

    private func small(_ first: Int, colors: [Int: Color]) -> some View {
        let next = CalendarGrid.addMonths(first, 1)
        let weeks = CalendarGrid.monthWeeks(first, firstWeekday: model.firstWeekday)
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: CalendarText.day(first, "LLLL"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CalendarGrid.monthStart(model.today) == first ? Color.accentColor : .primary)
            VStack(spacing: 2) {
                ForEach(weeks, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(CalendarGrid.weekDays(week, hidesWeekends: model.settings.hidesWeekends), id: \.self) { day in
                            let isShown = day >= first && day < next
                            VStack(spacing: 1) {
                                Text(verbatim: isShown ? CalendarText.number(day) : " ")
                                    .font(.system(size: 10, weight: day == model.today ? .bold : .regular))
                                    .foregroundStyle(day == model.today ? Color.accentColor : .primary)
                                Circle()
                                    .fill(isShown ? colors[day] ?? .clear : .clear)
                                    .frame(width: 4, height: 4)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
    }
}

/// The days of a month that have events, one under the other.
struct EventCalendarListView: View {
    let model: EventCalendarModel
    let onSelect: (CalendarOccurrence) -> Void

    var body: some View {
        let days = model.visibleDays.filter { !model.settings.hidesWeekends || !CalendarGrid.isWeekend($0) }
            .map { (day: $0, occurrences: model.occurrences(on: $0)) }.filter { !$0.occurrences.isEmpty }
        if days.isEmpty {
            ContentUnavailableView(String(localized: "No Events", comment: "A calendar day without events"), systemImage: "calendar")
        } else {
            ScrollViewReader { scroll in
                List {
                    ForEach(days, id: \.day) { day, occurrences in
                        Section {
                            ForEach(occurrences) { CalendarAgendaRow(occurrence: $0, day: day, onSelect: onSelect) }
                        } header: {
                            Text(verbatim: CalendarText.day(day, "EEEEdMMMM"))
                                .foregroundStyle(day == model.today ? Color.accentColor : .secondary)
                        }
                        .id(day)
                    }
                }
                .listStyle(.plain)
                .onAppear {
                    if let day = days.first(where: { $0.day >= model.focusDay })?.day, day != days[0].day { scroll.scrollTo(day, anchor: .top) }
                }
            }
        }
    }
}
