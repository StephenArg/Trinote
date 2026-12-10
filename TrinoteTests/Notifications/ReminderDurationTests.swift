import XCTest
@testable import Trinote

/// The port of Trilium's reminder duration grammar (`packages/commons/src/lib/reminders/durations.spec.ts`).
final class ReminderDurationTests: XCTestCase {
    private func parse(_ text: String, _ kind: ReminderDuration.Kind = .lead) -> ReminderDuration? {
        ReminderDuration.parse(text, kind: kind)
    }

    func testAddsUpItsPairsInAnyOrderApartBySpacesOrNot() {
        XCTAssertEqual(parse("24h30m"), ReminderDuration(days: 0, minutes: 1470))
        XCTAssertEqual(parse("30m24h"), ReminderDuration(days: 0, minutes: 1470))
        XCTAssertEqual(parse("24h 30m"), ReminderDuration(days: 0, minutes: 1470))
        XCTAssertEqual(parse(" 1d  2h "), ReminderDuration(days: 1, minutes: 120))
        XCTAssertEqual(parse("1D30M", .snooze), ReminderDuration(days: 1, minutes: 30))
    }

    func testRefusesWhatTriliumRefuses() {
        let cases: [(refused: String, taken: String)] = [
            ("1h1h", "1h"),                       // a unit given twice
            ("1.5h", "15h"),                      // a fraction
            ("-1h", "1h"),                        // a sign
            (" ", "1m"),                          // an empty value
            ("10", "10m"),                        // a number without a unit
            ("h", "1h"),                          // a unit without a number
            ("1 h", "1h"),                        // a space inside a pair
            ("1w", "7d"),                         // an unknown unit
            ("12345678901234567890m", "1234m"),   // a number of twenty digits
        ]
        for (refused, taken) in cases {
            XCTAssertNil(parse(refused), refused)
            XCTAssertNotNil(parse(taken), taken)
        }
        XCTAssertNil(parse("١h"), "only ASCII digits")
    }

    func testBoundsBothKindsAt366DaysAndASnoozeFromAMinute() {
        XCTAssertEqual(parse("366d"), ReminderDuration(days: 366, minutes: 0))
        XCTAssertEqual(parse("365d1440m", .snooze), ReminderDuration(days: 365, minutes: 1440))
        XCTAssertNil(parse("367d"))
        XCTAssertNil(parse("365d1441m", .snooze))
        XCTAssertNil(parse("527041m"))
        XCTAssertEqual(parse("0m"), ReminderDuration(days: 0, minutes: 0))
        XCTAssertNil(parse("0m", .snooze))
        XCTAssertEqual(parse("1m", .snooze), ReminderDuration(days: 0, minutes: 1))
    }

    func testWritesDaysAndMinutesAndReadsBackWhatItWrites() {
        let cases: [(ReminderDuration, String)] = [
            (ReminderDuration(days: 0, minutes: 0), "0m"),
            (ReminderDuration(days: 1, minutes: 0), "1d"),
            (ReminderDuration(days: 0, minutes: 90), "90m"),
            (ReminderDuration(days: 1, minutes: 30), "1d30m"),
        ]
        for (duration, text) in cases {
            XCTAssertEqual(duration.serverText, text)
            XCTAssertEqual(parse(text), duration)
        }
        XCTAssertEqual(ReminderDuration(days: 0, minutes: 60).serverText, "60m")
        XCTAssertEqual(ReminderDuration(days: 1, minutes: 60).totalMinutes, 1500)
    }

    /// A day is a calendar day: across the change to summer time it is 23 hours long.
    func testASnoozeCountsDaysOnTheCalendar() throws {
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let saturdayNoon = Date(timeIntervalSince1970: 1_774_695_600)   // 2026-03-28 12:00 CET
        let end = ReminderDuration(days: 1, minutes: 30).end(from: saturdayNoon, timeZone: berlin)
        XCTAssertEqual(end, Date(timeIntervalSince1970: 1_774_780_200))  // 2026-03-29 12:30 CEST
    }

    func testReadsAndWritesARescheduleStart() throws {
        let timed = try XCTUnwrap(ReminderStart.parse("2026-12-10 08:30"))
        XCTAssertTrue(timed.hasTime)
        XCTAssertEqual(ReminderStart.text(for: timed.date, hasTime: true), "2026-12-10 08:30")
        XCTAssertEqual(ReminderStart.parse("2026-12-10T08:30")?.hasTime, true)

        let allDay = try XCTUnwrap(ReminderStart.parse("2026-12-10"))
        XCTAssertFalse(allDay.hasTime)
        XCTAssertEqual(ReminderStart.text(for: allDay.date, hasTime: false), "2026-12-10")

        XCTAssertNil(ReminderStart.parse("2026-13-40"))
        XCTAssertNil(ReminderStart.parse("tomorrow"))
    }
}
