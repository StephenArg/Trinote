import XCTest
@testable import Trinote

/// Cases from Trilium's `event_builder.spec.ts` and `utils.spec.ts`.
final class CalendarEventTests: XCTestCase {
    private let engine = RecurrenceRuleEngine()

    private func note(_ id: String = "n", _ title: String = "Note 1", _ labels: [(String, String)] = [], relations: [(String, String)] = []) -> CalendarSourceNote {
        func item(_ kind: AttributeItem.AttributeKind, _ index: Int, _ pair: (String, String)) -> AttributeItem {
            AttributeItem(attributeId: "\(kind)\(index)", noteId: id, type: kind, name: pair.0, value: pair.1, position: index * 10, isInheritable: false)
        }
        return CalendarSourceNote(
            noteId: id, title: title,
            attributes: labels.enumerated().map { item(.label, $0.offset, $0.element) } + relations.enumerated().map { item(.relation, $0.offset, $0.element) }
        )
    }

    private func events(_ labels: [(String, String)], builder: CalendarEventBuilder = .init()) throws -> [CalendarEvent] {
        try builder.events(for: note("n", "Note 1", labels), engine: engine)
    }

    private func text(_ minutes: Int?, _ hasTime: Bool = true) -> String? { minutes.map { ReminderIdentity.formatLocalDateTime($0, hasTime: hasTime) } }
    private func at(_ text: String) -> Int { ReminderIdentity.localMinutes(text)! }

    private func starts(_ labels: [(String, String)], _ from: String, _ to: String) throws -> [String?] {
        try events(labels).flatMap { event in event.occurrences(in: at(from)..<at(to), engine: engine).map { text($0.start, !event.isAllDay) } }
    }

    func testDates() throws {
        func dates(_ labels: [(String, String)]) throws -> [String?] {
            guard let event = try events(labels).first else { return [] }
            return [text(event.start, !event.isAllDay), text(event.end, !event.isAllDay)]
        }
        XCTAssertEqual(try dates([("startDate", "2025-05-05")]), ["2025-05-05", "2025-05-06"])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("endDate", "2025-05-07")]), ["2025-05-05", "2025-05-08"])
        XCTAssertEqual(try dates([("endDate", "2025-05-05")]), [])
        XCTAssertEqual(try dates([("startDate", "soon")]), [])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("startTime", "late")]), [])
        XCTAssertEqual(try dates([("startDate", "2025-02-30")]), ["2025-03-02", "2025-03-03"])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("startTime", "13:36"), ("endTime", "14:56")]), ["2025-05-05T13:36", "2025-05-05T14:56"])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("startTime", "13:30")]), ["2025-05-05T13:30", nil])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("startTime", "23:00"), ("endTime", "01:00")]), ["2025-05-05T23:00", "2025-05-06T01:00"])
        XCTAssertEqual(try dates([("startDate", "2025-05-05"), ("startTime", "13:00"), ("endDate", "2025-05-01")]), ["2025-05-05T13:00", nil])
        XCTAssertEqual(try dates([
            ("startDate", "2025-05-05"), ("calendar:startDate", "myStart"), ("myStart", "2025-06-01"), ("calendar:endDate", "myEnd"), ("myEnd", "2025-06-02"),
        ]), ["2025-06-01", "2025-06-03"])
        XCTAssertEqual(try events([("template", ""), ("startDate", "2025-05-05")]), [])
    }

    func testTitles() throws {
        let target = note("t1", "Target"), named = note("t2", "Two", [("calendar:title", "short"), ("short", "Short name")])
        let builder = CalendarEventBuilder(targets: ["t1": target, "t2": named])
        XCTAssertEqual(try events([("startDate", "2025-05-05"), ("calendar:title", "alt"), ("alt", "Other title")]).map(\.title), ["Other title"])
        let event = note("n", "Note 1", [("startDate", "2025-05-05"), ("calendar:title", "for")], relations: [("for", "t1"), ("for", "t2")])
        XCTAssertEqual(builder.targetIds(of: event), ["t1", "t2"])
        let made = try builder.events(for: event, engine: engine)
        XCTAssertEqual(made.map(\.title), ["Target", "Short name"])
        XCTAssertEqual(Set(made.map(\.id)).count, 2)
    }

    func testShownAttributes() throws {
        let builder = CalendarEventBuilder(displayedAttributes: ["mood", "place"], targets: ["t1": note("t1", "Target")])
        let labels = [("startDate", "2025-05-05"), ("weight", "71"), ("mood", "good"), ("place", "Park"), ("label:place", "promoted,alias=Where,single,text")]
        XCTAssertEqual(try events(labels, builder: builder)[0].attributes.map { "\($0.name)=\($0.value)" }, ["mood=good", "Where=Park"])
        XCTAssertEqual(
            try events(labels + [("calendar:displayedAttributes", "weight")], builder: builder)[0].attributes.map { "\($0.name)=\($0.value)" }, ["weight=71"]
        )
        let related = note("n", "Note 1", [("startDate", "2025-05-05"), ("calendar:displayedAttributes", "with,mood")], relations: [("with", "t1")])
        XCTAssertEqual(try builder.events(for: related, engine: engine)[0].attributes.map(\.value), ["Target"])
    }

    func testSimpleRules() throws {
        XCTAssertEqual(try starts([("startDate", "2025-05-05"), ("recurrence", "RRULE:FREQ=DAILY;COUNT=3")], "2025-05-01", "2025-06-01"), ["2025-05-05", "2025-05-06", "2025-05-07"])
        // UNTIL in UTC and the skipped dates count as local time.
        XCTAssertEqual(try starts([
            ("startDate", "2026-10-05"), ("startTime", "09:00"), ("endTime", "10:00"), ("recurrence", "RRULE:FREQ=WEEKLY;UNTIL=20261026T235959Z"),
            ("recurrenceException", "2026-10-12"), ("recurrenceException", "nothing"),
        ], "2026-10-01", "2026-12-01"), ["2026-10-05T09:00", "2026-10-19T09:00", "2026-10-26T09:00"])
        let night = try events([("startDate", "2025-05-05"), ("startTime", "23:00"), ("endTime", "01:00"), ("recurrence", "RRULE:FREQ=DAILY")])[0]
        // The one that began the night before still shows.
        XCTAssertEqual(night.occurrences(in: at("2025-05-10")..<at("2025-05-11"), engine: engine).map { text($0.start) }, ["2025-05-09T23:00", "2025-05-10T23:00"])
    }

    func testRulesOnlyTheLibraryReads() throws {
        XCTAssertEqual(try starts([("startDate", "2026-01-30"), ("recurrence", "RRULE:FREQ=MONTHLY;BYDAY=-1FR")], "2026-02-01", "2026-05-01"), ["2026-02-27", "2026-03-27", "2026-04-24"])
        XCTAssertEqual(try starts([
            ("startDate", "2026-01-30"), ("startTime", "08:30"), ("recurrence", "RRULE:FREQ=MONTHLY;BYDAY=-1FR;UNTIL=20260424T235959Z"), ("recurrenceException", "2026-03-27"),
        ], "2026-02-01", "2026-12-01"), ["2026-02-27T08:30", "2026-04-24T08:30"])
        // A bare rule, and a rule set with dates of its own.
        XCTAssertEqual(try starts([("startDate", "2026-10-05"), ("recurrence", "FREQ=DAILY;COUNT=2")], "2026-10-01", "2026-11-01"), ["2026-10-05", "2026-10-06"])
        XCTAssertEqual(try starts([
            ("startDate", "2026-10-05"), ("startTime", "09:00"), ("recurrence", "RRULE:FREQ=DAILY;COUNT=3\nEXDATE:20261006T090000Z"),
        ], "2026-10-01", "2026-11-01"), ["2026-10-05T09:00", "2026-10-07T09:00"])
        for rule in ["nonsense", "RRULE:FREQ=SECONDLY", "RRULE:FREQ=DAILY;NOPE=1"] {
            XCTAssertThrowsError(try events([("startDate", "2026-10-05"), ("recurrence", rule)]), rule)
        }
    }

    func testRoutines() throws {
        XCTAssertEqual(CalendarEventBuilder.occurrencesPerWeek("RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"), 5)
        XCTAssertEqual(CalendarEventBuilder.occurrencesPerWeek("RRULE:FREQ=DAILY;INTERVAL=2"), 3.5)
        XCTAssertEqual(CalendarEventBuilder.occurrencesPerWeek("FREQ=HOURLY"), .infinity)
        XCTAssertEqual(CalendarEventBuilder.occurrencesPerWeek("RRULE:FREQ=MONTHLY"), 0)
        XCTAssertTrue(try events([("startDate", "2026-10-05"), ("startTime", "09:00"), ("recurrence", "RRULE:FREQ=DAILY")])[0].isRoutine)
        XCTAssertFalse(try events([("startDate", "2026-10-05"), ("recurrence", "RRULE:FREQ=DAILY")])[0].isRoutine)
    }

    // MARK: Changing an event

    private func edits(own: [(String, String)], inherited: [(String, String)] = []) -> CalendarEventEdits {
        func items(_ pairs: [(String, String)], _ noteId: String) -> [AttributeItem] {
            pairs.enumerated().map { index, pair in
                AttributeItem(
                    attributeId: "\(noteId)\(index)", noteId: noteId, type: .label, name: pair.0, value: pair.1, position: index * 10,
                    isInheritable: noteId == "parent" || pair.0.hasPrefix("i:")
                )
            }
        }
        return CalendarEventEdits(own: items(own, "n"), inherited: items(inherited, "parent"))
    }

    private func describe(_ edits: [OwnedAttributeEdit]) -> [String] {
        edits.map { edit in
            switch edit {
            case .add(let draft): "+\(draft.name)=\(draft.value)"
            case .update(let id, let draft): "\(id):\(draft.name)=\(draft.value)"
            case .delete(let id): "-\(id)"
            default: "?"
            }
        }
    }

    func testMovingKeepsTheNamesOfTheDates() {
        let event = edits(own: [("calendar:startDate", "when"), ("when", "2026-05-05"), ("endDate", "2026-05-06")])
        XCTAssertEqual(describe(event.moving(to: .init(isAllDay: false, start: at("2026-05-08T10:00"), hasEnd: true, end: at("2026-05-08T11:00")))), [
            "n1:when=2026-05-08", "-n2", "+startTime=10:00", "+endTime=11:00",
        ])
        XCTAssertEqual(describe(event.removal), ["-n1"])
        // One that comes from another note is covered.
        XCTAssertEqual(describe(edits(own: [], inherited: [("startDate", "2026-05-05")]).removal), ["+startDate="])
    }

    func testOneDateOfASeries() {
        let series = edits(
            own: [("startDate", "2026-05-05"), ("startTime", "09:00"), ("recurrence", "RRULE:FREQ=DAILY"), ("recurrenceException", "2026-05-07"),
                  ("color", "red"), ("i:mood", "good"), ("reminder:state", "{}")],
            inherited: [("recurrence", "RRULE:FREQ=WEEKLY")]
        )
        let part = series.part(at: .init(isAllDay: false, start: at("2026-05-06T10:00"), hasEnd: false, end: at("2026-05-06T11:00")))
        XCTAssertEqual(part.map { "\($0.name)=\($0.value)" }, ["color=red", "startDate=2026-05-06", "startTime=10:00", "recurrence="])
        XCTAssertEqual(describe(series.skipping("2026-05-07")), [])
        XCTAssertEqual(describe(series.skipping("2026-05-08")), ["+recurrenceException=2026-05-08"])
        XCTAssertEqual(describe(series.restoring("2026-05-07")), ["-n3"])
        XCTAssertFalse(series.canSplit(at: at("2026-05-05") / 1440))
        XCTAssertTrue(series.canSplit(at: at("2026-05-06") / 1440))
        XCTAssertFalse(edits(own: [("startDate", "2026-05-05"), ("recurrence", "RRULE:FREQ=MONTHLY;BYDAY=-1FR")]).canSplit(at: at("2026-06-26") / 1440))
    }

    func testAnEventUnderACalendarThatReminds() {
        let calendar = note("c", "Calendar", [("viewType", "calendar")])
        let reminding = CalendarSourceNote(noteId: "c", title: "Calendar", attributes: calendar.attributes + [
            AttributeItem(attributeId: "r", noteId: "c", type: .label, name: "reminder", value: "", position: 0, isInheritable: true),
        ])
        var wanted = ReminderShorthand(startDate: "2026-05-05")
        wanted.notifyBeforeStart = .atEdge
        func labels(_ calendar: CalendarSourceNote) -> [String] {
            CalendarEventEdits.newEvent(wanted, color: nil, in: calendar).map { "\($0.name)=\($0.value)" }
        }
        XCTAssertEqual(labels(calendar), ["startDate=2026-05-05", "reminder="])
        XCTAssertEqual(labels(reminding), ["startDate=2026-05-05"])
        wanted.notifyBeforeStart = .off
        XCTAssertEqual(labels(calendar), ["startDate=2026-05-05"])
        XCTAssertEqual(labels(reminding), ["startDate=2026-05-05", "reminder:notifyBeforeStart=off"])
    }

    func testTitleTemplates() {
        let start = ReminderIdentity.parseExistingDate("1990-05-20")!, day = ReminderIdentity.parseExistingDate("2026-05-19")!
        func title(_ template: String, _ day: Int) -> String? {
            CalendarTitleTemplate.evaluate(template, title: "Ann", day: day, startDay: start, locale: Locale(identifier: "en_US"))
        }
        XCTAssertEqual(title("${title} (${years})", day), "Ann (35)")
        XCTAssertEqual(title("${title} (${ years })", day + 1), "Ann (36)")
        XCTAssertEqual(title("${date.format('dddd D MMM YYYY')}, since ${startDate.format(\"YY-MM-DD [at] HH\")}", day), "Tuesday 19 May 2026, since 90-05-20 at 00")
        XCTAssertNil(title("${title.length}", day))
        XCTAssertNil(title("${other}", day))
    }

    func testDaysOfTheViews() {
        let day = ReminderIdentity.parseExistingDate("2026-12-26")!
        func date(_ day: Int) -> String { ReminderIdentity.formatLocalDate(day) }
        XCTAssertEqual(date(CalendarGrid.weekStart(day, firstWeekday: 1)), "2026-12-20")
        XCTAssertEqual(date(CalendarGrid.weekStart(day, firstWeekday: 2)), "2026-12-21")
        XCTAssertEqual(date(CalendarGrid.weekStart(day, firstWeekday: 7)), "2026-12-26")
        XCTAssertEqual(CalendarGrid.monthWeeks(day, firstWeekday: 2).map(date), ["2026-11-30", "2026-12-07", "2026-12-14", "2026-12-21", "2026-12-28"])
        XCTAssertEqual(date(CalendarGrid.addMonths(ReminderIdentity.parseExistingDate("2026-12-31")!, 2)), "2027-02-28")
        XCTAssertEqual(CalendarGrid.isoWeek(day), 52)
        XCTAssertEqual(CalendarGrid.slotMinutes("00:15:00"), 15)
        XCTAssertNil(CalendarGrid.slotMinutes("00:00:30"))
        XCTAssertNil(CalendarGrid.slotMinutes("25:00:00"))
        XCTAssertNil(CalendarGrid.slotMinutes("1:00"))
    }

    func testBarsAndBlocks() throws {
        func occurrence(_ id: String, _ start: String, _ end: String?, allDay: Bool = false) -> CalendarOccurrence {
            CalendarOccurrence(event: CalendarEvent(
                id: id, noteId: id, title: id, iconClass: nil, colorLabel: nil, isArchived: false, start: at(start), end: end.map(at),
                isAllDay: allDay, series: .single, isRoutine: false, titleTemplate: nil, attributes: []
            ), start: at(start))
        }
        let monday = ReminderIdentity.parseExistingDate("2026-12-21")!
        let trip = occurrence("trip", "2026-12-18", "2026-12-24", allDay: true), lunch = occurrence("lunch", "2026-12-22T12:00", nil)
        let party = occurrence("party", "2026-12-24T20:00", "2026-12-25T00:00"), weekend = occurrence("weekend", "2026-12-26", "2026-12-28", allDay: true)
        let week = CalendarGrid.weekDays(monday, hidesWeekends: false)
        let bars = CalendarGrid.bars([lunch, weekend, party, trip], days: week)
        XCTAssertEqual(bars.map { "\($0.id) \($0.columns) \($0.lane)" }, [
            "trip@\(trip.start) 0...2 0", "lunch@\(lunch.start) 1...1 1", "party@\(party.start) 3...3 0", "weekend@\(weekend.start) 5...6 0",
        ])
        XCTAssertTrue(bars[0].startsEarlier)
        XCTAssertFalse(bars[0].endsLater)
        XCTAssertEqual(CalendarGrid.bars([weekend], days: CalendarGrid.weekDays(monday, hidesWeekends: true)), [])

        let a = occurrence("a", "2026-12-22T09:00", "2026-12-22T11:00"), b = occurrence("b", "2026-12-22T10:00", "2026-12-22T12:00")
        let c = occurrence("c", "2026-12-22T11:00", "2026-12-22T11:30"), d = occurrence("d", "2026-12-22T12:00", "2026-12-23T03:00")
        let blocks = CalendarGrid.blocks([d, c, b, a, trip], day: monday + 1)
        XCTAssertEqual(blocks.map { "\($0.occurrence.event.id) \($0.start)-\($0.end) \($0.column)/\($0.columnCount)" }, [
            "a 540-660 0/2", "b 600-720 1/2", "c 660-690 0/2", "d 720-1440 0/1",
        ])
        XCTAssertEqual(CalendarGrid.blocks([d], day: monday + 2).map { "\($0.start)-\($0.end)" }, ["0-180"])
    }
}
