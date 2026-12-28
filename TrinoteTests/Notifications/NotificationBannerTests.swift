import UserNotifications
import XCTest
@testable import Trinote

/// Banners for new notifications (`NotificationAlertCenter`) and reminders set up on the device
/// (`ReminderScheduler`), both for Trilium sync 42.
final class NotificationBannerTests: XCTestCase {
    private let raised = Date(timeIntervalSince1970: 1_796_817_600)   // 2026-12-09 12:00:00 UTC

    private func card(state: String = "pending", level: String = "medium", category: String = "general",
                      noteId: String? = "a") -> TriliumNotificationItem {
        TriliumNotificationItem(
            notificationId: "g1", id: "n1", raisedAt: "2026-12-09 12:00:00.000Z",
            category: category, type: "standard", attentionLevel: level, state: state, noteId: noteId
        )
    }

    // MARK: - Which cards get a banner

    func testAnnouncesNewMediumAndHighCardsFoundLive() {
        func announce(_ item: TriliumNotificationItem, after seconds: TimeInterval, _ discovery: NotificationAlertCenter.Discovery = .live,
                      disabled: [String] = []) -> Bool {
            NotificationAlertCenter.shouldAnnounce(item, discovery: discovery, now: raised.addingTimeInterval(seconds), disabledCategories: disabled)
        }
        XCTAssertTrue(announce(card(), after: 5 * 60))
        XCTAssertTrue(announce(card(level: "high"), after: 9 * 60))
        XCTAssertFalse(announce(card(), after: 11 * 60), "older than ten minutes when found live")
        XCTAssertTrue(announce(card(), after: -30), "a server clock a little ahead")
        XCTAssertFalse(announce(card(), after: -120))
        XCTAssertFalse(announce(card(level: "low"), after: 60))
        XCTAssertFalse(announce(card(state: "seen"), after: 60))
        XCTAssertFalse(announce(card(state: "read"), after: 60))
        XCTAssertFalse(announce(card(category: "security"), after: 60, disabled: ["security"]))
    }

    func testBackgroundRefreshAnnouncesHighCardsOfTheLastDay() {
        func announce(_ level: String, after hours: Double) -> Bool {
            NotificationAlertCenter.shouldAnnounce(card(level: level), discovery: .background, now: raised.addingTimeInterval(hours * 3600))
        }
        XCTAssertTrue(announce("high", after: 5))
        XCTAssertTrue(announce("high", after: 22.9))
        XCTAssertFalse(announce("high", after: 24))
        XCTAssertFalse(announce("medium", after: 5))
        XCTAssertTrue(announce("medium", after: 0.1))
    }

    func testSkipsAReminderCardTheDeviceAlreadyRang() {
        var reminderCard = card()
        reminderCard.tag = "trilium:reminders:5xoGSdjpyw4u:20261209T2138"
        func rang(_ item: TriliumNotificationItem, _ rung: [(noteId: String, keys: Set<String>, occurrence: String, after: TimeInterval)]) -> Bool {
            NotificationAlertCenter.reminderAlreadyRang(item, rung: rung.map {
                NotificationAlertCenter.LocalReminder(noteId: $0.noteId, keys: $0.keys, occurrenceTag: $0.occurrence, date: raised.addingTimeInterval($0.after))
            })
        }
        let start: Set<String> = ["5xoGSdjpyw4u"]
        XCTAssertTrue(rang(reminderCard, [("a", start, "20261209T2138", 120)]))
        XCTAssertTrue(rang(reminderCard, [("b", start, "20261209T2138", 0), ("a", ["x", "5xoGSdjpyw4u"], "20261209T2138", -170)]))
        XCTAssertFalse(rang(reminderCard, [("a", start, "20261209T2138", 4 * 60)]), "a card back from a snooze made elsewhere")
        XCTAssertFalse(rang(reminderCard, [("a", ["Q068ABu6PyJn"], "20261209T2138", 0)]), "the alarm about the end of the same event")
        XCTAssertFalse(rang(reminderCard, [("a", start, "20261216T2138", 0)]), "another occurrence")
        XCTAssertFalse(rang(reminderCard, [("b", start, "20261209T2138", 0)]))
        XCTAssertFalse(rang(card(), [("a", start, "20261209T2138", 0)]), "a card without a reminder tag")
        let named = NotificationAlertCenter.LocalReminder(noteId: "a", keys: [], occurrenceTag: "20261209T2138", date: raised, cardIds: [reminderCard.id])
        XCTAssertTrue(NotificationAlertCenter.reminderAlreadyRang(reminderCard, rung: [named]), "the id the server gave")
        var withoutNote = reminderCard
        withoutNote.noteId = nil
        XCTAssertFalse(rang(withoutNote, [("a", start, "20261209T2138", 0)]))
    }

    /// iOS drops a banner from the delivered list once it's tapped, answered or cleared: every alarm set up is
    /// remembered instead, so the server's card for it doesn't get a second banner.
    @MainActor
    func testRemembersTheAlarmsItSetUp() throws {
        let suite = "NotificationBannerTests.alarms"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let alerts = NotificationAlertCenter(defaults: defaults)
        typealias Key = NotificationAlertCenter.InfoKey
        let info: [String: String] = [Key.profileId: "p", Key.noteId: "a", Key.keys: "5xoGSdjpyw4u,Q068ABu6PyJn", Key.occurrenceTag: "20261209T2138"]
        let alarm = try XCTUnwrap(NotificationAlertCenter.LocalReminder(info: info, date: raised))
        let later = try XCTUnwrap(NotificationAlertCenter.LocalReminder(info: info, date: raised.addingTimeInterval(3600)))

        alerts.recordAlarm(identifier: "reminder.p.1", reminder: alarm, profileId: "p", now: raised.addingTimeInterval(-600))
        alerts.recordAlarm(identifier: "reminder.p.2", reminder: later, profileId: "p", now: raised.addingTimeInterval(-600))
        XCTAssertEqual(alerts.setUpAlarms(profileId: "p", now: raised.addingTimeInterval(60)).map(\.reminder), [alarm, later])
        XCTAssertEqual(alerts.setUpAlarms(profileId: "other", now: raised), [])
        XCTAssertEqual(alerts.setUpAlarms(profileId: "p", now: raised.addingTimeInterval(24.5 * 3600)).map(\.identifier), ["reminder.p.2"],
                       "kept until a day past its time")

        alerts.forgetAlarms(identifiers: ["reminder.p.2"], profileId: "p", now: raised)
        XCTAssertEqual(alerts.setUpAlarms(profileId: "p", now: raised).map(\.identifier), ["reminder.p.1"], "taken away before it rang")
        alerts.recordAlarm(identifier: "reminder.p.1", reminder: later, profileId: "p", now: raised)
        XCTAssertEqual(alerts.setUpAlarms(profileId: "p", now: raised).map(\.reminder), [later], "set up again at another time")

        var reminderCard = card()
        reminderCard.tag = "trilium:reminders:5xoGSdjpyw4u:20261209T2138"
        XCTAssertFalse(NotificationAlertCenter.reminderAlreadyRang(reminderCard, rung: alerts.setUpAlarms(profileId: "p", now: raised).map(\.reminder)))
        alerts.recordAlarm(identifier: "reminder.p.3", reminder: alarm, profileId: "p", now: raised)
        XCTAssertTrue(NotificationAlertCenter.reminderAlreadyRang(reminderCard, rung: alerts.setUpAlarms(profileId: "p", now: raised).map(\.reminder)))
    }

    // MARK: - Banner content

    func testCardBannerCarriesWhatATapAndAnAnswerNeed() {
        var item = card(level: "high")
        item.link = "#root/a"
        item.handler = TriliumNotificationConstants.reminderHandler
        item.tag = "trilium:reminders:5xoGSdjpyw4u:20261209T2138:0mxgj4tts"
        let content = NotificationAlertCenter.content(
            for: item,
            text: NotificationText(title: "Call Anna", description: "Today", isPrivateTextHidden: false),
            profileId: "p1",
            soundEnabled: false
        )
        XCTAssertEqual(content.title, "Call Anna")
        XCTAssertEqual(content.body, "Today")
        XCTAssertNil(content.sound)
        XCTAssertEqual(content.categoryIdentifier, NotificationAlertCenter.reminderCategoryId)
        let info = NotificationAlertCenter.stringInfo(content.userInfo)
        XCTAssertEqual(NotificationAlertCenter.ref(from: info), item.ref)
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.noteId], "a")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.link], "#root/a")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.isReminderCard], "true")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.keys], "5xoGSdjpyw4u")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.occurrenceTag], "20261209T2138")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.priority], "high")
        XCTAssertEqual(NotificationAlertCenter.cardIdentifier(profileId: "p1", notificationId: "g1"), "card.p1.g1")

        let plain = NotificationAlertCenter.content(
            for: card(), text: NotificationText(title: "T", description: nil, isPrivateTextHidden: false),
            profileId: "p1", soundEnabled: true
        )
        XCTAssertEqual(plain.categoryIdentifier, NotificationAlertCenter.cardCategoryId)
        XCTAssertNotNil(plain.sound)
        XCTAssertNil(NotificationAlertCenter.stringInfo(plain.userInfo)[NotificationAlertCenter.InfoKey.isReminderCard])
        XCTAssertNil(NotificationAlertCenter.stringInfo(plain.userInfo)[NotificationAlertCenter.InfoKey.keys])
    }

    func testReadsBannerInfo() {
        XCTAssertEqual(NotificationAlertCenter.stringInfo(["a": "x", "b": true, "c": 3, 4: "y"]), ["a": "x", "b": "true"])
        XCTAssertNil(NotificationAlertCenter.ref(from: [NotificationAlertCenter.InfoKey.cardId: "n1"]))
    }

    // MARK: - Reminders set up on the device

    private func occurrence(date: String = "2026-12-10", time: String? = "08:30", notifyDate: String = "2026-12-10",
                            notifyTime: String = "08:15") -> ReminderOccurrenceInfo {
        ReminderOccurrenceInfo(date: date, time: time, notifyDate: notifyDate, notifyTime: notifyTime, isDismissed: false)
    }

    func testSearchesFromTodayInTheReminderZone() throws {
        let lateSaturdayUTC = Date(timeIntervalSince1970: 1_774_740_600)   // 2026-03-28 23:30 UTC
        XCTAssertEqual(ReminderScheduler.searchRange(from: lateSaturdayUTC, timeZone: try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))),
                       "2026-03-29 -> 2026-04-12")
        XCTAssertEqual(ReminderScheduler.searchRange(from: lateSaturdayUTC, timeZone: try XCTUnwrap(TimeZone(identifier: "UTC"))),
                       "2026-03-28 -> 2026-04-11")
        let lateWednesdayUTC = Date(timeIntervalSince1970: 1_796_859_000)  // 2026-12-09 23:30 UTC
        XCTAssertEqual(ReminderScheduler.searchRange(from: lateWednesdayUTC, timeZone: try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))),
                       "2026-12-10 -> 2026-12-24")
    }

    /// The day summer time starts: the reminder rings at 08:00 on the reminder zone's clock, whatever the device's
    /// zone is.
    func testRingsAtTheWallClockOfTheReminderZone() throws {
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let components = try XCTUnwrap(ReminderScheduler.triggerComponents(
            for: occurrence(date: "2026-03-29", time: "08:00", notifyDate: "2026-03-29", notifyTime: "08:00"),
            timeZone: berlin
        ))
        XCTAssertEqual(components.timeZone, berlin)
        XCTAssertEqual([components.year, components.month, components.day, components.hour, components.minute], [2026, 3, 29, 8, 0])
        XCTAssertEqual(components.calendar?.date(from: components), Date(timeIntervalSince1970: 1_774_764_000))  // 06:00 UTC

        XCTAssertNil(ReminderScheduler.triggerComponents(for: occurrence(notifyTime: "soon"), timeZone: berlin))
        XCTAssertNil(ReminderScheduler.triggerComponents(for: occurrence(notifyDate: "2026-12"), timeZone: berlin))
    }

    func testIdentifiesEachNotificationOfAnOccurrence() {
        var start = ReminderInfo(noteId: "abc", definition: "reminder:abc", notifyBefore: "start", startDate: "2026-12-10")
        start.notifyBeforeStartMinutes = .minutes(15)
        var end = ReminderInfo(noteId: "abc", definition: "reminder:abc", notifyBefore: "end", startDate: "2026-12-10")
        end.notifyBeforeStartMinutes = .off
        end.notifyBeforeEndMinutes = .minutes(5)
        var otherLead = start
        otherLead.notifyBeforeStartMinutes = .minutes(30)
        XCTAssertEqual(
            ReminderScheduler.identifier(profileId: "p1", reminder: start, occurrence: occurrence()),
            "reminder.p1.reminder:abc.2026-12-10T08:30.start.15m"
        )
        XCTAssertEqual(
            ReminderScheduler.identifier(profileId: "p1", reminder: end, occurrence: occurrence()),
            "reminder.p1.reminder:abc.2026-12-10T08:30.end.5m"
        )
        XCTAssertNotEqual(
            ReminderScheduler.identifier(profileId: "p1", reminder: otherLead, occurrence: occurrence()),
            ReminderScheduler.identifier(profileId: "p1", reminder: start, occurrence: occurrence())
        )
        let allDay = ReminderInfo(noteId: "abc", definition: "reminder:abc@x", startDate: "2026-12-10")
        XCTAssertEqual(
            ReminderScheduler.identifier(profileId: "p1", reminder: allDay, occurrence: occurrence(time: nil)),
            "reminder.p1.reminder:abc@x.2026-12-10Tallday.start.0m"
        )
        let snooze = ReminderScheduler.snoozeIdentifier(profileId: "p1")
        XCTAssertTrue(snooze.hasPrefix(ReminderScheduler.identifierPrefix(profileId: "p1") + "snoozed."))
        XCTAssertNotEqual(snooze, ReminderScheduler.snoozeIdentifier(profileId: "p1"))
    }

    func testReminderBannerHidesAProtectedNotesTitle() throws {
        var reminder = ReminderInfo(noteId: "a", definition: "reminder:a", startDate: "2026-12-10")
        reminder.startTime = "08:30"
        reminder.snoozeMinutes = 1500
        reminder.askForReschedule = true
        var options = NotificationOptions()
        options.soundEnabled = false

        let open = ReminderScheduler.content(
            for: reminder, occurrence: occurrence(), hasEndNotification: false, profileId: "p1", options: options,
            note: NotificationNoteInfo(title: "Groceries", isProtected: false)
        )
        XCTAssertEqual(open.title, "Groceries")
        XCTAssertEqual(open.body, "Scheduled for \(ReminderScheduler.localText(minutes(2026, 12, 10, 8, 30), hasTime: true)).")
        XCTAssertNil(open.sound)
        XCTAssertEqual(open.interruptionLevel, .active)
        XCTAssertEqual(open.categoryIdentifier, NotificationAlertCenter.reminderRescheduleCategoryId)
        let info = NotificationAlertCenter.stringInfo(open.userInfo)
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.kind], NotificationAlertCenter.Kind.reminder)
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.definition], "reminder:a")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.occurrence], "2026-12-10 08:15")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.occurrenceTag], "20261210T0830")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.keys], ReminderIdentity.candidateKeys(for: reminder).joined(separator: ","))
        XCTAssertNil(info[NotificationAlertCenter.InfoKey.priority])
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.snooze], "1d60m")
        XCTAssertEqual(info[NotificationAlertCenter.InfoKey.asksForReschedule], "true")

        reminder.description = "Milk"
        reminder.askForReschedule = nil
        let locked = ReminderScheduler.content(
            for: reminder, occurrence: occurrence(), hasEndNotification: false, profileId: "p1", options: NotificationOptions(),
            note: NotificationNoteInfo(title: "Diary", isProtected: true)
        )
        XCTAssertEqual(locked.title, "Reminder")
        XCTAssertEqual(locked.body, "Milk")
        XCTAssertNotNil(locked.sound)
        XCTAssertEqual(locked.categoryIdentifier, NotificationAlertCenter.reminderCategoryId)
    }

    func testLowPriorityRemindersArriveQuietly() {
        var reminder = ReminderInfo(noteId: "a", definition: "reminder:a", startDate: "2026-12-10")
        reminder.priority = "low"
        let quiet = ReminderScheduler.content(
            for: reminder, occurrence: occurrence(), hasEndNotification: false, profileId: "p1", options: NotificationOptions(), note: nil
        )
        XCTAssertEqual(quiet.interruptionLevel, .passive)
        XCTAssertNil(quiet.sound)
        XCTAssertEqual(NotificationAlertCenter.stringInfo(quiet.userInfo)[NotificationAlertCenter.InfoKey.priority], "low")

        reminder.priority = "high"
        let loud = ReminderScheduler.content(
            for: reminder, occurrence: occurrence(), hasEndNotification: false, profileId: "p1", options: NotificationOptions(), note: nil
        )
        XCTAssertEqual(loud.interruptionLevel, .active)
        XCTAssertNotNil(loud.sound)

        // A snooze ring keeps the priority.
        let ring = UNMutableNotificationContent()
        ReminderScheduler.applyPriority("low", soundEnabled: true, to: ring)
        XCTAssertEqual(ring.interruptionLevel, .passive)
        XCTAssertNil(ring.sound)
    }

    /// Trilium's texts: "Scheduled for" a start-only reminder; "Starts at" and "Ends at" for one that also notifies
    /// about the end, with the description on the next line; "on" and the last day for a whole-day event.
    func testDefaultTextsFollowTrilium() {
        var start = ReminderInfo(noteId: "a", definition: "reminder:a@2026-12-09 21:38 -> 21:48 notifyBeforeEnd=5m | Weekly planning", notifyBefore: "start", startDate: "2026-12-09")
        start.startTime = "21:38"
        start.endTime = "21:48"
        start.description = "Weekly planning"
        start.notifyBeforeEndMinutes = .minutes(5)
        var end = start
        end.notifyBefore = "end"
        let meeting = occurrence(date: "2026-12-09", time: "21:38", notifyDate: "2026-12-09", notifyTime: "21:43")
        let startText = ReminderScheduler.localText(minutes(2026, 12, 9, 21, 38), hasTime: true)
        let endText = ReminderScheduler.localText(minutes(2026, 12, 9, 21, 48), hasTime: true)

        XCTAssertTrue(ReminderIdentity.hasEndNotification(start, among: [start]))
        XCTAssertEqual(ReminderScheduler.body(for: start, occurrence: meeting, hasEndNotification: true), "Starts at \(startText).\nWeekly planning")
        XCTAssertEqual(ReminderScheduler.body(for: end, occurrence: meeting, hasEndNotification: true), "Ends at \(endText).\nWeekly planning")
        var plain = start
        plain.description = nil
        XCTAssertEqual(ReminderScheduler.body(for: plain, occurrence: meeting, hasEndNotification: true), "Starts at \(startText).")
        XCTAssertEqual(ReminderScheduler.body(for: plain, occurrence: meeting, hasEndNotification: false), "Scheduled for \(startText).")
        XCTAssertEqual(ReminderScheduler.body(for: start, occurrence: meeting, hasEndNotification: false), "Weekly planning")

        // A trip from 10 to 12 March: the end is its last day.
        var trip = ReminderInfo(noteId: "a", definition: "reminder:a", notifyBefore: "end", startDate: "2027-03-10")
        trip.endDate = "2027-03-12"
        let tripDay = occurrence(date: "2027-03-10", time: nil, notifyDate: "2027-03-12", notifyTime: "09:00")
        XCTAssertEqual(ReminderScheduler.body(for: trip, occurrence: tripDay, hasEndNotification: true),
                       "Ends on \(ReminderScheduler.localText(minutes(2027, 3, 12), hasTime: false)).")
        trip.notifyBefore = "start"
        XCTAssertEqual(ReminderScheduler.body(for: trip, occurrence: tripDay, hasEndNotification: true),
                       "Starts on \(ReminderScheduler.localText(minutes(2027, 3, 10), hasTime: false)).")
    }

    func testADueDateLeadsWithItsDate() {
        var task = ReminderInfo(noteId: "a", definition: "due:a", startDate: "2026-12-25")
        task.reminderClass = "due"
        let occurrence = ReminderOccurrenceInfo(date: "2026-12-25", time: nil, notifyDate: "2026-12-25", notifyTime: "09:00", isDismissed: false)
        let date = ReminderScheduler.localText(ReminderIdentity.localMinutes(date: "2026-12-25", time: nil)!, hasTime: false)
        XCTAssertEqual(ReminderScheduler.body(for: task, occurrence: occurrence, hasEndNotification: false), "Due on \(date).")
        task.description = "Bring the papers"
        XCTAssertEqual(ReminderScheduler.body(for: task, occurrence: occurrence, hasEndNotification: false), "Due on \(date).\nBring the papers")
    }

    func testDueDateCardsAreReminderCards() {
        var due = card()
        due.handler = "trilium:reminders:due"
        XCTAssertTrue(due.isReminderCard)
        due.handler = "trilium:reminders-other"
        XCTAssertFalse(due.isReminderCard)
    }

    func testWritesWallClockTimesInTheDevicesLanguage() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(ReminderScheduler.localText(minutes(2027, 3, 12), hasTime: false, locale: english), "Mar 12, 2027")
        let timed = ReminderScheduler.localText(minutes(2026, 12, 9, 21, 38), hasTime: true, locale: english)
        XCTAssertTrue(timed.hasPrefix("Dec 9, 2026"), timed)
        XCTAssertTrue(timed.contains("9:38"), timed)
    }

    private func minutes(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Int {
        ReminderIdentity.dayNumber(year: year, month: month, day: day) * ReminderIdentity.minutesPerDay + hour * 60 + minute
    }
}
