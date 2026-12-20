import XCTest

#if os(iOS)
/// A repeating task on the iPhone (issue #221), on the English fixture data with the
/// weekly "Take out the bins" due today (`-OpenTodoFixtureScenario repeating`): the
/// checkmark completes today's occurrence and the task moves on to next week, leaving
/// Today; the status names the occurrence and the next one (issue #410); Undo brings it
/// back. Skip from the context menu does the same without a completion.
final class RepeatingTaskTests: XCTestCase {
    private let rowID = "task-row-fixture-en-take-out-bins"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCompletingAnOccurrenceMovesTheTaskOnAndUndoBringsItBack() {
        let app = launch()
        let row = element(rowID, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The repeating task is due today")
        // The row is the sixth on Today, its lower edge under the floating Add task
        // accessory on a 6.3-inch iPhone: a tap there lands on the accessory and opens Quick
        // Add instead (issue #221).
        scrollClearOfBottomBars(row, in: app)

        // The row's own checkmark, by its identifier (CompletionButton), not a point
        // measured from the row's corner.
        let checkmark = row.buttons.matching(identifier: "completion-button").firstMatch
        XCTAssertTrue(checkmark.isHittable, "The checkmark can be tapped")
        checkmark.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "Completing offers Undo") {
            checkOccurrenceStatus(undo: undo, in: app)
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The task moves on to next week and leaves Today")
        }
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings today's occurrence back")
    }

    @MainActor
    func testSkipFromTheContextMenuAndUndo() {
        let app = launch()
        let row = element(rowID, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The repeating task is due today")
        scrollClearOfBottomBars(row, in: app)

        row.press(forDuration: 1.2)
        let skip = button("row-action-skip", label: "Skip", in: app)
        XCTAssertTrue(skip.waitForPresence(timeout: 5), "The context menu of a repeating task offers Skip")
        skip.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "Skipping offers Undo") {
            checkUndoStatus("Skipped: Take out the bins", undo: undo, in: app)
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The task moves on to next week and leaves Today")
        }
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings today's occurrence back")
    }

    // MARK: - Helpers

    /// The status names the occurrence and the next one ("Completed: Take out the bins (Wed
    /// 11 Mar). Next: Wed 18 Mar", issue #410): as the accessory's text, or as Undo's value
    /// while the accessory is inline (``XCTestCase/checkUndoStatus(_:undo:in:file:line:)``).
    /// The dates depend on the day the test runs, so only the words around them are checked.
    @MainActor
    private func checkOccurrenceStatus(
        undo: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let start = "Completed: Take out the bins ("
        let next = "). Next: "
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", start, next)).firstMatch
        if text.exists { return }
        let value = undo.value as? String ?? ""
        XCTAssertTrue(
            value.hasPrefix(start) && value.contains(next),
            "The accessory names the occurrence and the next one (Undo's value: \"\(value)\")",
            file: file, line: line)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": "repeating"])
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A button by identifier, or by its label where the system drops the identifier
    /// (menu items).
    @MainActor
    private func button(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let byID = app.buttons[identifier].firstMatch
        if byID.waitForExistence(timeout: 2) { return byID }
        let byLabel = app.buttons[label].firstMatch
        if byLabel.waitForExistence(timeout: 2) { return byLabel }
        return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
}
#endif
