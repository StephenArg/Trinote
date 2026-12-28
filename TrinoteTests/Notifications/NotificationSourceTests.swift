import XCTest
@testable import Trinote

/// Who raised a card, the note its link names, and Trilium's synced notification options.
final class NotificationSourceTests: XCTestCase {

    // MARK: - Links

    func testReadsTheNoteOfAnInAppLink() {
        XCTAssertEqual(NotificationSource.noteId(fromLink: "#root/abc/def"), "def")
        XCTAssertEqual(NotificationSource.noteId(fromLink: "#root/abc/def?ntxId=x1&viewMode=default"), "def")
        XCTAssertEqual(NotificationSource.noteId(fromLink: "#def"), "def")
        XCTAssertEqual(NotificationSource.noteId(fromLink: "  #root/_hidden/_help_x  "), "_help_x")
        XCTAssertNil(NotificationSource.noteId(fromLink: "https://example.com/#abc"))
        XCTAssertNil(NotificationSource.noteId(fromLink: "mailto:a@example.com"))
        XCTAssertNil(NotificationSource.noteId(fromLink: "#"))
    }

    // MARK: - Sources

    func testNamesWhoRaisedACard() {
        let titles = ["abc": "Nightly backup"]
        func line(_ producer: String?, _ token: String? = nil) -> String? {
            NotificationSource.line(producer: producer, etapiTokenName: token) { titles[$0] }
        }
        XCTAssertEqual(line("script:abc"), "From the script Nightly backup")
        XCTAssertEqual(line("script:zzz"), "From the script zzz")
        XCTAssertEqual(line("client"), "From a frontend script")
        XCTAssertEqual(line("etapi:tok1", "Home Assistant"), "Via ETAPI: Home Assistant")
        XCTAssertEqual(line("etapi"), "Via ETAPI")
        XCTAssertNil(line("trilium:reminders"))
        XCTAssertNil(line(nil))
        XCTAssertNil(NotificationSource.scriptNoteId(producer: "script:"))
        XCTAssertEqual(NotificationSource.scriptNoteId(producer: "script:abc"), "abc")
    }

    func testDailyLimitNotices() {
        let titles = ["abc": "Nightly backup"]
        XCTAssertEqual(
            NotificationSource.budgetNotice(producer: "script:abc") { titles[$0] },
            "The script Nightly backup reached its daily limit of notifications, so its new ones are dropped for now."
        )
        XCTAssertTrue(NotificationSource.budgetNotice(producer: "client") { _ in nil }.hasPrefix("A frontend script"))
        XCTAssertTrue(NotificationSource.budgetNotice(producer: "etapi:tok") { _ in nil }.hasPrefix("An ETAPI client"))
    }

    // MARK: - Options

    func testReadsTheServersOptions() {
        let options = NotificationOptions(values: [
            NotificationOptions.soundEnabledName: "false",
            NotificationOptions.disabledCategoriesName: #"["security","softwareUpdate"]"#,
            NotificationOptions.reminderTimeZoneName: " Europe/Berlin ",
            NotificationOptions.reminderAllDayTimeName: "",
            NotificationOptions.reminderDefaultSnoozeName: "1h",
        ])
        XCTAssertFalse(options.soundEnabled)
        XCTAssertEqual(options.disabledCategories, ["security", "softwareUpdate"])
        XCTAssertEqual(options.reminderTimeZone, "Europe/Berlin")
        XCTAssertEqual(options.timeZone, TimeZone(identifier: "Europe/Berlin"))
        XCTAssertEqual(options.reminderAllDayTime, "09:00", "Trilium's default for an empty value")
        XCTAssertEqual(options.reminderDefaultSnooze, "1h")

        let defaults = NotificationOptions(values: [:])
        XCTAssertTrue(defaults.soundEnabled)
        XCTAssertEqual(defaults.disabledCategories, [])
        XCTAssertNil(defaults.timeZone, "no zone until a device sets one")
        XCTAssertEqual(defaults.reminderDefaultSnooze, "10m")
        XCTAssertEqual(defaults.hasDefaultSnooze, false, "Trilium v0.109 has no such option")
        XCTAssertEqual(options.hasDefaultSnooze, true)
        XCTAssertEqual(TriliumNotificationConstants.categories(isV0109: true), ["general", "reminder", "security"])

        XCTAssertNil(NotificationOptions(values: [NotificationOptions.reminderTimeZoneName: "Mars/Olympus"]).timeZone)
        XCTAssertEqual(NotificationOptions.categories(fromJSON: "not json"), [])
        XCTAssertEqual(NotificationOptions.categoriesJSON(["reminder"]), #"["reminder"]"#)
        XCTAssertEqual(NotificationOptions.categories(fromJSON: NotificationOptions.categoriesJSON(["general", "reminder"])), ["general", "reminder"])
    }

    func testKeepsTheOptionsPerServer() throws {
        let name = "NotificationSourceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var options = NotificationOptions()
        options.reminderTimeZone = "Asia/Tokyo"
        options.save(profileId: "p1", defaults: defaults)
        XCTAssertEqual(NotificationOptions.cached(profileId: "p1", defaults: defaults).reminderTimeZone, "Asia/Tokyo")
        XCTAssertEqual(NotificationOptions.cached(profileId: "p2", defaults: defaults), NotificationOptions())
        NotificationOptions.forget(profileId: "p1", defaults: defaults)
        XCTAssertEqual(NotificationOptions.cached(profileId: "p1", defaults: defaults), NotificationOptions())
    }
}
