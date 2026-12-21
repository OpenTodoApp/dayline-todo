import XCTest

#if os(iOS)
/// The Completed list on iPhone with the English fixture data (issue #89): opened from
/// Projects, a task reopened with its circle and brought back with Undo; a skipped
/// repetition is not listed (issue #83); a project's Show Completed; an archived project's
/// task cannot be reopened.
final class CompletedTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testReopenFromCompletedAndUndo() {
        let app = launch()
        openCompleted(in: app)

        // Newest first: today's completion above yesterday's above the one two days ago.
        let plants = element("task-row-fixture-en-water-plants", in: app)
        let flights = element("task-row-fixture-en-book-flights", in: app)
        let bike = element("task-row-fixture-en-fix-bike-light", in: app)
        XCTAssertTrue(bike.waitForExistence(timeout: 10), "The Completed list shows completed tasks")
        XCTAssertTrue(plants.exists && flights.exists)
        XCTAssertLessThan(plants.frame.minY, flights.frame.minY)
        XCTAssertLessThan(flights.frame.minY, bike.frame.minY)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Yesterday"))
                .firstMatch.exists,
            "Days have headings")

        // The circle sits at the leading edge of the row, as in every task list.
        scrollClearOfBottomBars(bike, in: app)
        bike.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "Reopening can be undone from the accessory") {
            checkUndoStatus("Marked as not done: Fix my bike light", undo: undo, in: app)
            XCTAssertTrue(bike.waitForNonExistence(timeout: 5), "The reopened task leaves Completed")
        }
        undo.tap()
        XCTAssertTrue(bike.waitForExistence(timeout: 5), "Undo completes it again")
        XCTAssertLessThan(flights.frame.minY, bike.frame.minY, "In its place, by its completion time")
    }

    @MainActor
    func testSkippedRepetitionIsNotListed() {
        let app = launch()
        openCompleted(in: app)
        // A skipped repetition is not a completion, so Completed leaves it out as the web
        // app does (issue #83, owner 2026-12-10); a done repetition is listed.
        let footer = element("completed-footer", in: app)
        scrollClearOfBottomBars(footer, in: app)
        XCTAssertTrue(footer.label.hasPrefix("Completed tasks come from the copy on this device"))
        XCTAssertTrue(
            element("task-row-fixture-en-weekly-review", in: app).waitForExistence(timeout: 5),
            "The done repetition is listed")
        XCTAssertFalse(
            element("task-row-fixture-en-water-vegetables", in: app).exists, "The skipped repetition is not listed")
    }

    @MainActor
    func testProjectShowsCompletedBelowOpenTasks() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoFixtureScenario": "sample", "OpenTodoResetHomeCompleted": "YES"])
        selectTab("Projects", in: app)
        let home = element("project-row-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForPresence(timeout: 10))
        home.tap()

        let gutters = element("task-row-fixture-en-clean-gutters", in: app)
        XCTAssertTrue(element("task-row-fixture-en-renew-passport", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(gutters.exists, "Completed tasks are hidden by default")

        setShowCompleted(in: app)
        let heading = element("project-completed-heading", in: app)
        scrollClearOfBottomBars(heading, in: app)
        XCTAssertEqual(heading.label, "Completed, 2", "Not the skipped repetition (issue #83)")
        scrollClearOfBottomBars(gutters, in: app)
        XCTAssertGreaterThan(gutters.frame.minY, heading.frame.minY, "Below the Completed heading")

        // Switch it off again, so other tests see the default.
        setShowCompleted(in: app)
        waitForScreen("Home hides the completed section and its tasks", in: app) { screen in
            screen["project-more-menu"] != nil && screen["task-row-fixture-en-renew-passport"] != nil
                && screen["project-completed-heading"] == nil && screen["task-row-fixture-en-clean-gutters"] == nil
        }
    }

    /// Back from a completed task's detail, the row is on screen; once it is reopened with
    /// its swipe action, the completed row below it is. VoiceOver's focus
    /// itself is decided in the package (`ReopenDecisionTests`).
    @MainActor
    func testBackFromTheDetailReturnsToTheCompletedRowOrItsNeighbour() {
        let app = launch()
        openCompleted(in: app)
        let flights = element("task-row-fixture-en-book-flights", in: app)
        let bike = element("task-row-fixture-en-fix-bike-light", in: app)
        let title = element("task-title-field", in: app)
        scrollClearOfBottomBars(flights, in: app)
        flights.tap()
        waitUntil("The detail opens", in: app) { title.exists }
        goBack(in: app)
        waitUntil("The completed row is on screen", in: app) { !title.exists && flights.exists && flights.isHittable }

        swipeToReopen(flights, in: app)
        waitUntil("The row below takes its place", in: app) { !flights.exists && bike.exists && bike.isHittable }
    }

    /// An archived project is read-only: its completed task offers no reopening in
    /// its own history, and its detail still opens.
    @MainActor
    func testArchivedProjectsTaskCannotBeReopened() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoFixtureScenario": "sample", "OpenTodoResetWorkCompleted": "YES"])
        selectTab("Projects", in: app)
        tapWhenReady("projects-open-overview", in: app)
        tapWhenReady("project-overview-menu-fixture-en-project-work", in: app)
        tapWhenReady("structure-archive-project", in: app)
        tapWhenReady("structure-archive-confirm", in: app)
        let archived = element("project-overview-row-fixture-en-project-work", in: app)
        XCTAssertTrue(archived.waitForNonExistence(timeout: 10), "Work is archived")
        showArchivedProjects(true, in: app)
        checkProjectOverview(app)
        setShowCompleted(in: app)
        let flights = element("task-row-fixture-en-book-flights", in: app)
        scrollClearOfBottomBars(flights, in: app)
        // iOS uses a leading swipe for Back when there is no row action.
        // Press the same circle as the writable control in testReopenFromCompletedAndUndo.
        let title = element("task-title-field", in: app)
        flights.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
        if !title.waitForExistence(timeout: 2) {
            XCTAssertTrue(flights.wait(for: \.isHittable, toEqual: true, timeout: 5))
            flights.tap()
        }
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The detail still opens")
        XCTAssertFalse(title.isEnabled, "An archived task is read-only")
        goBack(in: app)
        scrollClearOfBottomBars(flights, in: app)
        XCTAssertTrue(flights.isHittable, "The task stayed in Work’s completed history")
    }

    @MainActor
    func testCompletedIsReachableWithoutProjects() {
        // No projects and no labels (issue #168): the empty state still leads to Completed.
        let app = launch(scenario: "empty")
        selectTab("Projects", in: app)
        let row = element("projects-completed-row", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The empty Projects screen offers Completed")
        XCTAssertTrue(app.staticTexts["No projects"].exists, "Next to the empty state")
        row.tap()
        XCTAssertTrue(app.staticTexts["Nothing completed yet"].waitForExistence(timeout: 5))
    }

    // MARK: - Helpers

    /// Launches with fixture data: the sample, or another `FixtureScenario` by name.
    @MainActor
    private func launch(scenario: String = "sample") -> XCUIApplication {
        XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": scenario])
    }

    @MainActor
    private func openCompleted(in app: XCUIApplication) {
        selectTab("Projects", in: app)
        XCTAssertTrue(element("project-row-fixture-en-project-home", in: app).waitForExistence(timeout: 10))
        let row = element("projects-completed-row", in: app)
        scrollClearOfBottomBars(row, in: app)
        row.tap()
    }

    @MainActor
    private func tapWhenReady(_ identifier: String, in app: XCUIApplication) {
        let item = element(identifier, in: app)
        waitUntil("\(identifier) can be tapped", in: app) { item.exists && item.isHittable }
        item.tap()
    }

    /// Drags a row far enough to show its leading action, not far enough to run it.
    @MainActor
    private func dragOpen(_ row: XCUIElement) {
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 100, dy: 0)))
    }

    /// Reopens a completed task with its leading swipe action.
    @MainActor
    private func swipeToReopen(_ row: XCUIElement, in app: XCUIApplication) {
        dragOpen(row)
        let reopen = app.buttons["Mark as Not Done"].firstMatch
        waitUntil("The row offers Mark as Not Done", in: app) { reopen.exists && reopen.isHittable }
        reopen.tap()
    }

    /// Toggles "Show Completed" in the project's "…" menu.
    @MainActor
    private func setShowCompleted(in app: XCUIApplication) {
        let more = app.buttons["project-more-menu"].firstMatch
        waitUntil("The project menu is ready", in: app) { more.exists && more.isHittable }
        more.tap()
        let toggle = element("project-show-completed", in: app)
        let fallback = app.buttons["Show Completed"].firstMatch
        var action: XCUIElement?
        waitUntil("Show Completed is ready for one tap", in: app) {
            action = [toggle, fallback].first { $0.exists && $0.isHittable }
            return action != nil
        }
        action?.tap()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) {
            tab.tap()
        } else {
            app.buttons[name].firstMatch.tap()
        }
    }
}
#endif
