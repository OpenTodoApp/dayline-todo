import XCTest

#if os(iOS)
/// The iPhone row actions (WP-35, issue #64) on the English fixture data: a swipe right
/// completes and Undo reopens; the context menu sets Priority 1 and Undo removes it.
final class RowActionsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSwipeCompletesAndUndoReopens() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        // A full swipe completes at once; a shorter one shows Complete to tap.
        row.swipeRight()
        if !row.waitForNonExistence(timeout: 2) {
            let complete = button("row-action-complete", label: "Complete", in: app)
            XCTAssertTrue(complete.waitForPresence(timeout: 5), "The swipe offers Complete")
            complete.tap()
        }

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "Completing offers Undo") {
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The completed task leaves the Inbox")
        }
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo reopens the task")
    }

    @MainActor
    func testContextMenuSetsPriorityAndUndo() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(row.label.contains("Priority 1"))

        row.press(forDuration: 1.2)
        let priority = button("row-action-priority", label: "Priority", in: app)
        XCTAssertTrue(priority.waitForExistence(timeout: 5), "The context menu offers Priority")
        XCTAssertTrue(labelled("Schedule", in: app).exists, "The menu offers Schedule")
        XCTAssertTrue(labelled("Move to Project", in: app).exists, "The menu offers Move to Project")
        priority.tap()
        let first = button("row-priority-1", label: "Priority 1", in: app)
        XCTAssertTrue(first.waitForPresence(timeout: 5), "Priority lists Priority 1")
        first.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The change can be undone") {
            waitUntil("The row shows the new priority", in: app) {
                row.exists && row.label.contains("Priority 1")
            }
        }
        undo.tap()
        waitUntil("Undo removes the priority", in: app) {
            row.exists && !row.label.contains("Priority 1")
        }
    }

    // MARK: - Helpers

    /// English fixture data on Today.
    @MainActor
    private func launch() -> XCUIApplication {
        .launchWithFixtures()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A tab bar item; falls back to any button with the name.
    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) { return tab }
        return app.buttons[name].firstMatch
    }

    /// A button by identifier, or by its label where the system drops the identifier
    /// (swipe actions, menu items).
    @MainActor
    private func button(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let byID = app.buttons[identifier].firstMatch
        if byID.waitForExistence(timeout: 2) { return byID }
        let byLabel = app.buttons[label].firstMatch
        if byLabel.waitForExistence(timeout: 2) { return byLabel }
        return labelled(label, in: app)
    }

    /// Any element with exactly `label` (menu items are not always buttons).
    @MainActor
    private func labelled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
}
#endif
