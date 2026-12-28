import SwiftUI

/// The Repeat rows of a form: a simple rule (`ReminderRepeat`) as Trilium's calendar writes it. For reminders, tasks and
/// calendar events.
struct RepeatRuleSection: View {
    @Binding var rule: ReminderRepeat?
    /// What the form opened with, taken back when its frequency is picked again.
    var initialRule: ReminderRepeat?
    /// The first date in local minutes, and the zone the form's dates are in.
    let start: Int
    let zone: TimeZone

    var body: some View {
        Section {
            Picker(String(localized: "Repeat", comment: "Reminder form: how the reminder repeats"), selection: frequencyBinding) {
                Text(String(localized: "Never", comment: "Reminder form: doesn't repeat / repeat never ends"))
                    .tag(ReminderRepeat.Frequency?.none)
                ForEach(ReminderRepeat.Frequency.allCases, id: \.self) { frequency in
                    Text(Self.title(of: frequency)).tag(Optional(frequency))
                }
            }
            if let rule {
                Stepper(value: intervalBinding, in: 1...ReminderRepeat.maxInterval) {
                    LabeledContent(
                        String(localized: "Every", comment: "Reminder form: repeat interval, followed by e.g. 2 weeks"),
                        value: Self.intervalText(rule)
                    )
                }
                if rule.frequency == .weekly {
                    WeekdayChips(selected: Set(effectiveWeekdays(rule))) { toggle($0) }
                }
                Picker(String(localized: "End Repeat", comment: "Reminder form: when a repeating reminder stops"), selection: repeatEndBinding) {
                    Text(String(localized: "Never", comment: "Reminder form: doesn't repeat / repeat never ends")).tag(RepeatEnd.never)
                    Text(String(localized: "On Date", comment: "Reminder form: the repeat ends on a date")).tag(RepeatEnd.onDate)
                    Text(String(localized: "After a Number of Times", comment: "Reminder form: the repeat ends after a count")).tag(RepeatEnd.afterCount)
                }
                switch rule.end {
                case .never:
                    EmptyView()
                case .until:
                    HStack {
                        Spacer()
                        DatePicker(
                            String(localized: "End Repeat", comment: "Reminder form: when a repeating reminder stops"),
                            selection: untilBinding,
                            in: ReminderWallClock.date(minutes: start, in: zone)...,
                            displayedComponents: [.date]
                        )
                        .labelsHidden()
                    }
                case .count(let count):
                    Stepper(value: countBinding, in: 1...ReminderRepeat.maxCount) {
                        LabeledContent(
                            String(localized: "Number of Times", comment: "Reminder form: how many times a repeating reminder comes"),
                            value: count.formatted()
                        )
                    }
                }
            }
        } footer: {
            if let rule {
                if rule.frequency == .weekly, rule.weekdays.isEmpty {
                    Text(String(localized: "Repeats on the weekday of the start.", comment: "Reminder form: a weekly repeat without chosen days"))
                } else if rule.frequency == .monthly || rule.frequency == .yearly, dayOfMonth(start) > 28 {
                    Text(String(localized: "Months without this day are skipped.", comment: "Reminder form: a monthly or yearly repeat on the 29th, 30th or 31st"))
                }
            }
        }
    }

    static func title(of frequency: ReminderRepeat.Frequency) -> String {
        switch frequency {
        case .daily: return String(localized: "Daily", comment: "Reminder form: repeat frequency")
        case .weekly: return String(localized: "Weekly", comment: "Reminder form: repeat frequency")
        case .monthly: return String(localized: "Monthly", comment: "Reminder form: repeat frequency")
        case .yearly: return String(localized: "Yearly", comment: "Reminder form: repeat frequency")
        }
    }

    /// "Weekly", or "Every 2 weeks".
    static func summary(_ rule: ReminderRepeat) -> String {
        rule.interval == 1
            ? title(of: rule.frequency)
            : String(localized: "Every \(intervalText(rule))", comment: "How often a reminder, task or event repeats; %@ is e.g. 2 weeks")
    }

    /// "2 weeks", "1 day", in this device's language.
    static func intervalText(_ rule: ReminderRepeat) -> String {
        var components = DateComponents()
        switch rule.frequency {
        case .daily: components.day = rule.interval
        case .weekly: components.weekOfMonth = rule.interval
        case .monthly: components.month = rule.interval
        case .yearly: components.year = rule.interval
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .weekOfMonth, .month, .year]
        return formatter.string(from: components) ?? "\(rule.interval)"
    }

    private enum RepeatEnd: Hashable { case never, onDate, afterCount }

    private var frequencyBinding: Binding<ReminderRepeat.Frequency?> {
        Binding(
            get: { rule?.frequency },
            set: { frequency in
                guard let frequency else {
                    rule = nil
                    return
                }
                if var changed = rule {
                    changed.frequency = frequency
                    if frequency != .weekly { changed.weekdays = [] }
                    rule = changed
                } else if let initialRule, initialRule.frequency == frequency {
                    rule = initialRule
                } else {
                    rule = ReminderRepeat(frequency: frequency)
                }
            }
        )
    }

    private var intervalBinding: Binding<Int> {
        Binding(get: { rule?.interval ?? 1 }, set: { rule?.interval = $0 })
    }

    private var repeatEndBinding: Binding<RepeatEnd> {
        Binding(
            get: {
                switch rule?.end {
                case .until?: return .onDate
                case .count?: return .afterCount
                default: return .never
                }
            },
            set: { kind in
                switch kind {
                case .never:
                    rule?.end = .never
                case .onDate:
                    if case .until? = rule?.end { return }
                    rule?.end = .until(ReminderRepeat.untilText(endOfDay: ReminderWallClock.day(start) + 30))
                case .afterCount:
                    if case .count? = rule?.end { return }
                    rule?.end = .count(10)
                }
            }
        )
    }

    private var untilBinding: Binding<Date> {
        Binding(
            get: {
                guard case .until(let text)? = rule?.end, let day = ReminderRepeat.untilDay(text) else {
                    return ReminderWallClock.date(minutes: start, in: zone)
                }
                return ReminderWallClock.date(minutes: day * ReminderIdentity.minutesPerDay, in: zone)
            },
            set: { date in
                let day = ReminderWallClock.day(ReminderWallClock.minutes(of: date, in: zone))
                rule?.end = .until(ReminderRepeat.untilText(endOfDay: day))
            }
        )
    }

    private var countBinding: Binding<Int> {
        Binding(
            get: {
                if case .count(let count)? = rule?.end { return count }
                return 1
            },
            set: { rule?.end = .count($0) }
        )
    }

    private var startWeekday: ReminderRepeat.Weekday {
        ReminderRepeat.Weekday(calendarWeekday: ReminderWallClock.calendarWeekday(day: ReminderWallClock.day(start))) ?? .monday
    }

    /// The days a weekly rule comes on: its own, or the start's when it names none.
    private func effectiveWeekdays(_ rule: ReminderRepeat) -> [ReminderRepeat.Weekday] {
        rule.weekdays.isEmpty ? [startWeekday] : rule.weekdays
    }

    private func toggle(_ weekday: ReminderRepeat.Weekday) {
        guard let current = rule else { return }
        var days = effectiveWeekdays(current)
        if let index = days.firstIndex(of: weekday) {
            // At least one day stays.
            guard days.count > 1 else { return }
            days.remove(at: index)
        } else {
            days.append(weekday)
        }
        let ordered = ReminderRepeat.Weekday.allCases.filter(days.contains)
        rule?.weekdays = ordered == [startWeekday] ? [] : ordered
    }

    private func dayOfMonth(_ minutes: Int) -> Int {
        Int(ReminderIdentity.formatLocalDate(ReminderWallClock.day(minutes)).suffix(2)) ?? 1
    }
}

/// The days of a weekly repeat, in this device's week order.
private struct WeekdayChips: View {
    let selected: Set<ReminderRepeat.Weekday>
    let toggle: (ReminderRepeat.Weekday) -> Void

    var body: some View {
        let calendar = Calendar.current
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        HStack(spacing: 6) {
            ForEach(order, id: \.self) { number in
                if let weekday = ReminderRepeat.Weekday(calendarWeekday: number) {
                    let isOn = selected.contains(weekday)
                    Button {
                        toggle(weekday)
                    } label: {
                        Text(calendar.veryShortStandaloneWeekdaySymbols[number - 1])
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(Circle().fill(isOn ? Color.accentColor : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(calendar.standaloneWeekdaySymbols[number - 1])
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 2)
    }
}
