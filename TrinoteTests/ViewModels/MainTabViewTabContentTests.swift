import SwiftUI
import XCTest
@testable import Trinote

/// Every tab in the iPhone bar keeps its screen. SwiftUI's TabView left a tab as an empty placeholder (a black Search
/// tab) when the bar started in the default order and then switched to the saved one, and when the bar gained and
/// then lost its More tab while running.
@MainActor
final class MainTabViewTabContentTests: XCTestCase {
    private let key = MainTabPreferences.shownTabsKey
    private var savedTabs: String?
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        savedTabs = UserDefaults.standard.string(forKey: key)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        if let savedTabs {
            UserDefaults.standard.set(savedTabs, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try await super.tearDown()
    }

    /// Shows the tab bar in a window; the tab view is UIKit's tab bar controller underneath.
    private func showTabBar() async throws -> UITabBarController {
        for _ in 0..<100 where !PersistenceManager.isInitialized {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try XCTSkipUnless(PersistenceManager.isInitialized, "the test host hasn't created the shared store")
        let appState = AppState()
        appState.activeProfile = ServerProfile(id: "tab-content-test-server", name: "Test", baseURL: "https://example.invalid")
        appState.isAuthenticated = true
        appState.isLoading = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let host = UIHostingController(rootView: MainTabView()
            .environment(appState)
            .modelContainer(PersistenceManager.shared.container))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        try await Task.sleep(nanoseconds: 1_500_000_000)
        return try currentTabBar()
    }

    /// The tab bar on screen now: gaining or losing the More tab builds a new one.
    private func currentTabBar() throws -> UITabBarController {
        let root = try XCTUnwrap(window?.rootViewController)
        return try XCTUnwrap(Self.tabBarController(in: root))
    }

    private static func tabBarController(in viewController: UIViewController) -> UITabBarController? {
        if let tabs = viewController as? UITabBarController { return tabs }
        for child in viewController.children {
            if let found = tabBarController(in: child) { return found }
        }
        return nil
    }

    /// Selects the tab titled `title` and checks it shows a hosted screen, not an empty placeholder.
    private func assertTabHasContent(_ title: String, in tabs: UITabBarController, file: StaticString = #filePath, line: UInt = #line) async throws {
        let tab = try XCTUnwrap(tabs.tabs.first { $0.title == title }, file: file, line: line)
        tabs.selectedTab = tab
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let selected = try XCTUnwrap(tabs.selectedViewController, file: file, line: line)
        XCTAssertFalse(
            selected.children.isEmpty && selected.view.subviews.isEmpty,
            "\(title) shows an empty placeholder (\(type(of: selected)))",
            file: file,
            line: line
        )
    }

    func testSavedOrderTabsAllHaveScreensAtLaunch() async throws {
        UserDefaults.standard.set("notes,search,recents,addNote,settings", forKey: key)
        let tabs = try await showTabBar()
        try await assertTabHasContent("Search", in: tabs)
        try await assertTabHasContent("Recents", in: tabs)
    }

    func testTabsKeepTheirScreensAfterTheMoreTabComesAndGoes() async throws {
        UserDefaults.standard.set("notes,recents,search,addNote,settings", forKey: key)
        _ = try await showTabBar()
        for order in ["notes,favorites,recents,addNote,calendar,search,settings", "notes,search,recents,addNote,settings"] {
            UserDefaults.standard.set(order, forKey: key)
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let tabs = try currentTabBar()
        try await assertTabHasContent("Search", in: tabs)
        try await assertTabHasContent("Recents", in: tabs)
    }
}
