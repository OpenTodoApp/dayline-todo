import XCTest

#if os(iOS)
/// A cold start through a Home Screen quick action of the app icon (WP-24).
///
/// The simulator's Home Screen can't be relied on to open the icon's menu: the icon can be
/// on another page or only in the App Library, and the long press on it is timing-sensitive.
/// A launch from the Home Screen also has none of the UI tests' arguments, so the app would
/// start on the live account, not on fixture data. So `-OpenTodoQuickAction <action>` makes
/// the first scene connect as if iOS had launched the app with that action
/// (`QuickActionSceneDelegate`): the same scene method and the same way to the window as
/// `UIScene.ConnectionOptions.shortcutItem`.
final class QuickActionTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testColdStartOnUpcomingShowsUpcoming() {
        // The launch resets the navigation to Today, so Upcoming comes from the action.
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoQuickAction": "upcoming"])
        let strip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'week-strip-'")).firstMatch
        waitUntil("Upcoming shows its week", in: app) { strip.exists }
        // The iPhone marks Upcoming in its tab bar, the iPad in its sidebar.
        let tab = app.tabBars.buttons["Upcoming"]
        let row = app.descendants(matching: .any)["wide-sidebar-upcoming"].firstMatch
        waitUntil("Upcoming is the chosen list", in: app) {
            (tab.exists && tab.isSelected) || (row.exists && row.isSelected)
        }
    }

    @MainActor
    func testColdStartOnAddTaskOpensQuickAdd() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoQuickAction": "add-task", "OpenTodoResetQuickAddDraft": "YES"])
        let title = app.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        waitUntil("Quick Add opens, ready to type", in: app) { title.exists }
        // Nothing typed: closing it leaves no draft for the next test.
        app.buttons["quick-add-cancel"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Quick Add closes")
    }

    /// Report a Problem opens the feedback tracker's form in the browser once the app is in
    /// front; the test only checks that the browser comes forward.
    @MainActor
    func testColdStartOnReportAProblemOpensTheBrowser() {
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoQuickAction": "feedback"])
        let browser = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(browser.wait(for: .runningForeground, timeout: UIWait.timeout), "The browser comes forward")
        // Return to the fixture without asking XCTest to kill a system app.
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: UIWait.timeout), "Dayline returns to the foreground")
    }
}
#endif
