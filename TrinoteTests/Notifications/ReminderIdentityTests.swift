import XCTest
@testable import Trinote

/// Finding the server's card of a reminder that rang on the device, with the values of Trilium's guide
/// ("Interacting with reminders": "Finding the card of a search result", "How the IDs are computed").
final class ReminderIdentityTests: XCTestCase {
    // MARK: - The hash

    func testHashesAsTriliumDoes() {
        XCTAssertEqual(ReminderIdentity.hash(["v1", "", "2026-12-14T09:00", "RRULE:FREQ=WEEKLY", "1d"]), "Ti1BW4YRgX2k1X69oUVQ")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "johnSmith001", "Ti1BW4YRgX2k", "Europe/Bucharest", ""]), "LqsYCpX8a1kYYuwOgOao")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "johnSmith001", "Ti1BW4YRgX2k", "Europe/Bucharest", "09:00"]), "9Q0Bszs1Ibp6oKWmpdgj")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "", "2027-03-16T10:00", "", "0m", "end", "2027-03-16T11:30"]), "9MjwJ3tk1lDCBvWNu9k6")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "", "2026-12-09T21:40", "", "5m"]), "1lJsrbW1KHOKyNMMNsv9")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "U6SdJmLKsbXd", "1lJsrbW1KHOK", "Europe/Bucharest", ""]), "te2m5S0sMV2N10UrNXn5")
        // Due dates of tasks (v0.109).
        XCTAssertEqual(ReminderIdentity.hash(["v1", "", "2026-12-25", "", "0m", "class", "due"]), "gevispsAxOGpp0YaN7BK")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "johnSmith001", "gevispsAxOGp", "Europe/Bucharest", "09:00"]), "wJ2ssVlOgPNxlhhUbODE")
        XCTAssertEqual(ReminderIdentity.hash(["v1", "", "2026-12-21", "RRULE:FREQ=WEEKLY", "0m", "class", "due"]), "1ZjEpTxn5eYGp4GJqykQ")
    }

    private func dueTask(_ extra: String = "") throws -> ReminderInfo {
        try JSONDecoder().decode(ReminderInfo.self, from: Data("""
        {"noteId":"johnSmith001","class":"due","definition":"due:johnSmith001","notifyBefore":"start","startDate":"2026-12-25",
         "occurrence":{"date":"2026-12-25","notifyDate":"2026-12-25","notifyTime":"09:00","isDismissed":false}\(extra)}
        """.utf8))
    }

    func testDueDatesHaveTheirOwnKeys() throws {
        let task = try dueTask()
        XCTAssertTrue(task.isDueDate)
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: task), ["gevispsAxOGp"])
        XCTAssertEqual(
            ReminderIdentity.notificationIds(noteId: task.noteId, keys: ["gevispsAxOGp"], occurrenceTag: "20261225", options: bucharest),
            ["trilium:reminders:wJ2ssVlOgPNxlhhUbODE"]
        )
        XCTAssertEqual(try dueTask(#","isSuppressed":true"#).isSuppressed, true, "a closed task")
        XCTAssertNil(task.isSuppressed)
    }

    /// The list of reminders names the card of a repeating task that moved, whose key no search result gives.
    func testTheServersListGivesCardIds() throws {
        let json = """
        {"entries":[
          {"id":"trilium:reminders:AAAA","noteId":"johnSmith001","status":"upcoming","time":"2026-12-25 07:00:00.000Z","occurrence":"2026-12-25",
           "hasBothNotifications":false,"reminder":{"noteId":"johnSmith001","class":"due","definition":"due:johnSmith001","notifyBefore":"start","startDate":"2026-12-25"}},
          {"id":"off:reminder:x","noteId":"x","status":"off","time":"2026-12-25 07:00:00.000Z","occurrence":"2026-12-25",
           "hasBothNotifications":false,"reminder":{"noteId":"x","definition":"reminder:x","notifyBefore":"start","startDate":"2026-12-25"}}],
         "hasMore":false,"anchor":"2026-12-25 00:00:00.000Z","counts":{"upcoming":1,"overdue":0,"dismissed":0,"off":1},"revision":"r","evaluatedAt":"x","zone":"Europe/Bucharest","isCategoryOff":false}
        """
        let page = try JSONDecoder().decode(ReminderListPage.self, from: Data(json.utf8))
        let ids = ReminderIdentity.cardIds(in: page.entries)
        XCTAssertEqual(ids.count, 1, "a reminder that is off has no card")
        XCTAssertEqual(ids[ReminderIdentity.listKey(try dueTask())], ["trilium:reminders:AAAA"])
    }

    func testWritesJSONAsJavaScriptDoes() {
        XCTAssertEqual(ReminderIdentity.jsonText([]), "[]")
        XCTAssertEqual(
            ReminderIdentity.jsonText(["a\"b", "c\\d", "America/New_York", "é→", "\n\t\r\u{08}\u{0C}\u{01}\u{1F}"]),
            #"["a\"b","c\\d","America/New_York","é→","\n\t\r\b\f\u0001\u001f"]"#
        )
    }

    func testComputesKeysAndIds() {
        XCTAssertEqual(
            ReminderIdentity.key(anchorId: nil, start: "2026-12-14T09:00", recurrence: " rrule:freq=weekly ", leadTime: ReminderDuration(days: 1, minutes: 0), endAnchor: nil),
            "Ti1BW4YRgX2k"
        )
        XCTAssertEqual(
            ReminderIdentity.key(anchorId: nil, start: "2027-03-16T10:00", recurrence: nil, leadTime: ReminderDuration(days: 0, minutes: 0), endAnchor: "2027-03-16T11:30"),
            "9MjwJ3tk1lDC"
        )
        XCTAssertEqual(
            ReminderIdentity.notificationId(noteId: "U6SdJmLKsbXd", key: "1lJsrbW1KHOK", zone: "Europe/Bucharest", allDayTime: nil),
            "trilium:reminders:te2m5S0sMV2N10UrNXn5"
        )
        XCTAssertEqual(
            ReminderIdentity.notificationId(noteId: "johnSmith001", key: "Ti1BW4YRgX2k", zone: "Europe/Bucharest", allDayTime: "09:00"),
            "trilium:reminders:9Q0Bszs1Ibp6oKWmpdgj"
        )
    }

    // MARK: - The guide's meeting, end to end

    /// `2026-12-09 21:38 -> 2026-12-09 21:48 notifyBeforeEnd=5m | Weekly planning` on note a67axFRB64BQ.
    private func meeting(_ edge: String) throws -> ReminderInfo {
        let json = """
        {"noteId":"a67axFRB64BQ","definition":"reminder:a67axFRB64BQ@2026-12-09 21:38 -> 2026-12-09 21:48 notifyBeforeEnd=5m | Weekly planning",
         "notifyBefore":"\(edge)","startDate":"2026-12-09","startTime":"21:38","endDate":"2026-12-09","endTime":"21:48",
         "description":"Weekly planning","notifyBeforeEndMinutes":5,
         "occurrence":{"date":"2026-12-09","time":"21:38","notifyDate":"2026-12-09","notifyTime":"\(edge == "end" ? "21:43" : "21:38")","isDismissed":false}}
        """
        return try JSONDecoder().decode(ReminderInfo.self, from: Data(json.utf8))
    }

    private var bucharest: NotificationOptions {
        NotificationOptions(values: ["reminderTimeZone": "Europe/Bucharest", "reminderAllDayTime": "09:00"])
    }

    func testFindsTheIdsOfTheGuidesMeeting() throws {
        let start = try meeting("start")
        let end = try meeting("end")
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: start), ["5xoGSdjpyw4u"])
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: end), ["Q068ABu6PyJn"])
        XCTAssertEqual(
            ReminderIdentity.notificationIds(noteId: start.noteId, keys: ["5xoGSdjpyw4u"], occurrenceTag: "20261209T2138", options: bucharest),
            ["trilium:reminders:BLV3KNthUpAgyXYHh3mX"]
        )
        XCTAssertEqual(
            ReminderIdentity.notificationIds(noteId: end.noteId, keys: ["Q068ABu6PyJn"], occurrenceTag: "20261209T2138", options: bucharest),
            ["trilium:reminders:ktdSKvmnRbxriIUO319j"]
        )
        XCTAssertEqual(ReminderIdentity.occurrenceTag(date: "2026-12-09", time: "21:38"), "20261209T2138")
        XCTAssertEqual(ReminderIdentity.occurrenceTag(date: "2026-12-09", time: nil), "20261209")
        XCTAssertTrue(ReminderIdentity.hasEndNotification(start, among: [start]))
        XCTAssertTrue(end.isAboutEnd)
        XCTAssertEqual(end.leadMinutes, 5)
        XCTAssertEqual(start.leadMinutes, 0)
    }

    private func generation(_ id: String, raisedAt: String, tag: String, noteId: String = "a67axFRB64BQ") -> TriliumNotificationItem {
        var item = TriliumNotificationItem(
            notificationId: "\(id)-\(raisedAt)", id: id, raisedAt: raisedAt,
            category: "reminder", type: "persistent", attentionLevel: "medium", state: "pending", noteId: noteId
        )
        item.producer = "trilium:reminders"
        item.handler = "trilium:reminders"
        item.tag = tag
        return item
    }

    func testMatchesTheCardOfEachNotification() {
        let startId = "trilium:reminders:BLV3KNthUpAgyXYHh3mX"
        let endId = "trilium:reminders:ktdSKvmnRbxriIUO319j"
        let startCard = generation(startId, raisedAt: "2026-12-09 19:38:00.000Z", tag: "trilium:reminders:5xoGSdjpyw4u:20261209T2138")
        let endCard = generation(endId, raisedAt: "2026-12-09 19:43:00.000Z", tag: "trilium:reminders:Q068ABu6PyJn:20261209T2138")
        let list = [endCard, startCard]
        func match(_ ids: Set<String>, _ occurrence: String = "20261209T2138", in items: [TriliumNotificationItem] = list) -> ReminderIdentity.CardMatch {
            ReminderIdentity.match(noteId: "a67axFRB64BQ", occurrenceTag: occurrence, ids: ids, in: items)
        }

        XCTAssertEqual(match([startId]), .card(startCard.ref))
        XCTAssertEqual(match([endId]), .card(endCard.ref))
        XCTAssertEqual(match([startId, endId]), .ambiguous, "the start and the end alike: the user chooses")
        XCTAssertEqual(match([startId], "20261216T2138"), .none, "another occurrence")
        XCTAssertEqual(match(["trilium:reminders:somethingElse0000000"]), .none, "a card of the old id after a zone change")
        XCTAssertEqual(match([startId], in: []), .none)

        let snoozedBack = generation(startId, raisedAt: "2026-12-09 19:48:00.000Z", tag: "trilium:reminders:5xoGSdjpyw4u:20261209T2138:0mxgj4tts")
        XCTAssertEqual(match([startId], in: [snoozedBack]), .card(snoozedBack.ref), "a card back from a snooze")
        let dismissed = generation(startId, raisedAt: "2026-12-09 19:40:00.001Z", tag: "trilium:reminders:5xoGSdjpyw4u:20261209T2138:dismissed:0mxgj6bjn")
        XCTAssertEqual(match([startId], in: [dismissed]), .answered)
        let otherNote = generation(startId, raisedAt: "2026-12-09 19:38:00.000Z", tag: startCard.tag!, noteId: "other")
        XCTAssertEqual(match([startId], in: [otherNote]), .none)
    }

    func testReadsTags() {
        let card = ReminderIdentity.Tag(key: "1lJsrbW1KHOK", occurrence: "20261209T2140", isCard: true)
        let entry = ReminderIdentity.Tag(key: "1lJsrbW1KHOK", occurrence: "20261209T2140", isCard: false)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140"), card)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:0mxgj4tts"), card)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:back:0mxgj4tts"), card)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:0mxgj3isr:back:0mxgj4tts"), card)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:snoozed:0mxgj4tts:0mxgj3isr"), entry)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:dismissed:0mxgj6bjn"), entry)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209T2140:withdrawn:0mxgj4tts:read"), entry)
        XCTAssertEqual(ReminderIdentity.parseTag("trilium:reminders:1lJsrbW1KHOK:20261209")?.occurrence, "20261209")
        XCTAssertNil(ReminderIdentity.parseTag(nil))
        XCTAssertNil(ReminderIdentity.parseTag("trilium:reminders:more"))
        XCTAssertNil(ReminderIdentity.parseTag("script:abc:1lJsrbW1KHOK:20261209T2140"))
    }

    // MARK: - Keys of other results

    func testShorthandKeysUseTheLabelsOwnValues() {
        var weekly = ReminderInfo(noteId: "johnSmith001", definition: "reminder:johnSmith001@2026-12-14 9:00 RRULE:FREQ=WEEKLY notifyBeforeStart=1d | Plan", startDate: "2026-12-14")
        weekly.startTime = "09:00"
        weekly.recurrence = "RRULE:FREQ=WEEKLY"
        weekly.notifyBeforeStartMinutes = .minutes(1440)
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: weekly), ["Ti1BW4YRgX2k"])

        // The longhand gives minutes only: 1440 is `1d` or `24h`, so both keys are tried.
        var longhand = weekly
        longhand = ReminderInfo(noteId: "johnSmith001", definition: "reminder:johnSmith001", notifyBefore: "start", startDate: "2026-12-14")
        longhand.startTime = "09:00"
        longhand.recurrence = "RRULE:FREQ=WEEKLY"
        longhand.notifyBeforeStartMinutes = .minutes(1440)
        let keys = ReminderIdentity.candidateKeys(for: longhand)
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys.last, "Ti1BW4YRgX2k")

        // An anchor tells two otherwise equal labels apart.
        var anchored = ReminderInfo(noteId: "n", definition: "reminder:n@2027-03-16 10:00 anchorId=a1", startDate: "2027-03-16")
        anchored.startTime = "10:00"
        var other = anchored
        other = ReminderInfo(noteId: "n", definition: "reminder:n@2027-03-16 10:00 anchorId=a2", startDate: "2027-03-16")
        other.startTime = "10:00"
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: anchored), ["BWrgXJlYsIgG"])
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: other), ["hJGs8el0seZ1"])

        // The end of a meeting, through the longhand.
        var meetingEnd = ReminderInfo(noteId: "n", definition: "reminder:n", notifyBefore: "end", startDate: "2027-03-16")
        meetingEnd.startTime = "10:00"
        meetingEnd.endTime = "11:30"
        meetingEnd.notifyBeforeStartMinutes = .off
        meetingEnd.notifyBeforeEndMinutes = .minutes(0)
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: meetingEnd), ["9MjwJ3tk1lDC"])
        // Without an end, there is no notification about it.
        meetingEnd.endTime = nil
        XCTAssertEqual(ReminderIdentity.candidateKeys(for: meetingEnd), [])
    }

    func testListsEveryWayToWriteALeadTime() {
        XCTAssertEqual(ReminderIdentity.leadCandidates(minutes: 0).map(\.serverText), ["0m"])
        XCTAssertEqual(ReminderIdentity.leadCandidates(minutes: 90).map(\.serverText), ["90m"])
        XCTAssertEqual(ReminderIdentity.leadCandidates(minutes: 1440).map(\.serverText), ["1440m", "1d"])
        XCTAssertEqual(ReminderIdentity.leadCandidates(minutes: 2910).map(\.serverText), ["2910m", "1d1470m", "2d30m"])
    }

    func testReadsTheItemsOfAShorthand() {
        typealias Items = ReminderIdentity.ShorthandItems
        let zero = ReminderDuration(days: 0, minutes: 0)
        XCTAssertEqual(ReminderIdentity.shorthandItems("2027-03-16 10:00 anchorId=a1"), Items(anchorId: "a1", notifyBeforeStart: zero, notifyBeforeEnd: nil))
        XCTAssertEqual(
            ReminderIdentity.shorthandItems("2027-03-16T10:00 -> 11:30 notifyBeforeEnd notifyBeforeStart=off"),
            Items(anchorId: nil, notifyBeforeStart: nil, notifyBeforeEnd: zero)
        )
        XCTAssertEqual(
            ReminderIdentity.shorthandItems("2026-12-14 9:00 → 2026-12-15 RRULE:FREQ=WEEKLY notifyInAdvance=24h foo=bar baz | a=b anchorId=x"),
            Items(anchorId: nil, notifyBeforeStart: ReminderDuration(days: 0, minutes: 1440), notifyBeforeEnd: nil)
        )
        XCTAssertEqual(ReminderIdentity.shorthandItems("2026-12-14\tnotifyBeforeEnd=1d\n"), Items(anchorId: nil, notifyBeforeStart: zero, notifyBeforeEnd: ReminderDuration(days: 1, minutes: 0)))
        XCTAssertNil(ReminderIdentity.shorthandItems("2026-12-14 notifyBeforeStart=5m notifyInAdvance=10m"), "the same item twice")
        XCTAssertNil(ReminderIdentity.shorthandItems("2026-12-14 09:00 snooze=5m 10:00"), "a time among the items")
        XCTAssertNil(ReminderIdentity.shorthandItems("2026-12-14 anchorId=has.dot"))
        XCTAssertNil(ReminderIdentity.shorthandItems("2026-12-14 notifyBeforeEnd=soon"))
        XCTAssertNil(ReminderIdentity.shorthandItems("tomorrow 09:00"))
        XCTAssertNil(ReminderIdentity.shorthandItems("2026-12-14 ->"))
    }

    // MARK: - The end of an event

    private func anchor(_ startDate: String, _ startTime: String? = nil, _ endDate: String? = nil, _ endTime: String? = nil) -> String? {
        ReminderIdentity.eventTimes(startDate: startDate, startTime: startTime, endDate: endDate, endTime: endTime).flatMap(ReminderIdentity.endAnchor)
    }

    func testFindsTheEndAnchor() {
        XCTAssertEqual(anchor("2027-03-16", "10:00", nil, "11:30"), "2027-03-16T11:30")
        XCTAssertEqual(anchor("2027-03-16", "22:00", nil, "1:00"), "2027-03-17T01:00", "an end time before the start is the next day")
        XCTAssertEqual(anchor("2027-03-16", "10:00", "2027-03-17"), "2027-03-18T00:00", "a timed event ends at the end of its end date")
        XCTAssertEqual(anchor("2027-03-10", nil, "2027-03-12"), "2027-03-12", "a whole-day event's last day")
        XCTAssertNil(anchor("2027-03-10", nil, "2027-03-10"), "a single whole day")
        XCTAssertNil(anchor("2027-03-10"))
        XCTAssertNil(anchor("2027-03-16", "10:00"))
        XCTAssertNil(anchor("2027-03-16", "10:00", nil, "10:00"), "an end at the start")
        XCTAssertNil(ReminderIdentity.eventTimes(startDate: "2027-03-16", startTime: nil, endDate: "2027-03-15", endTime: nil), "an end before the start")
        XCTAssertNil(ReminderIdentity.eventTimes(startDate: "2027-02-30", startTime: nil, endDate: nil, endTime: nil))
        XCTAssertNil(ReminderIdentity.eventTimes(startDate: "2027-03-16", startTime: "24:00", endDate: nil, endTime: nil))
        XCTAssertEqual(ReminderIdentity.eventTimes(startDate: "2028-02-29", startTime: "9:05", endDate: nil, endTime: nil)?.startText, "2028-02-29T09:05")
    }

    func testCountsDaysAsJavaScriptDoes() {
        XCTAssertEqual(ReminderIdentity.dayNumber(year: 1970, month: 1, day: 1), 0)
        XCTAssertEqual(ReminderIdentity.dayNumber(year: 2026, month: 12, day: 9), 20_796)
        XCTAssertEqual(ReminderIdentity.dayNumber(year: 1969, month: 12, day: 31), -1)
        XCTAssertEqual(ReminderIdentity.formatLocalDate(20_796), "2026-12-09")
        XCTAssertEqual(ReminderIdentity.formatLocalDate(-1), "1969-12-31")
        XCTAssertEqual(ReminderIdentity.formatLocalDateTime(20_796 * 1440 + 21 * 60 + 38, hasTime: true), "2026-12-09T21:38")
        XCTAssertEqual(ReminderIdentity.parseLocalTime("7:05"), 425)
        XCTAssertNil(ReminderIdentity.parseLocalTime("7:5"))
        XCTAssertNil(ReminderIdentity.parseLocalTime("07:60"))
        XCTAssertNil(ReminderIdentity.parseExistingDate("2026-13-01"))
        XCTAssertNil(ReminderIdentity.parseExistingDate("２026-12-09"))
    }

    // MARK: - Search results and options

    func testDecodesLeadTimesThatAreOff() throws {
        let json = #"{"noteId":"n","definition":"reminder:n","notifyBefore":"end","startDate":"2026-12-09","notifyBeforeStartMinutes":false,"notifyBeforeEndMinutes":30,"priority":"low"}"#
        let reminder = try JSONDecoder().decode(ReminderInfo.self, from: Data(json.utf8))
        XCTAssertEqual(reminder.notifyBeforeStartMinutes, .off)
        XCTAssertEqual(reminder.notifyBeforeEndMinutes, .minutes(30))
        XCTAssertEqual(reminder.leadMinutes, 30)
        XCTAssertEqual(reminder.priorityLevel, "low")
        XCTAssertNil(reminder.shorthandValue)
        XCTAssertThrowsError(try JSONDecoder().decode(ReminderInfo.self, from: Data(#"{"noteId":"n","definition":"d","startDate":"x","notifyBeforeEndMinutes":true}"#.utf8)))

        // A server before Trilium PR #13101: no edge, the start.
        let old = try JSONDecoder().decode(ReminderInfo.self, from: Data(#"{"noteId":"n","definition":"reminder:n@2026-12-09 x","startDate":"2026-12-09"}"#.utf8))
        XCTAssertFalse(old.isAboutEnd)
        XCTAssertEqual(old.priorityLevel, "medium")
        XCTAssertEqual(old.shorthandValue, "2026-12-09 x")
    }

    func testLonghandStartLearnsOfTheEndFromTheSameSearch() {
        let start = ReminderInfo(noteId: "n", definition: "reminder:n", notifyBefore: "start", startDate: "2026-12-09")
        let end = ReminderInfo(noteId: "n", definition: "reminder:n", notifyBefore: "end", startDate: "2026-12-09")
        let otherNote = ReminderInfo(noteId: "m", definition: "reminder:m", notifyBefore: "end", startDate: "2026-12-09")
        XCTAssertTrue(ReminderIdentity.hasEndNotification(start, among: [start, end]))
        XCTAssertFalse(ReminderIdentity.hasEndNotification(start, among: [start, otherNote]))
        let shorthand = ReminderInfo(noteId: "n", definition: "reminder:n@2026-12-09", notifyBefore: "start", startDate: "2026-12-09")
        XCTAssertFalse(ReminderIdentity.hasEndNotification(shorthand, among: [shorthand, end]))
    }

    func testIdsHashTheOptionsAsStored() throws {
        var options = NotificationOptions(values: ["reminderTimeZone": "Europe/Bucharest ", "reminderAllDayTime": ""])
        XCTAssertEqual(options.reminderTimeZone, "Europe/Bucharest")
        XCTAssertEqual(options.storedTimeZone, "Europe/Bucharest ")
        XCTAssertEqual(options.reminderAllDayTime, "09:00")
        XCTAssertEqual(options.storedAllDayTime, "")
        let decoded = try JSONDecoder().decode(NotificationOptions.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(decoded.storedTimeZone, "Europe/Bucharest ")

        // Changed on this device: what it wrote.
        options.reminderTimeZone = "Europe/Berlin"
        options.reminderAllDayTime = "08:00"
        XCTAssertEqual(options.storedTimeZone, "Europe/Berlin")
        XCTAssertEqual(options.storedAllDayTime, "08:00")

        // Options kept by an older build: the read values.
        let old = try JSONDecoder().decode(NotificationOptions.self, from: Data(#"{"soundEnabled":true,"disabledCategories":[],"reminderTimeZone":"UTC","reminderAllDayTime":"10:00","reminderDefaultSnooze":"10m"}"#.utf8))
        XCTAssertEqual(old.storedTimeZone, "UTC")
        XCTAssertEqual(old.storedAllDayTime, "10:00")

        // A whole-day reminder hashes the all-day time; a timed one doesn't.
        let bucharest = NotificationOptions(values: ["reminderTimeZone": "Europe/Bucharest", "reminderAllDayTime": "09:00"])
        XCTAssertEqual(
            ReminderIdentity.notificationIds(noteId: "johnSmith001", keys: ["Ti1BW4YRgX2k"], occurrenceTag: "20261214", options: bucharest),
            ["trilium:reminders:9Q0Bszs1Ibp6oKWmpdgj"]
        )
        XCTAssertEqual(
            ReminderIdentity.notificationIds(noteId: "johnSmith001", keys: ["Ti1BW4YRgX2k"], occurrenceTag: "20261214T0900", options: bucharest),
            ["trilium:reminders:LqsYCpX8a1kYYuwOgOao"]
        )
    }

    // MARK: - Answers that wait

    @MainActor
    func testQueuedAnswersFindTheirCardByIdOrByKey() {
        let startId = "trilium:reminders:BLV3KNthUpAgyXYHh3mX"
        let startCard = generation(startId, raisedAt: "2026-12-09 19:38:00.000Z", tag: "trilium:reminders:5xoGSdjpyw4u:20261209T2138")
        let byKey = ReminderAnswerQueue.Entry(
            profileId: "p", noteId: "a67axFRB64BQ", ref: nil, keys: ["5xoGSdjpyw4u"], occurrenceTag: "20261209T2138",
            action: .dismiss, duration: nil
        )
        XCTAssertTrue(byKey.canMatch)
        XCTAssertEqual(ReminderBannerActions.match(for: byKey, in: [startCard], options: bucharest), .card(startCard.ref))
        XCTAssertEqual(ReminderBannerActions.match(for: byKey, in: [startCard], options: NotificationOptions(values: ["reminderTimeZone": "UTC"])), .none,
                       "ids are computed with the server's current zone")

        let bound = ReminderAnswerQueue.Entry(
            profileId: "p", noteId: "a67axFRB64BQ", ref: nil, cardIds: [startId], occurrenceTag: "20261209T2138",
            action: .snooze, duration: "5m"
        )
        XCTAssertEqual(ReminderBannerActions.match(for: bound, in: [startCard], options: NotificationOptions()), .card(startCard.ref))

        // The zone changed since the server named the card: the id computed from the key finds it.
        let renamed = ReminderAnswerQueue.Entry(
            profileId: "p", noteId: "a67axFRB64BQ", ref: nil, cardIds: ["trilium:reminders:OLD"], keys: ["5xoGSdjpyw4u"],
            occurrenceTag: "20261209T2138", action: .dismiss, duration: nil
        )
        XCTAssertEqual(ReminderBannerActions.match(for: renamed, in: [startCard], options: bucharest), .card(startCard.ref))

        let old = ReminderAnswerQueue.Entry(profileId: "p", noteId: "a67axFRB64BQ", ref: nil, action: .dismiss, duration: nil)
        XCTAssertFalse(old.canMatch)
        XCTAssertEqual(ReminderBannerActions.match(for: old, in: [startCard], options: bucharest), .none)
    }
}
