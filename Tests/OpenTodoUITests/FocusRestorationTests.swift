import XCTest

#if os(iOS)
/// Coming back to a list on iPhone (issue #411), on the English fixture data: closing a
/// task's detail returns to the row it was opened from, still on screen; deleting the task
/// in its detail returns to the row that took its place; Search keeps its text and its
/// results behind an opened result.
///
/// VoiceOver's focus itself is not something XCUITest can read (it only exists while
/// VoiceOver runs): which row gets it is decided by `RowFocusHistory` and `RowFocusModel`,
/// covered by the package's `RowFocusTests`, and checked with VoiceOver on a device.
final class FocusRestorationTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testClosingTheDetailReturnsToItsRow() {
        let app = launch()
        // This Evening's last row: the list is scrolled when it is opened.
        let row = element("task-row-fixture-en-call-parents", in: app)
        scrollClearOfBottomBars(row, in: app)
        waitUntil("The row can be tapped", in: app) { row.exists && row.isHittable }
        row.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }

        // The Back control wherever the system puts it: on the folded iPhone Duo it is
        // not a button of a navigation bar (BackControl.swift, issue #383).
        goBack(in: app)
        waitUntil("The detail closes", in: app) { !title.exists }
        waitUntil("The list is where it was, with the row on screen", in: app) { row.exists && row.isHittable }
        // The returning accessory used to cover the last row, even though it
        // was in the list's visible bounds. Check without scrolling it ourselves.
        let add = app.buttons["quick-add-open"].firstMatch
        waitUntil("The row is clear of Add Task", in: app) {
            add.exists && add.isHittable && row.exists && row.isHittable && row.frame.maxY <= add.frame.minY + 1
        }
    }

    @MainActor
    func testDeletingInTheDetailReturnsToTheNextRow() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        waitUntil("The Inbox shows its rows", in: app) { milk.exists && ideas.exists }
        milk.tap()

        let delete = element("task-delete-button", in: app)
        for _ in 0..<8 where !(delete.exists && delete.isHittable) {
            app.swipeUp()
        }
        waitUntil("The detail offers Delete", in: app) { delete.exists && delete.isHittable }
        delete.tap()

        waitUntil("Delete closes the detail and the task leaves the Inbox", in: app) { !milk.exists }
        waitUntil("The row below it is on screen", in: app) { ideas.exists && ideas.isHittable }
    }

    @MainActor
    func testSearchKeepsItsTextAndResultsBehindAnOpenedResult() {
        let app = launch()
        // The Search tab, the search field the system may show in its place, or the
        // Search button beside the bar (iPhone Duo folded) and the sidebar's Search row
        // (regular width), which are buttons outside a tab bar.
        let searchTab = app.tabBars.buttons["Search"]
        if searchTab.waitForPresence(timeout: 10) {
            searchTab.tap()
        } else if app.searchFields.firstMatch.exists {
            app.searchFields.firstMatch.tap()
        } else {
            app.buttons["Search"].firstMatch.tap()
        }
        let field = app.searchFields.firstMatch
        waitUntil("The Search tab shows its field", in: app) { field.exists && field.isHittable }
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        app.typeText("milk")
        waitForValue("milk", of: field)

        let result = element("task-row-fixture-en-buy-milk", in: app)
        waitUntil("The matching task is listed", in: app) { result.exists && result.isHittable }
        result.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The result opens", in: app) { title.exists }

        goBack(in: app)
        waitUntil("The detail closes", in: app) { !title.exists }
        waitForValue("milk", of: field, "Search keeps its text")
        waitUntil("The result is still listed", in: app) { result.exists && result.isHittable }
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
        if tab.waitForPresence(timeout: 5) { return tab }
        return app.buttons[name].firstMatch
    }
}
#endif
