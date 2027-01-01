import XCTest

#if os(iOS)
/// Status surfaces on iPhone (WP-19, issue #67): empty Today and Inbox offer Add task,
/// which opens Quick Add; a change that couldn't be stored shows a banner above the
/// list (not an alert), with Retry and Dismiss, and the task stays.
final class StatusSurfacesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEmptyTodayAndInboxOfferAddTask() {
        let app = launch(scenario: "empty")

        for tab in ["Today", "Inbox"] {
            selectTab(tab, in: app)
            let add = app.buttons["empty-state-add-task"].firstMatch
            waitUntil("Empty \(tab) offers Add task", in: app) { add.exists && add.isHittable }
            add.tap()

            let title = element("quick-add-title", in: app)
            XCTAssertTrue(title.waitForExistence(timeout: 5), "Add task in empty \(tab) opens Quick Add")
            app.buttons["quick-add-cancel"].firstMatch.tap()
            waitUntil("Quick Add closes before switching tabs", in: app) {
                !element("quick-add-title", in: app).exists
            }
        }
    }

    @MainActor
    func testFailedWriteShowsBannerAboveList() {
        let app = launch(scenario: "failingWrites")
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        // The checkmark sits at the leading edge of the row (see PhoneShellUITests).
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()

        let banner = element("write-failure-banner", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "A failed write shows the banner")
        XCTAssertEqual(app.alerts.count, 0, "The failure is a banner in the list, not an alert")
        XCTAssertTrue(app.buttons["write-failure-retry"].firstMatch.exists, "A timeout can be retried")
        XCTAssertTrue(row.exists, "The task stays in the list")
        XCTAssertLessThan(banner.frame.minY, row.frame.minY, "The banner sits above the rows")

        app.buttons["write-failure-dismiss"].firstMatch.tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5), "Dismiss hides the banner")
        XCTAssertTrue(row.exists)
    }

    // MARK: - Helpers

    @MainActor
    private func launch(scenario: String) -> XCUIApplication {
        XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": scenario])
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        if tab.waitForPresence(timeout: 5) {
            tab.tap()
        } else {
            app.buttons[name].firstMatch.tap()
        }
    }
}
#endif
