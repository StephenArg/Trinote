import SwiftUI

/// A month with its events as bars. On a phone the selected day's events are listed below (beside, when turned), since
/// little more than their start fits a day.
struct EventCalendarMonthView: View {
    let model: EventCalendarModel
    let onSelect: (CalendarOccurrence) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    /// The event under the finger, the day it was taken from, and where it is now.
    @State private var drag: (bar: CalendarGrid.Bar, from: Int, day: Int, point: CGPoint)?

    private static let weekNumberWidth: CGFloat = 24
    private static let dayNumberHeight: CGFloat = 24
    /// Rows with room for fewer titles than this show their events as stripes; the list of the day has the titles.
    private static let fewestTitles = 3
    private static let stripeHeight: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width > proxy.size.height * 1.15
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let agendaWidth = min(320, proxy.size.width * 0.42)
            let gridHeight = isWide ? proxy.size.height : proxy.size.height * (horizontalSizeClass == .regular ? 0.72 : 0.6)
            layout {
                grid(width: isWide ? proxy.size.width - agendaWidth : proxy.size.width, height: gridHeight)
                Divider()
                CalendarDayAgenda(day: model.focusDay, occurrences: model.occurrences(on: model.focusDay), onSelect: onSelect)
                    .frame(maxWidth: isWide ? agendaWidth : .infinity, maxHeight: .infinity)
            }
        }
    }

    private func grid(width: CGFloat, height: CGFloat) -> some View {
        let settings = model.settings
        let weeks = CalendarGrid.monthWeeks(model.focusDay, firstWeekday: model.firstWeekday)
        let columns = CalendarGrid.weekDays(weeks[0], hidesWeekends: settings.hidesWeekends)
        let gutter = settings.showsWeekNumbers ? Self.weekNumberWidth : 0
        let columnWidth = max(1, (width - gutter) / CGFloat(columns.count))
        let headerHeight: CGFloat = 20
        let rowHeight = max(Self.dayNumberHeight + 2 * Self.stripeHeight, (height - headerHeight) / CGFloat(weeks.count))
        return ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(columns, id: \.self) { day in
                        Text(verbatim: columnWidth < 60 ? CalendarText.weekday(day) : CalendarText.longWeekday(day))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: columnWidth, height: headerHeight)
                    }
                }
                .padding(.leading, gutter)
                .accessibilityHidden(true)
                VStack(spacing: 0) {
                    ForEach(weeks, id: \.self) { week in
                        weekRow(week, gutter: gutter, columnWidth: columnWidth, height: rowHeight)
                    }
                }
                .overlay(alignment: .topLeading) { if let drag { dragged(drag.bar, at: drag.point, width: width, columnWidth: columnWidth) } }
                .contentShape(Rectangle())
                .gesture(LongPressDrag(isEnabled: model.canEdit && Self.hasTitles(rowHeight)) { phase, point in
                    follow(phase, at: point, weeks: weeks, width: width, gutter: gutter, columnWidth: columnWidth, rowHeight: rowHeight)
                })
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: height)
    }

    private func weekRow(_ week: Int, gutter: CGFloat, columnWidth: CGFloat, height: CGFloat) -> some View {
        let days = CalendarGrid.weekDays(week, hidesWeekends: model.settings.hidesWeekends)
        let bars = CalendarGrid.bars(model.occurrences, days: days)
        let hasTitles = Self.hasTitles(height)
        let laneHeight = hasTitles ? CalendarBarView.height : Self.stripeHeight
        let lanes = max(1, Int((height - Self.dayNumberHeight) / laneHeight))
        let laneCount = (bars.map(\.lane).max() ?? -1) + 1
        // Of titles, the last line says how many more there are. Of stripes, the row shows as many as it holds.
        let shownLanes = hasTitles && laneCount > lanes ? lanes - 1 : lanes
        let month = ReminderIdentity.civilDate(model.focusDay).1
        return ZStack(alignment: .topLeading) {
            if gutter > 0 {
                Text(verbatim: "\(CalendarGrid.weekNumber(ofWeekStarting: week, calendar: .current))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: gutter, height: Self.dayNumberHeight)
            }
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    dayCell(day, isInMonth: ReminderIdentity.civilDate(day).1 == month)
                        .frame(width: columnWidth, height: height)
                }
            }
            .padding(.leading, gutter)
            ForEach(bars.filter { $0.lane < shownLanes }) { bar in
                Group {
                    if hasTitles {
                        CalendarBarView(bar: bar)
                            .opacity(bar.id == drag?.bar.id ? 0.35 : 1)
                            .onTapGesture { tap(bar, days: days) }
                    } else {
                        stripe(bar)
                    }
                }
                .frame(width: max(1, columnWidth * CGFloat(bar.columns.count) - 2))
                .padding(.leading, gutter + columnWidth * CGFloat(bar.columns.lowerBound) + 1)
                .padding(.top, Self.dayNumberHeight + CGFloat(bar.lane) * laneHeight)
            }
            ForEach(Array(days.enumerated()), id: \.element) { column, day in
                let hidden = bars.filter { $0.lane >= shownLanes && $0.columns.contains(column) }.count
                if hidden > 0, hasTitles {
                    Text(verbatim: "+\(hidden)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: columnWidth, height: CalendarBarView.height)
                        .padding(.leading, gutter + columnWidth * CGFloat(column))
                        .padding(.top, Self.dayNumberHeight + CGFloat(shownLanes) * CalendarBarView.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: height, alignment: .top)
        .overlay(alignment: .top) { Divider() }
    }

    private static func hasTitles(_ rowHeight: CGFloat) -> Bool {
        Int((rowHeight - dayNumberHeight) / CalendarBarView.height) >= fewestTitles
    }

    // MARK: - Dragging to another day

    private func follow(
        _ phase: LongPressDrag.Phase, at point: CGPoint, weeks: [Int], width: CGFloat, gutter: CGFloat, columnWidth: CGFloat, rowHeight: CGFloat
    ) {
        let row = min(weeks.count - 1, max(0, Int(point.y / rowHeight)))
        let days = CalendarGrid.weekDays(weeks[row], hidesWeekends: model.settings.hidesWeekends)
        let across = (layoutDirection == .leftToRight ? point.x : width - point.x) - gutter
        let column = min(days.count - 1, max(0, Int(across / columnWidth)))
        switch phase {
        case .began:
            let lane = Int((point.y - CGFloat(row) * rowHeight - Self.dayNumberHeight) / CalendarBarView.height)
            guard let bar = CalendarGrid.bars(model.occurrences, days: days).first(where: { $0.lane == lane && $0.columns.contains(column) }) else { return }
            drag = (bar, days[column], days[column], point)
            model.isDragging = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .moved:
            guard let old = drag else { return }
            if old.day != days[column] { UISelectionFeedbackGenerator().selectionChanged() }
            drag = (old.bar, old.from, days[column], point)
        case .ended:
            if let drag, drag.day != drag.from {
                let occurrence = drag.bar.occurrence
                let start = occurrence.start + (drag.day - drag.from) * ReminderIdentity.minutesPerDay
                Task { await model.move(occurrence, to: start) }
            }
            letGo()
        case .cancelled: letGo()
        }
    }

    private func letGo() {
        drag = nil
        // The page's own swipe ends right after.
        Task { model.isDragging = false }
    }

    private func dragged(_ bar: CalendarGrid.Bar, at point: CGPoint, width: CGFloat, columnWidth: CGFloat) -> some View {
        let across = layoutDirection == .leftToRight ? point.x : width - point.x
        return CalendarBarView(bar: bar)
            .frame(width: columnWidth)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            .padding(.leading, max(0, across - columnWidth / 2))
            .padding(.top, max(0, point.y - CalendarBarView.height * 1.5))
            .allowsHitTesting(false)
    }

    private func stripe(_ bar: CalendarGrid.Bar) -> some View {
        Capsule()
            .fill(bar.occurrence.event.tint)
            .frame(height: Self.stripeHeight - 2)
            .padding(.leading, bar.startsEarlier ? 0 : 4)
            .padding(.trailing, bar.endsLater ? 0 : 4)
            .opacity(bar.occurrence.event.isArchived ? 0.4 : 0.85)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// With room for its title an event opens; on a phone the tap selects the day, whose events are listed below.
    private func tap(_ bar: CalendarGrid.Bar, days: [Int]) {
        if horizontalSizeClass == .regular { onSelect(bar.occurrence) } else { model.go(to: days[bar.columns.lowerBound]) }
    }

    private func dayCell(_ day: Int, isInMonth: Bool) -> some View {
        let isToday = day == model.today, isSelected = day == (drag?.day ?? model.focusDay)
        let count = model.occurrences(on: day).count
        return Button { model.go(to: day) } label: {
            VStack(spacing: 0) {
                Text(verbatim: CalendarText.number(day))
                    .font(.footnote.weight(isToday ? .bold : .regular))
                    .foregroundStyle(isToday ? Color.accentColor : isInMonth ? .primary : Color(.tertiaryLabel))
                    .frame(width: 26, height: 20)
                    .padding(.top, 2)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isSelected ? Color(.tertiarySystemFill) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CalendarText.day(day, "EEEEdMMMM"))
        .accessibilityValue(count == 0 ? "" : String(localized: "\(count) events", comment: "VoiceOver: how many events a calendar day has"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
