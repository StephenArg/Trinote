import SwiftUI

/// The day and week views: whole days above, the hours below, events side by side where they overlap.
struct EventCalendarTimeGridView: View {
    let model: EventCalendarModel
    let onSelect: (CalendarOccurrence) -> Void
    let onAdd: (ReminderForm.DateFields) -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @State private var drag: Drag?

    /// What is under the finger: an event on its way to another time, or the hours of a new one.
    private enum Drag {
        case event(CalendarOccurrence, start: Int, grabbedAt: Int)
        case new(from: Int, to: Int)
    }

    private static let gutter: CGFloat = 50
    private static let longestBand = 4

    /// Tall enough for a slot to hold a line of text, short enough for a few hours to fit.
    static func hourHeight(slotMinutes: Int) -> CGFloat { min(180, max(44, 60 / CGFloat(max(1, slotMinutes)) * 13)) }

    var body: some View {
        let days = model.gridDays
        let timed = model.occurrences.filter { !$0.event.isAllDay }
        let bars = CalendarGrid.bars(model.occurrences.filter(\.event.isAllDay), days: days)
        let hourHeight = Self.hourHeight(slotMinutes: model.settings.slotMinutes)
        GeometryReader { proxy in
            let columnWidth = max(1, (proxy.size.width - Self.gutter) / CGFloat(max(1, days.count)))
            VStack(spacing: 0) {
                if days.count > 1 { header(days, columnWidth: columnWidth) }
                if !bars.isEmpty { band(bars, columnWidth: columnWidth) }
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        ZStack(alignment: .topLeading) {
                            hours(hourHeight: hourHeight)
                            lines(columns: days.count, columnWidth: columnWidth, hourHeight: hourHeight)
                                .contentShape(Rectangle())
                                .gesture(SpatialTapGesture().onEnded { tap in
                                    guard let minute = minute(at: tap.location, days: days, columnWidth: columnWidth, hourHeight: hourHeight) else { return }
                                    add(from: snap(minute), to: snap(minute) + model.settings.slotMinutes)
                                }, isEnabled: canAdd)
                            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                                column(CalendarGrid.blocks(timed, day: day), width: columnWidth, hourHeight: hourHeight)
                                    .padding(.leading, Self.gutter + columnWidth * CGFloat(index))
                                dragged(day: day, width: columnWidth, hourHeight: hourHeight)
                                    .padding(.leading, Self.gutter + columnWidth * CGFloat(index))
                            }
                            if let today = days.firstIndex(of: model.today) {
                                nowLine(columnWidth: columnWidth, hourHeight: hourHeight)
                                    .padding(.leading, Self.gutter + columnWidth * CGFloat(today))
                            }
                        }
                        .frame(height: hourHeight * 24, alignment: .top)
                        .contentShape(Rectangle())
                        .gesture(LongPressDrag(isEnabled: canAdd) { phase, point in
                            follow(phase, at: minute(at: point, days: days, columnWidth: columnWidth, hourHeight: hourHeight), hit: {
                                hit(point, timed: timed, days: days, columnWidth: columnWidth, hourHeight: hourHeight)
                            })
                        })
                        .padding(.vertical, 8)
                    }
                    .onAppear { scroll.scrollTo(firstHour(timed, days: days), anchor: .top) }
                }
            }
        }
    }

    /// An hour before now, or before the first event; mornings otherwise.
    private func firstHour(_ timed: [CalendarOccurrence], days: [Int]) -> Int {
        if days.contains(model.today) { return max(0, Calendar.current.component(.hour, from: Date()) - 1) }
        let earliest = days.flatMap { CalendarGrid.blocks(timed, day: $0) }.map(\.start).min() ?? 8 * 60
        return max(0, min(8, earliest / 60 - 1))
    }

    private func header(_ days: [Int], columnWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Group {
                if model.settings.showsWeekNumbers {
                    let week = CalendarGrid.weekStart(days.first ?? model.focusDay, firstWeekday: model.firstWeekday)
                    Text(verbatim: "\(CalendarGrid.weekNumber(ofWeekStarting: week, calendar: .current))")
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(width: Self.gutter)
            ForEach(days, id: \.self) { day in
                let isToday = day == model.today
                Button { model.go(to: day, mode: .day) } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: CalendarText.longWeekday(day))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(verbatim: CalendarText.number(day))
                            .font(.subheadline.weight(isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? Color.accentColor : .primary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: columnWidth)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(CalendarText.day(day, "EEEEdMMMM"))
            }
        }
    }

    /// The whole days. More than a few lines of them scroll.
    private func band(_ bars: [CalendarGrid.Bar], columnWidth: CGFloat) -> some View {
        let lanes = (bars.map(\.lane).max() ?? 0) + 1
        return ScrollView {
            ZStack(alignment: .topLeading) {
                ForEach(bars) { bar in
                    CalendarBarView(bar: bar)
                        .frame(width: max(1, columnWidth * CGFloat(bar.columns.count) - 2))
                        .onTapGesture { onSelect(bar.occurrence) }
                        .padding(.leading, Self.gutter + columnWidth * CGFloat(bar.columns.lowerBound) + 1)
                        .padding(.top, CGFloat(bar.lane) * CalendarBarView.height)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: CGFloat(min(lanes, Self.longestBand)) * CalendarBarView.height + (lanes > Self.longestBand ? 8 : 0))
        .padding(.vertical, 3)
    }

    private func hours(hourHeight: CGFloat) -> some View {
        let interval = model.settings.labelMinutes
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in Color.clear.frame(width: 1, height: hourHeight).id(hour) }
            }
            ForEach(Array(stride(from: interval, to: ReminderIdentity.minutesPerDay, by: interval)), id: \.self) { minute in
                Text(verbatim: minute % 60 == 0 ? TaskDateText.format(minute, "j") : CalendarText.time(minute))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: Self.gutter - 6, height: 12, alignment: .trailing)
                    .padding(.top, max(0, CGFloat(minute) / 60 * hourHeight - 6))
            }
        }
        .accessibilityHidden(true)
    }

    private func lines(columns: Int, columnWidth: CGFloat, hourHeight: CGFloat) -> some View {
        let slot = model.settings.slotMinutes
        return Canvas { context, size in
            for minute in stride(from: 0, through: ReminderIdentity.minutesPerDay, by: slot) where minute % 60 != 0 {
                let y = CGFloat(minute) / 60 * hourHeight
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Color(.separator).opacity(0.35)), lineWidth: 0.5)
            }
            for hour in 0...24 {
                let y = CGFloat(hour) * hourHeight
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Color(.separator)), lineWidth: 0.5)
            }
            for column in 0..<columns {
                let x = CGFloat(column) * columnWidth
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(Color(.separator)), lineWidth: 0.5)
            }
        }
        .frame(width: columnWidth * CGFloat(columns), height: hourHeight * 24)
        .padding(.leading, Self.gutter)
        .accessibilityHidden(true)
    }

    // MARK: - Adding and dragging

    private var canAdd: Bool { !model.settings.isReadOnly }

    private func snap(_ minute: Int) -> Int { ReminderIdentity.floorDiv(minute, model.settings.slotMinutes) * model.settings.slotMinutes }

    private func add(from start: Int, to end: Int) {
        onAdd(ReminderForm.DateFields(isAllDay: false, start: start, hasEnd: true, end: end))
    }

    private func column(at x: CGFloat, days: [Int], columnWidth: CGFloat) -> (index: Int, x: CGFloat)? {
        let width = Self.gutter + columnWidth * CGFloat(days.count)
        let across = (layoutDirection == .leftToRight ? x : width - x) - Self.gutter
        guard across >= 0, !days.isEmpty else { return nil }
        let index = min(days.count - 1, Int(across / columnWidth))
        return (index, across - CGFloat(index) * columnWidth)
    }

    /// The local minute under a point; nil beside the days.
    private func minute(at point: CGPoint, days: [Int], columnWidth: CGFloat, hourHeight: CGFloat) -> Int? {
        guard let column = column(at: point.x, days: days, columnWidth: columnWidth) else { return nil }
        let minute = min(ReminderIdentity.minutesPerDay - 1, max(0, Int(point.y / hourHeight * 60)))
        return days[column.index] * ReminderIdentity.minutesPerDay + minute
    }

    private func hit(_ point: CGPoint, timed: [CalendarOccurrence], days: [Int], columnWidth: CGFloat, hourHeight: CGFloat) -> CalendarOccurrence? {
        guard let column = column(at: point.x, days: days, columnWidth: columnWidth) else { return nil }
        let minute = Int(point.y / hourHeight * 60)
        return CalendarGrid.blocks(timed, day: days[column.index]).first { block in
            let width = columnWidth / CGFloat(block.columnCount)
            return minute >= block.start && minute < max(block.end, block.start + CalendarGrid.shortestBlock)
                && column.x >= width * CGFloat(block.column) && column.x < width * CGFloat(block.column + 1)
        }?.occurrence
    }

    private func follow(_ phase: LongPressDrag.Phase, at minute: Int?, hit: () -> CalendarOccurrence?) {
        let slot = model.settings.slotMinutes
        switch phase {
        case .began:
            guard let minute else { return }
            if let occurrence = hit() {
                guard model.canEdit else { return }
                drag = .event(occurrence, start: occurrence.start, grabbedAt: minute)
            } else {
                drag = .new(from: snap(minute), to: snap(minute) + slot)
            }
            model.isDragging = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .moved:
            guard let minute else { return }
            switch drag {
            case .event(let occurrence, let start, let grabbedAt):
                // By whole slots from where it was, so that 9:20 stays twenty past.
                let moved = occurrence.start + Int((Double(minute - grabbedAt) / Double(slot)).rounded()) * slot
                guard moved != start else { return }
                drag = .event(occurrence, start: moved, grabbedAt: grabbedAt)
                UISelectionFeedbackGenerator().selectionChanged()
            case .new(let from, let to):
                let end = snap(minute) + slot
                if end > from, end != to { drag = .new(from: from, to: end) }
            case nil: break
            }
        case .ended:
            switch drag {
            case .event(let occurrence, let start, _):
                if start != occurrence.start { Task { await model.move(occurrence, to: start) } }
            case .new(let from, let to): add(from: from, to: to)
            case nil: break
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

    /// The event under the finger, or the hours of a new one, on `day`.
    @ViewBuilder
    private func dragged(day: Int, width: CGFloat, hourHeight: CGFloat) -> some View {
        switch drag {
        case .event(let occurrence, let start, _):
            if let block = CalendarGrid.blocks([CalendarOccurrence(event: occurrence.event, start: start)], day: day).first {
                let height = CGFloat(max(block.end - block.start, CalendarGrid.shortestBlock)) / 60 * hourHeight
                CalendarBlockView(block: block, height: height)
                    .frame(width: max(1, width - 3), height: max(1, height - 1))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .padding(.leading, 1)
                    .padding(.top, CGFloat(block.start) / 60 * hourHeight)
                    .allowsHitTesting(false)
            }
        case .new(let from, let to):
            let midnight = day * ReminderIdentity.minutesPerDay
            let start = max(0, from - midnight), end = min(ReminderIdentity.minutesPerDay, to - midnight)
            if end > start {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(.systemGray).opacity(0.3))
                    .overlay(alignment: .topLeading) {
                        Text(verbatim: "\(CalendarText.time(from)) – \(CalendarText.time(to))").font(.system(size: 10)).padding(2).lineLimit(1)
                    }
                    .frame(width: max(1, width - 3), height: CGFloat(end - start) / 60 * hourHeight)
                    .padding(.leading, 1)
                    .padding(.top, CGFloat(start) / 60 * hourHeight)
                    .allowsHitTesting(false)
            }
        case nil: EmptyView()
        }
    }

    private var draggedId: String? { if case .event(let occurrence, _, _) = drag { occurrence.id } else { nil } }

    private func column(_ blocks: [CalendarGrid.Block], width: CGFloat, hourHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(blocks) { block in
                let blockWidth = (width - 2) / CGFloat(block.columnCount)
                let height = CGFloat(max(block.end - block.start, CalendarGrid.shortestBlock)) / 60 * hourHeight
                CalendarBlockView(block: block, height: height)
                    .opacity(block.occurrence.id == draggedId ? 0.35 : 1)
                    .frame(width: max(1, blockWidth - 1), height: max(1, height - 1))
                    // Not a Button: a hold on one never reaches the grid's hold and drag, and scrolls instead.
                    .onTapGesture { onSelect(block.occurrence) }
                    .padding(.leading, 1 + blockWidth * CGFloat(block.column))
                    .padding(.top, CGFloat(block.start) / 60 * hourHeight)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    private func nowLine(columnWidth: CGFloat, hourHeight: CGFloat) -> some View {
        TimelineView(.everyMinute) { context in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            HStack(spacing: 0) {
                Circle().frame(width: 6, height: 6)
                Rectangle().frame(height: 1)
            }
            .foregroundStyle(.red)
            .frame(width: columnWidth, height: 6)
            .padding(.top, max(0, CGFloat(minute) / 60 * hourHeight - 3))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A timed event on the hours it takes.
struct CalendarBlockView: View {
    let block: CalendarGrid.Block
    let height: CGFloat

    private var event: CalendarEvent { block.occurrence.event }
    private var title: String { CalendarTitleTemplate.title(of: block.occurrence) }
    private var times: String { CalendarText.times(block.occurrence, on: block.occurrence.firstDay) }

    var body: some View {
        HStack(alignment: .top, spacing: 3) {
            Rectangle().fill(event.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(max(1, Int((height - 16) / 15)))
                if height > 44 {
                    Text(verbatim: times).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                if height > 70 {
                    ForEach(Array(event.attributes.enumerated()), id: \.offset) { _, attribute in
                        Text(verbatim: "\(attribute.name): \(attribute.value)").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.top, 1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Opaque below the tint, so that the lines of the hours don't run through the text.
        .background(event.tint.opacity(0.22))
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .opacity(event.isArchived ? 0.55 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(times)")
        .accessibilityAddTraits(.isButton)
    }
}
