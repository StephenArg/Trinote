import XCTest
@testable import Trinote

/// The `#reminder` shorthand the Attributes sheet's reminder form reads and writes (Trilium sync 42), checked against
/// the examples of Trilium's user guide and the rules of `shorthand.ts` and `recurrence_rules.ts`.
final class ReminderShorthandTests: XCTestCase {
    private func read(_ value: String, file: StaticString = #filePath, line: UInt = #line) throws -> ReminderShorthand {
        try XCTUnwrap(ReminderShorthand.read(value), "\(value) doesn't read", file: file, line: line)
    }

    private func fault(_ value: String) -> ReminderShorthand.Fault? {
        if case .failure(let fault) = ReminderShorthand.parse(value) { return fault }
        return nil
    }

    // MARK: - Reading

    func testGuideExamplesReadAndWriteBackAsWritten() throws {
        let examples = [
            "2027-03-16",
            "2027-03-16 09:00",
            "2027-03-16 14:30 | Call the dentist",
            "2027-03-16 14:30 notifyBeforeStart=30m | Dentist appointment",
            "2027-03-20 notifyBeforeStart=1d | Send the report",
            "2027-03-16 10:00 -> 11:30 notifyBeforeStart=10m notifyBeforeEnd=on",
            "2027-01-01 -> 2027-12-31 notifyBeforeStart=off notifyBeforeEnd=30d | Renew the subscription",
            "2027-03-18 20:00 notifyBeforeStart=1d | Concert tomorrow evening",
            "2027-01-04 08:45 RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR snooze=5m | Stand-up meeting",
            "1990-03-14 RRULE:FREQ=YEARLY notifyBeforeStart=7d | Buy a gift for John",
            "2027-06-30 notifyBeforeStart=30d askForReschedule | Renew the domain name",
            "2027-03-16 08:00 priority=high | Take the medication",
            "2026-12-09 22:30 -> 22:35 notifyBeforeEnd=2m snooze=1m | Standup",
        ]
        for value in examples {
            XCTAssertEqual(try read(value).value, value)
        }
    }

    func testReadsEveryPart() throws {
        let reminder = try read("2027-03-16 10:00 -> 2027-03-17 9:30 RRULE:FREQ=DAILY notifyBeforeStart=1h30m notifyBeforeEnd priority=LOW snooze=1d askForReschedule | Pay | twice ")
        XCTAssertEqual(reminder.startDate, "2027-03-16")
        XCTAssertEqual(reminder.startTime, "10:00")
        XCTAssertEqual(reminder.endDate, "2027-03-17")
        XCTAssertEqual(reminder.endTime, "9:30")
        XCTAssertEqual(reminder.recurrence, "RRULE:FREQ=DAILY")
        XCTAssertEqual(reminder.notifyBeforeStart, .lead(ReminderDuration(days: 0, minutes: 90)))
        XCTAssertEqual(reminder.notifyBeforeEnd, .atEdge)
        XCTAssertEqual(reminder.priority, .low)
        XCTAssertEqual(reminder.snooze, ReminderDuration(days: 1, minutes: 0))
        XCTAssertTrue(reminder.asksForReschedule)
        // Everything after the first bar, trimmed.
        XCTAssertEqual(reminder.description, "Pay | twice")
        XCTAssertTrue(reminder.hasEnd)
        XCTAssertTrue(reminder.hasEndAnchor)
    }

    func testJoinedStartAndAliasAndDefaults() throws {
        let joined = try read("2026-12-09T10:08 notifyInAdvance=15m")
        XCTAssertEqual(joined.startDate, "2026-12-09")
        XCTAssertEqual(joined.startTime, "10:08")
        XCTAssertEqual(joined.notifyBeforeStart, .lead(ReminderDuration(days: 0, minutes: 15)))
        // Written back in Trilium's own spelling.
        XCTAssertEqual(joined.value, "2026-12-09 10:08 notifyBeforeStart=15m")

        let plain = try read("2027-03-16")
        XCTAssertEqual(plain.notifyBeforeStart, .atEdge)
        XCTAssertEqual(plain.notifyBeforeEnd, .off)
        XCTAssertEqual(plain.priority, .medium)
        XCTAssertNil(plain.snooze)
        XCTAssertNil(plain.description)
        XCTAssertFalse(plain.hasEnd)
        // A notice at the edge, or medium, writes no item.
        XCTAssertEqual(try read("2027-03-16 notifyBeforeStart=on priority=medium").value, "2027-03-16")
        XCTAssertEqual(try read("2027-03-16 notifyBeforeStart=0m").value, "2027-03-16")
    }

    func testKeepsWhatTheFormDoesNotOffer() throws {
        let value = "2027-03-16 09:00 trackOngoingProgress anchorId=standup_1 future=yes laterFlag | Standup"
        let reminder = try read(value)
        XCTAssertTrue(reminder.tracksOngoingProgress)
        XCTAssertEqual(reminder.anchorId, "standup_1")
        XCTAssertEqual(reminder.otherItems, ["future=yes", "laterFlag"])
        XCTAssertEqual(reminder.value, value)
        // A flag written with a value isn't the flag: it's kept as an unknown item, as Trilium reads it.
        let unknown = try read("2027-03-16 askForReschedule=true")
        XCTAssertFalse(unknown.asksForReschedule)
        XCTAssertEqual(unknown.otherItems, ["askForReschedule=true"])
    }

    func testTheKeyOfAWrittenValueStaysTheSame() throws {
        for value in [
            "2026-12-09T22:30 anchorId=abc notifyBeforeStart=1440m",
            "2027-01-04 08:45 -> 09:00 RRULE:freq=weekly;byday=MO",
        ] {
            let reminder = try read(value)
            XCTAssertEqual(ReminderIdentity.shorthandItems(reminder.value), ReminderIdentity.shorthandItems(value), value)
            XCTAssertEqual(reminder.eventTimes, ReminderShorthand.read(reminder.value)?.eventTimes, value)
            XCTAssertEqual(reminder.recurrence, ReminderShorthand.read(reminder.value)?.recurrence, value)
        }
        // 24 hours stays 1440 minutes, not a day: the two are different keys.
        XCTAssertEqual(try read("2027-03-16 notifyBeforeStart=24h").value, "2027-03-16 notifyBeforeStart=1440m")
    }

    func testFaults() {
        XCTAssertEqual(fault(""), .noStart)
        XCTAssertEqual(fault("tomorrow"), .noStart)
        XCTAssertEqual(fault("| only a description"), .noStart)
        XCTAssertEqual(fault("2027-02-30"), .invalidDates)
        XCTAssertEqual(fault("2027-03-16 25:00"), .invalidDates)
        XCTAssertEqual(fault("2027-03-16 -> 2027-03-15"), .invalidDates)
        XCTAssertEqual(fault("2027-03-16 ->"), .invalidEnd)
        XCTAssertEqual(fault("2027-03-16 -> soon"), .invalidEnd)
        XCTAssertEqual(fault("2027-03-16 snooze=5m 10:00"), .misplaced)
        XCTAssertEqual(fault("2027-03-16 priority=low ->"), .misplaced)
        XCTAssertEqual(fault("2026-12-09T10:08 10:09"), .misplaced)
        XCTAssertEqual(fault("2027-03-16 notifyBeforeStart=1d notifyInAdvance=2d"), .duplicate)
        XCTAssertEqual(fault("2027-03-16 notifyBeforeStart=soon"), .invalidDuration)
        XCTAssertEqual(fault("2027-03-16 snooze=0m"), .invalidDuration)
        XCTAssertEqual(fault("2027-03-16 snooze=367d"), .invalidDuration)
        XCTAssertEqual(fault("2027-03-16 priority=urgent"), .invalidPriority)
        XCTAssertEqual(fault("2027-03-16 anchorId=has.dot"), .invalidAnchor)
        XCTAssertEqual(fault("2027-03-16 EXDATE:20270317"), .unsupportedRule)
        XCTAssertEqual(fault("2027-03-16 RRULE:FREQ=MONTHLY;BYDAY=2TU"), .unsupportedRule)
        XCTAssertEqual(fault("2027-03-16 RRULE:FREQ=DAILY RRULE:FREQ=WEEKLY"), .unsupportedRule)
        XCTAssertEqual(fault("2027-03-16 | " + String(repeating: "x", count: 1000)), .tooLong)
        // A rule without its prefix is an unknown word, so the reminder comes once.
        XCTAssertEqual(ReminderShorthand.read("2027-03-16 FREQ=DAILY")?.recurrence, nil)
    }

    func testShorthandModes() {
        XCTAssertFalse(ReminderShorthand.isShorthand(""))
        XCTAssertFalse(ReminderShorthand.isShorthand("  "))
        XCTAssertFalse(ReminderShorthand.isShorthand(" OFF "))
        XCTAssertTrue(ReminderShorthand.isShorthand("2027-03-16"))
    }

    // MARK: - Writing

    func testWritesInTrilumsOrder() {
        var reminder = ReminderShorthand(startDate: "2027-03-16", startTime: "09:00")
        reminder.endTime = "10:30"
        reminder.recurrence = "RRULE:FREQ=WEEKLY;INTERVAL=2"
        reminder.notifyBeforeStart = .off
        reminder.notifyBeforeEnd = .lead(ReminderDuration(days: 1, minutes: 30))
        reminder.priority = .high
        reminder.snooze = ReminderDuration(days: 0, minutes: 5)
        reminder.asksForReschedule = true
        reminder.tracksOngoingProgress = true
        reminder.anchorId = "a1"
        reminder.otherItems = ["later=1"]
        reminder.description = "  Team call \n"
        XCTAssertEqual(
            reminder.value,
            "2027-03-16 09:00 -> 10:30 RRULE:FREQ=WEEKLY;INTERVAL=2 notifyBeforeStart=off notifyBeforeEnd=1d30m priority=high snooze=5m askForReschedule trackOngoingProgress anchorId=a1 later=1 | Team call"
        )
        XCTAssertEqual(ReminderShorthand.read(reminder.value)?.value, reminder.value)
    }

    func testEndAnchorFollowsTrilium() throws {
        // A whole day needs an end date after its start date for a notification about the end.
        XCTAssertFalse(try read("2027-01-01 -> 2027-01-01").hasEndAnchor)
        XCTAssertTrue(try read("2027-01-01 -> 2027-01-02").hasEndAnchor)
        XCTAssertTrue(try read("2027-03-16 10:00 -> 11:30").hasEndAnchor)
        XCTAssertFalse(try read("2027-03-16 10:00").hasEndAnchor)
    }

    // MARK: - Rules

    func testRulesTheCalendarWrites() throws {
        for text in [
            "RRULE:FREQ=DAILY",
            "RRULE:FREQ=WEEKLY",
            "RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR",
            "RRULE:FREQ=WEEKLY;INTERVAL=2",
            "RRULE:FREQ=MONTHLY",
            "RRULE:FREQ=YEARLY",
            "RRULE:FREQ=WEEKLY;COUNT=10",
            "RRULE:FREQ=DAILY;UNTIL=20271231T235959",
        ] {
            XCTAssertEqual(try XCTUnwrap(ReminderRepeat.parse(text), text).ruleText, text)
        }
        let lower = try XCTUnwrap(ReminderRepeat.parse("rrule:freq=weekly;byday=fr,mo;interval=3"))
        XCTAssertEqual(lower.frequency, .weekly)
        XCTAssertEqual(lower.interval, 3)
        XCTAssertEqual(lower.weekdays, [.friday, .monday])
        // Days are written Monday first.
        XCTAssertEqual(lower.ruleText, "RRULE:FREQ=WEEKLY;INTERVAL=3;BYDAY=MO,FR")
        XCTAssertEqual(ReminderRepeat.parse("RRULE:FREQ=DAILY;UNTIL=20271231Z")?.end, nil)
        XCTAssertEqual(ReminderRepeat.parse("RRULE:FREQ=DAILY;UNTIL=20271231T120000Z")?.end, .until("20271231T120000Z"))
    }

    func testRulesThatDoNotRemind() {
        for text in [
            "FREQ=DAILY",
            "RRULE:FREQ=HOURLY",
            "RRULE:FREQ=DAILY;",
            "RRULE:FREQ=DAILY;INTERVAL=0",
            "RRULE:FREQ=DAILY;INTERVAL=1001",
            "RRULE:FREQ=DAILY;INTERVAL=+2",
            "RRULE:FREQ=DAILY;BYDAY=MO",
            "RRULE:FREQ=WEEKLY;BYDAY=",
            "RRULE:FREQ=WEEKLY;BYDAY=1MO",
            "RRULE:FREQ=WEEKLY;WKST=MO",
            "RRULE:FREQ=DAILY;COUNT=10;UNTIL=20271231",
            "RRULE:FREQ=DAILY;COUNT=10001",
            "RRULE:FREQ=DAILY;FREQ=DAILY",
            "RRULE:FREQ=DAILY;UNTIL=20270230",
            "RRULE:FREQ=DAILY;UNTIL=18991231",
            "RRULE:FREQ=DAILY;UNTIL=20271231T240000",
            "RRULE:FREQ=DAILY\nEXDATE:20270101",
        ] {
            XCTAssertNil(ReminderRepeat.parse(text), text)
        }
    }

    func testUntilTheEndOfADay() throws {
        let day = try XCTUnwrap(ReminderIdentity.parseExistingDate("2027-12-31"))
        XCTAssertEqual(ReminderRepeat.untilText(endOfDay: day), "20271231T235959")
        XCTAssertEqual(ReminderRepeat.untilDay("20271231T235959"), day)
        XCTAssertEqual(ReminderRepeat.untilDay("20271231"), day)
    }

    func testWeekdayNumbers() {
        XCTAssertEqual(ReminderRepeat.Weekday.sunday.calendarWeekday, 1)
        XCTAssertEqual(ReminderRepeat.Weekday.monday.calendarWeekday, 2)
        XCTAssertEqual(ReminderRepeat.Weekday.saturday.calendarWeekday, 7)
        for weekday in ReminderRepeat.Weekday.allCases {
            XCTAssertEqual(ReminderRepeat.Weekday(calendarWeekday: weekday.calendarWeekday), weekday)
        }
        // 1970-01-01 was a Thursday; 2027-01-04 a Monday.
        XCTAssertEqual(ReminderWallClock.calendarWeekday(day: 0), 5)
        XCTAssertEqual(ReminderWallClock.calendarWeekday(day: ReminderIdentity.parseExistingDate("2027-01-04")!), 2)
        XCTAssertEqual(ReminderWallClock.calendarWeekday(day: -1), 4)
    }

    // MARK: - The wall clock

    func testWallClockInAZoneWithSummerTime() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let minutes = try XCTUnwrap(ReminderIdentity.localMinutes(date: "2027-03-16", time: "09:00"))
        let date = ReminderWallClock.date(minutes: minutes, in: zone)
        // 09:00 in New York on 16 March 2027 (summer time, UTC−4) is 13:00 UTC.
        XCTAssertEqual(date, ISO8601DateFormatter().date(from: "2027-03-16T13:00:00Z"))
        XCTAssertEqual(ReminderWallClock.minutes(of: date, in: zone), minutes)
        let winter = try XCTUnwrap(ReminderIdentity.localMinutes(date: "2027-01-16", time: "09:00"))
        XCTAssertEqual(ReminderWallClock.date(minutes: winter, in: zone), ISO8601DateFormatter().date(from: "2027-01-16T14:00:00Z"))
        XCTAssertEqual(ReminderWallClock.timeText(minutes), "09:00")
        XCTAssertEqual(ReminderWallClock.timeText(-60), "23:00")
    }

    // MARK: - The form's dates

    @MainActor
    func testFormDatesWriteAsTheCalendarDoes() throws {
        typealias Fields = ReminderForm.DateFields
        func written(_ value: String, change: (inout Fields) -> Void = { _ in }) throws -> String {
            var reminder = try read(value)
            var fields = try XCTUnwrap(Fields(reading: reminder))
            change(&fields)
            fields.apply(to: &reminder)
            return reminder.value
        }
        XCTAssertEqual(try written("2027-03-16 10:00 -> 11:30"), "2027-03-16 10:00 -> 11:30")
        XCTAssertEqual(try written("2027-03-16 22:00 -> 2027-03-17 01:00"), "2027-03-16 22:00 -> 2027-03-17 01:00")
        // An end time earlier than the start is on the next day.
        XCTAssertEqual(try written("2027-03-16 22:00 -> 01:00"), "2027-03-16 22:00 -> 2027-03-17 01:00")
        XCTAssertEqual(try written("2027-01-01 -> 2027-12-31"), "2027-01-01 -> 2027-12-31")
        XCTAssertEqual(try written("2027-01-01"), "2027-01-01")
        XCTAssertEqual(try written("2027-03-16 9:05"), "2027-03-16 09:05")
        XCTAssertEqual(try written("2027-03-16 10:00 -> 11:30") { $0.hasEnd = false }, "2027-03-16 10:00")
        XCTAssertEqual(try written("2027-03-16 10:00") { $0.start += 30; $0.hasEnd = true; $0.end = $0.start + 90 }, "2027-03-16 10:30 -> 12:00")

        let new = Fields.new(.reminder, now: try XCTUnwrap(ReminderIdentity.localMinutes(date: "2027-03-16", time: "10:20")))
        XCTAssertEqual(ReminderWallClock.timeText(new.start), "11:00")
        XCTAssertFalse(new.isAllDay)
        XCTAssertFalse(new.hasEnd)
    }

    @MainActor
    func testNotificationTimes() throws {
        let start = try XCTUnwrap(ReminderIdentity.localMinutes(date: "2027-03-16", time: "09:00"))
        let before = ReminderForm.minutes(start, before: ReminderDuration(days: 1, minutes: 30))
        XCTAssertEqual(ReminderIdentity.formatLocalDateTime(before, hasTime: true), "2027-03-15T08:30")
    }
}
