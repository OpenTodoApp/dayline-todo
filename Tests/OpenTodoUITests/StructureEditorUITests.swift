import XCTest

#if os(iOS)
final class StructureEditorUITests: XCTestCase {
    @MainActor
    func testDuplicateLabelKeepsDraftAndAllowsRetry() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures()
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 10))
        projects.tap()

        let add = app.buttons["projects-add-menu"].firstMatch
        XCTAssertTrue(add.waitForPresence(timeout: 5))
        add.tap()
        let newLabel = app.buttons["New Label…"].firstMatch
        XCTAssertTrue(newLabel.waitForPresence(timeout: 5))
        newLabel.tap()

        let name = app.textFields["structure-name-field"].firstMatch
        XCTAssertTrue(name.waitForPresence(timeout: 5))
        name.tap()
        name.typeText("Errands")
        waitForValue("Errands", of: name)

        let save = app.buttons["structure-save"].firstMatch
        XCTAssertTrue(save.isEnabled)
        save.tap()

        let failure = app.staticTexts["A label named “Errands” already exists."].firstMatch
        for _ in 0..<3 where !failure.exists { app.swipeUp() }
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Errands")
        XCTAssertTrue(save.isEnabled, "The same draft can be submitted again")

        // Select the single-word draft explicitly. Refocusing can select it or move the caret.
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).doubleTap()
        name.typeText("Errands for tests")
        waitForValue("Errands for tests", of: name)
        save.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Saving the revised draft closes the sheet")
    }
}
#endif
