import XCTest
@testable import Trinote

final class TriliumAttributeCatalogTests: XCTestCase {

    func testBundledCatalogHasTheBuiltinsAndTheirKinds() throws {
        let catalog = TriliumAttributeCatalog.shared
        let viewType = try XCTUnwrap(catalog.builtin(.label, "viewType"))
        XCTAssertEqual(viewType.valueType, .select)
        XCTAssertTrue(viewType.selectOptions.contains("board"))
        XCTAssertEqual(catalog.builtin(.label, "color")?.valueType, .color)
        XCTAssertEqual(catalog.builtin(.label, "archived")?.valueType, .boolean)
        XCTAssertEqual(catalog.builtin(.relation, "shareJs")?.isDangerous, true)
        XCTAssertEqual(catalog.builtin(.relation, "template")?.isDangerous, false)
        XCTAssertNil(catalog.builtin(.label, "myOwnLabel"))
        // `template` is both a label and a relation, each with its own explanation.
        XCTAssertNotEqual(catalog.help(.label, "template"), catalog.help(.relation, "template"))
        XCTAssertNotNil(catalog.help(.label, "archived"))
    }

    func testHelpIsConvertedToInlineMarkdown() throws {
        let run = try XCTUnwrap(TriliumAttributeCatalog.shared.help(.label, "run"))
        XCTAssertFalse(run.contains("<"))
        XCTAssertTrue(run.contains("\n• "))
        XCTAssertTrue(run.contains("`runAtHour`"))
        let attributed = try XCTUnwrap(TriliumAttributeCatalog.shared.attributedHelp(.label, "run"))
        XCTAssertFalse(String(attributed.characters).contains("`"))
    }

    func testLanguageFallsBackToEnglishPerExplanation() {
        let data = Data("""
        {"attributes": [{"type": "label", "name": "a"}, {"type": "label", "name": "b"}],
         "help": {"en": {"label:a": "A in English", "label:b": "B in English"}, "de": {"label:a": "A auf Deutsch"}}}
        """.utf8)
        let german = TriliumAttributeCatalog(data: data, languages: ["de-DE"])
        XCTAssertEqual(german.help(.label, "a"), "A auf Deutsch")
        XCTAssertEqual(german.help(.label, "b"), "B in English")
        let hungarian = TriliumAttributeCatalog(data: data, languages: ["hu", "de"])
        XCTAssertEqual(hungarian.help(.label, "a"), "A auf Deutsch")
        let other = TriliumAttributeCatalog(data: data, languages: ["ja"])
        XCTAssertEqual(other.help(.label, "a"), "A in English")
    }

    /// The two Chinese scripts have explanations of their own.
    func testChineseExplanationsFollowTheScript() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "TriliumAttributeCatalog", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let help = try ["zh-Hans", "zh-Hant", "en"].map {
            try XCTUnwrap(TriliumAttributeCatalog(data: data, languages: [$0]).help(.label, "archived"))
        }
        XCTAssertEqual(Set(help).count, 3)
    }

    /// Names that came with Trilium v0.109.
    func testTaskAndReminderLabelsAreBuiltIn() {
        let catalog = TriliumAttributeCatalog.shared
        XCTAssertEqual(catalog.builtin(.label, "dueDate")?.valueType, .date)
        XCTAssertEqual(catalog.builtin(.label, "taskCompletedDate")?.valueType, .datetime)
        XCTAssertEqual(catalog.builtin(.label, "alwaysLight")?.valueType, .boolean)
        XCTAssertEqual(catalog.builtin(.label, "viewType")?.selectOptions.contains("tasks"), true)
        XCTAssertNotNil(catalog.builtin(.label, "due"))
        XCTAssertNotNil(catalog.builtin(.label, "reminder"))
    }

    func testSuggestionsPutPrefixMatchesFirstAndSkipAutoLinks() {
        let catalog = TriliumAttributeCatalog.shared
        let sorted = catalog.suggestions(.label, matching: "sort").map(\.name)
        XCTAssertEqual(Array(sorted.prefix(5)), ["sortDirection", "sorted", "sortFoldersFirst", "sortLocale", "sortNatural"])
        XCTAssertFalse(catalog.suggestions(.relation, matching: "").contains { $0.name == "internalLink" })
        XCTAssertFalse(catalog.suggestions(.label, matching: "").contains { $0.name == "internalBookmark" })
        XCTAssertTrue(catalog.suggestions(.label, matching: "").allSatisfy { $0.type == .label })
        // A word from the explanation finds the attribute too.
        XCTAssertTrue(catalog.suggestions(.label, matching: "search results").contains { $0.name == "archived" })
    }
}
