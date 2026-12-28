import SwiftUI

/// The dates of an event as rows of a form: all day or not, the start, and an end if it has one. Set the form's time zone
/// to `zone`.
struct EventDateRows: View {
    @Binding var dates: ReminderForm.DateFields
    var startTitle = String(localized: "Starts", comment: "Reminder form: the start of the event")
    var canHaveEnd = true
    /// The time a whole day gets when it stops being one, in minutes.
    let timeOfDay: Int
    let zone: TimeZone

    var body: some View {
        Toggle(String(localized: "All Day", comment: "Reminder form: a reminder without a time"), isOn: allDayBinding)
        DatePicker(startTitle, selection: startBinding, displayedComponents: dates.isAllDay ? [.date] : [.date, .hourAndMinute])
        if canHaveEnd {
            Toggle(String(localized: "Ends", comment: "Reminder form: whether the event has an end"), isOn: hasEndBinding)
        }
        if dates.hasEnd {
            HStack {
                Spacer()
                DatePicker(
                    String(localized: "Ends", comment: "Reminder form: whether the event has an end"),
                    selection: endBinding,
                    in: ReminderWallClock.date(minutes: dates.start, in: zone)...,
                    displayedComponents: dates.isAllDay ? [.date] : [.date, .hourAndMinute]
                )
                .labelsHidden()
            }
        }
    }

    private var allDayBinding: Binding<Bool> {
        Binding(
            get: { dates.isAllDay },
            set: { allDay in
                guard allDay != dates.isAllDay else { return }
                let startDay = ReminderWallClock.day(dates.start)
                let endDay = max(ReminderWallClock.day(dates.end), startDay)
                if allDay {
                    dates.start = startDay * ReminderIdentity.minutesPerDay
                    dates.end = endDay * ReminderIdentity.minutesPerDay
                } else {
                    dates.start = startDay * ReminderIdentity.minutesPerDay + timeOfDay
                    dates.end = endDay > startDay ? endDay * ReminderIdentity.minutesPerDay + timeOfDay : dates.start + 60
                }
                dates.isAllDay = allDay
            }
        )
    }

    private var startBinding: Binding<Date> {
        Binding(
            get: { ReminderWallClock.date(minutes: dates.start, in: zone) },
            set: { date in
                var minutes = ReminderWallClock.minutes(of: date, in: zone)
                if dates.isAllDay { minutes = ReminderWallClock.day(minutes) * ReminderIdentity.minutesPerDay }
                // The end moves with the start, as in Calendar.
                dates.end += minutes - dates.start
                dates.start = minutes
            }
        )
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { ReminderWallClock.date(minutes: dates.end, in: zone) },
            set: { date in
                var minutes = ReminderWallClock.minutes(of: date, in: zone)
                if dates.isAllDay { minutes = ReminderWallClock.day(minutes) * ReminderIdentity.minutesPerDay }
                dates.end = max(minutes, dates.start)
            }
        )
    }

    private var hasEndBinding: Binding<Bool> {
        Binding(
            get: { dates.hasEnd },
            set: { hasEnd in
                if hasEnd, dates.end <= dates.start {
                    // A whole day ends the next day, so its end can have a notification.
                    dates.end = dates.start + (dates.isAllDay ? ReminderIdentity.minutesPerDay : 60)
                }
                dates.hasEnd = hasEnd
            }
        )
    }
}
