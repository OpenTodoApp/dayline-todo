#if os(macOS)
import XCTest

/// Mac flows on the English fixture data (WP-13, #91), keyboard only where the flow is
/// about the keyboard: pick Inbox, move with the arrow keys, complete with Space,
/// undo and redo with ⌘Z and ⇧⌘Z, search with ⌘F, edit the title from Return, set a
/// priority with ⌥⌘1 (#116).
///
/// The macOS CI job runs these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`,
/// docs/workflow.md, "macOS UI tests").
final class MacShellUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testKeyboardSelectCompleteUndoRedo() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        let title = element("task-title-field", in: app)

        app.pressKey("1", modifierFlags: .command)  // View › Inbox, focuses the list
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        XCTAssertTrue(ideas.exists)

        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"), "The inspector shows the selected task")
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Ideas for the weekend"))
        app.pressKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"))

        app.pressKey(.space, modifierFlags: [])
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "Space completes the selected task")
        XCTAssertTrue(wait(for: title, value: "Ideas for the weekend"), "The selection moves to the next task")

        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(app.menuItems["Undo Complete"].waitForExistence(timeout: 5), "Edit › Undo names the action")
        app.pressKey(.escape, modifierFlags: [])

        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "⌘Z brings the task back")

        app.pressKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "⇧⌘Z completes it again")

        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCommandReturnCompletesTheSelection() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))

        app.pressKey(.return, modifierFlags: .command)
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "⌘↩ completes the selected task")
        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 5))
    }

    /// Quick Add is in front of a selected task: ⌘↩ adds the new task and ⌥⌘1 does nothing.
    /// Neither reaches the task behind it, which nobody looks at then.
    @MainActor
    func testShortcutsInQuickAddLeaveTheSelectionAlone() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))
        let label = milk.label

        app.pressKey("n", modifierFlags: .command)
        XCTAssertTrue(element("quick-add-title", in: app).waitForExistence(timeout: 5))
        app.typeText("Water the herbs")
        app.typeKey("1", modifierFlags: [.command, .option])
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(element("quick-add-title", in: app).waitForNonExistence(timeout: 5), "⌘↩ saves and closes")
        let added = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label CONTAINS 'Water the herbs'")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), "The new task is in the list")
        XCTAssertTrue(milk.exists, "The selected task is still open")
        XCTAssertEqual(milk.label, label, "Nor did its priority change")
    }

    /// The same under a sheet: File › Labels… with a task selected.
    @MainActor
    func testShortcutsUnderASheetLeaveTheSelectionAlone() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))

        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Labels…"].click()
        XCTAssertTrue(element("labels-new", in: app).waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: .command)
        app.typeKey("m", modifierFlags: [.command, .shift])
        app.menuBars.menuBarItems["Task"].click()
        XCTAssertFalse(app.menuItems["Move to Project…"].isEnabled, "The Task menu is dimmed under a sheet")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(milk.waitForNonExistence(timeout: 2), "⌘↩ completes nothing")
        XCTAssertFalse(element("move-filter", in: app).exists, "⇧⌘M opens nothing")
    }

    @MainActor
    func testSearchWithCommandF() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))

        app.pressKey("f", modifierFlags: .command)
        app.typeText("milk")
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(element("task-row-fixture-en-call-plumber", in: app).exists, "Only matches are listed")
    }

    /// ⌘F, Return, ↓ and Space find and complete a task without the pointer.
    @MainActor
    func testReturnInSearchGoesToTheResults() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))

        app.pressKey("f", modifierFlags: .command)
        app.typeText("milk")
        app.pressKey(.return, modifierFlags: [])
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(milk.waitForExistence(timeout: 5))
        XCTAssertTrue(
            element("task-row-fixture-en-call-plumber", in: app).waitForNonExistence(timeout: 5),
            "Only matches are listed")
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Buy milk"), "The keyboard is in the results")
        app.pressKey(.space, modifierFlags: [])
        XCTAssertTrue(
            element("undo-status-message", in: app).waitForExistence(timeout: 5), "Space completes the result")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "milk", "Space is not typed")
    }

    /// Without a match there is no list to go to: typing goes on in the field.
    @MainActor
    func testReturnInSearchWithoutAMatchStaysInTheField() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))

        app.pressKey("f", modifierFlags: .command)
        app.typeText("milkzz")
        app.pressKey(.return, modifierFlags: [])
        XCTAssertTrue(
            element("task-row-fixture-en-call-plumber", in: app).waitForNonExistence(timeout: 5), "Nothing matches")
        app.pressKey(.rightArrow, modifierFlags: .command)
        app.pressKey(.delete, modifierFlags: [])
        app.pressKey(.delete, modifierFlags: [])
        XCTAssertTrue(
            element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 5),
            "The insertion point is still in the field")
    }

    @MainActor
    func testReturnEditsTitleAndUndoRestoresIt() {
        let app = launch()
        let title = element("task-title-field", in: app)
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"))

        app.pressKey(.return, modifierFlags: [])  // Edit the title in the inspector
        app.pressKey("a", modifierFlags: .command)
        app.typeText("Buy oat milk")
        app.pressKey(.return, modifierFlags: [])  // Saves and returns to the list
        XCTAssertTrue(wait(for: title, value: "Buy oat milk"))

        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(wait(for: title, value: "Buy milk"), "⌘Z undoes the saved title")
    }

    @MainActor
    func testNewWindowHasItsOwnSelection() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))
        let windows = app.windows.count

        app.pressKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitForWindowCount(windows + 1, in: app), "File › New Window opens another window")
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    func testNewTaskIsOnlyOfferedWhenQuickAddExists() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))
        let hasAddButton = element("toolbar-new-task", in: app).exists

        app.menuBars.menuBarItems["File"].click()
        let newTask = app.menuItems["New Task"]
        XCTAssertTrue(newTask.waitForExistence(timeout: 5))
        XCTAssertEqual(newTask.isEnabled, hasAddButton, "No menu item that does nothing")
        app.pressKey(.escape, modifierFlags: [])
    }

    @MainActor
    func testTodaySubtaskOpensInInspector() {
        let app = launch()
        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        let child = element("task-row-fixture-en-label-boxes", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertFalse(child.exists)
        toggle.click()
        XCTAssertTrue(child.waitForPresence(timeout: 5))
        child.click()
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Label the boxes"))
        toggle.click()
        XCTAssertTrue(child.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testTodayShowsThisEveningAfterTheDay() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element("today-evening-heading", in: app).waitForExistence(timeout: 5))
        let evening = element("task-row-fixture-en-call-parents", in: app)
        XCTAssertTrue(evening.exists, "This Evening lists its tasks")
        XCTAssertGreaterThan(
            evening.frame.minY, element("task-row-fixture-en-call-plumber", in: app).frame.minY,
            "This Evening comes after the day's tasks")
    }

    @MainActor
    func testUpcomingWithCommandThree() {
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))

        app.pressKey("3", modifierFlags: .command)  // View › Upcoming
        XCTAssertTrue(element("task-row-fixture-en-prepare-slides", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(
            element("task-row-fixture-en-print-photos", in: app).exists,
            "A task with only a deadline is listed on its deadline day")
        XCTAssertFalse(element("task-row-fixture-en-call-plumber", in: app).exists, "Today's tasks are not listed")
    }

    @MainActor
    func testMoveToProjectWithShiftCommandM() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))

        app.pressKey("m", modifierFlags: [.command, .shift])  // Task › Move to Project…
        let filter = element("move-filter", in: app)
        let move = element("move-confirm", in: app)
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        XCTAssertFalse(move.isEnabled)
        app.pressKey(.return, modifierFlags: [])
        app.typeText("Work")
        guard waitUntil("Work is selected", in: app, { move.exists && move.isEnabled }) else { return }
        app.pressKey("a", modifierFlags: .command)
        app.pressKey(.delete, modifierFlags: [])
        guard waitUntil("Clearing the filter clears the selection", in: app, { move.exists && !move.isEnabled })
        else { return }
        app.pressKey(.return, modifierFlags: [])
        app.typeText("Work")
        guard waitUntil("Work can be selected again", in: app, { move.exists && move.isEnabled }) else { return }
        app.pressKey(.return, modifierFlags: [])
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "The task left the Inbox for Work")

        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(app.menuItems["Undo Move"].waitForExistence(timeout: 5), "Edit › Undo names the move")
        app.pressKey(.escape, modifierFlags: [])
        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "⌘Z moves it back")
    }

    @MainActor
    func testPriorityWithOptionCommandOneAndUndo() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        // The row's VoiceOver label reads the priority ("Priority 1"); Buy milk has none.
        func waitForPriority(_ expected: Bool) -> Bool {
            let format = expected ? "label CONTAINS 'Priority 1'" : "NOT (label CONTAINS 'Priority')"
            let predicate = NSPredicate(format: format)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: milk)
            return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
        }
        app.pressKey("1", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForPriority(false))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))

        app.pressKey("1", modifierFlags: [.command, .option])  // Task › Priority › Priority 1
        XCTAssertTrue(waitForPriority(true), "⌥⌘1 sets priority 1")

        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(app.menuItems["Undo Priority"].waitForExistence(timeout: 5), "Edit › Undo names the change")
        app.pressKey(.escape, modifierFlags: [])
        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(waitForPriority(false), "⌘Z restores the previous priority")

        app.pressKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitForPriority(true), "⇧⌘Z sets it again")
    }

    /// Issue #403: with a search typed and the repeating task selected in its results,
    /// Edit › Undo Skip undoes the skip. It used to undo the typing in Search instead (Redo
    /// then read "Redo Typing") and left the occurrence skipped.
    @MainActor
    func testUndoSkipUndoesTheSkipWhileSearchIsTyped() {
        let app = XCUIApplication.launchMac(defaults: ["OpenTodoFixtureScenario": "repeating"])
        let bins = element("task-row-fixture-en-take-out-bins", in: app)
        XCTAssertTrue(bins.waitForExistence(timeout: 10), "The repeating task is due today")

        app.typeKey("f", modifierFlags: .command)
        app.typeText("bins")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(bins.waitForPresence(timeout: 5), "Search lists the repeating task")
        bins.click()
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Take out the bins"))

        app.menuBars.menuBarItems["Task"].click()
        let skip = app.menuItems["Skip"].firstMatch
        XCTAssertTrue(skip.waitForPresence(timeout: 5), "Task › Skip is offered for a repeating task")
        skip.click()

        // The skip is registered once the fixture stored it: look again if the menu was early.
        let undoSkip = app.menuItems["Undo Skip"].firstMatch
        for _ in 0..<5 {
            app.menuBars.menuBarItems["Edit"].click()
            if undoSkip.waitForExistence(timeout: 2) { break }
            app.typeKey(.escape, modifierFlags: [])
        }
        XCTAssertTrue(undoSkip.exists, "Edit › Undo names the skip")
        undoSkip.click()

        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(
            app.menuItems["Redo Skip"].firstMatch.waitForExistence(timeout: 5),
            "Undo Skip undid the skip, so Redo names it")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "bins", "The search text is as typed")
    }

    /// Issue #410: completing a task shows "Completed: …" with Undo at the bottom of the
    /// window. That Undo is the step of Edit › Undo, so Redo names it afterwards.
    @MainActor
    func testCompletionStatusOffersUndo() {
        let app = launch()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)  // View › Inbox, focuses the list
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Buy milk"))
        app.pressKey(.space, modifierFlags: [])
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "Space completes the task")

        let status = element("undo-status-message", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The window says what was completed")
        XCTAssertEqual(status.label, "Completed: Buy milk")

        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertTrue(undo.waitForPresence(timeout: 5))
        undo.click()
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "Undo brings the task back")
        XCTAssertTrue(status.waitForNonExistence(timeout: 5), "The status goes with its step")

        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(
            app.menuItems["Redo Complete"].firstMatch.waitForExistence(timeout: 5),
            "The status's Undo is the step of Edit › Undo, so Redo names it")
        app.pressKey(.escape, modifierFlags: [])
    }

    /// Audit F-1: a filter's tasks are the window's list like any other: the selected task
    /// is in the inspector, and the Task menu acts on it.
    @MainActor
    func testTaskMenuActsInFilters() {
        let app = launch()
        element("sidebar-filters", in: app).click()
        let dueToday = element("filters-filter-due-today", in: app)
        XCTAssertTrue(dueToday.waitForPresence(timeout: 10))
        dueToday.click()
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(plumber.waitForPresence(timeout: 10), "Due Today lists the plumber")
        plumber.click()
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Call the plumber about the dripping kitchen tap"))

        app.menuBars.menuBarItems["Task"].click()
        XCTAssertTrue(app.menuItems["Move to Project…"].firstMatch.isEnabled, "The Task menu is active")
        let complete = app.menuItems["Complete"].firstMatch
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        XCTAssertTrue(complete.isEnabled, "Task › Complete acts on the task selected in a filter")
        complete.click()
        XCTAssertTrue(plumber.waitForNonExistence(timeout: 5), "The completed task leaves the filter")
    }

    /// The project overview and the Trash show no inspector. Out of them, the next list
    /// has it again: it stayed closed in every list after them.
    @MainActor
    func testInspectorComesBackAfterTheProjectOverview() {
        let app = launch()
        let toggle = element("toolbar-inspector", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.label, "Hide Inspector", "The inspector is open at launch")

        element("sidebar-projects", in: app).click()
        let work = element("project-overview-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10), "The project overview lists Work")
        work.click()
        let expense = element("task-row-fixture-en-expense-report", in: app)
        XCTAssertTrue(expense.waitForPresence(timeout: 10), "Work lists its tasks")
        expense.click()
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Submit expense report"),
            "The inspector is back beside the project")
    }

    // MARK: - Helpers

    /// English fixture data in one fresh window on Today (``MacLaunchArguments``: the
    /// bare `--fixtures` goes last, or the window doesn't open, issue #160).
    @MainActor
    private func launch(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        .launchMac(file: file, line: line)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(for element: XCUIElement, value: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForWindowCount(_ count: Int, in app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "count == %d", count)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.windows)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
#endif
