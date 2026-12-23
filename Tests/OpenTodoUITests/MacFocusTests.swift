#if os(macOS)
import XCTest

/// Selection and keyboard focus in the Mac window, on the English fixture data:
///
/// - the Task menu's Delete (⌘⌫) acts on the selection wherever the keyboard focus is in
///   the window, and leaves ⌘⌫ to a text field with the insertion point (issue #422);
/// - closing the inspector puts the keyboard back in the list on the selected row, and a
///   deleted or moved selection hands over to the next surviving row (issue #411), past
///   the subtasks that go with an expanded parent;
/// - File › Labels… offers New Label… (issue #402).
///
/// The macOS CI job runs these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`,
/// docs/workflow.md, "macOS UI tests").
final class MacFocusTests: XCTestCase {
    @MainActor
    func testCancelNoteComparisonPreservesBothVersions() {
        let app = XCUIApplication.launchMac(flags: ["--fixture-note-conflict"])
        // Avoid inspecting the system Recent Items menu during a whole-app AX query.
        let window = app.windows.firstMatch
        let row = window.descendants(matching: .any)
            .matching(identifier: "task-row-fixture-en-call-plumber").firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 12))
        row.click()
        let compare = window.buttons["note-draft-compare"].firstMatch
        let originalY = window.frame.minY
        defer { restore(window, toY: originalY, in: app) }
        for action in ["note-draft-cancel", "note-draft-keep-stored"] {
            XCTAssertTrue(compare.waitForPresence(timeout: 10))
            if !compare.isHittable { moveClearOfSystemAlert(window, in: app) }
            XCTAssertTrue(compare.wait(for: \.isHittable, toEqual: true, timeout: 10))
            compare.click()
            let button = window.buttons[action].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts["Water before breakfast"].firstMatch.exists)
            XCTAssertTrue(window.staticTexts["Water after sunset"].firstMatch.exists)
            button.click()
            XCTAssertTrue(button.waitForNonExistence(timeout: 10))
        }
        XCTAssertTrue(compare.waitForNonExistence(timeout: 10))
    }

    override func setUp() {
        continueAfterFailure = false
    }

    /// Today, a row selected with the mouse: Task › Delete is offered, and ⌘⌫ deletes the
    /// task although nothing put the keyboard in the list first.
    @MainActor
    func testDeleteActsOnAClickedRowInToday() {
        let app = XCUIApplication.launchMac()
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        waitUntil("Today lists its tasks", in: app) { plumber.exists }
        plumber.click()
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Call the plumber about the dripping kitchen tap"))

        // The Edit menu has a Delete of its own: the Task menu's.
        let taskMenu = app.menuBars.menuBarItems["Task"]
        taskMenu.click()
        let delete = taskMenu.menuItems["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertTrue(delete.isEnabled, "Task › Delete is offered for the selected task")
        app.pressKey(.escape, modifierFlags: [])

        app.pressKey(.delete, modifierFlags: .command)
        waitUntil("⌘⌫ deletes the selected task", in: app) { !plumber.exists }

        app.pressKey("z", modifierFlags: .command)
        waitUntil("⌘Z brings it back", in: app) { plumber.exists }
    }

    /// With the insertion point in the inspector's title, ⌘⌫ deletes text, not the task.
    @MainActor
    func testCommandDeleteInTheTitleFieldDeletesText() {
        let app = XCUIApplication.launchMac()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let title = element("task-title-field", in: app)
        app.pressKey("1", modifierFlags: .command)
        waitUntil("The Inbox lists its tasks", in: app) { milk.exists }
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"))

        app.pressKey(.return, modifierFlags: [])  // The insertion point goes to the title.
        app.pressKey(.rightArrow, modifierFlags: .command)
        app.pressKey(.delete, modifierFlags: .command)
        // The text is gone from the field. Had ⌘⌫ deleted the task instead, the inspector
        // would show the next task's title and the row would be gone.
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "Buy milk"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "⌘⌫ deletes the title's text")
        XCTAssertNotEqual(title.value as? String, "Ideas for the weekend", "The inspector still shows the same task")
        XCTAssertTrue(milk.exists, "The task is still there")
    }

    /// The keyboard is in the inspector's title when the inspector closes: it returns to
    /// the list, on the selected row, so Space completes that task.
    @MainActor
    func testClosingTheInspectorReturnsTheKeyboardToTheSelectedRow() {
        let app = XCUIApplication.launchMac()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        let title = element("task-title-field", in: app)
        app.pressKey("1", modifierFlags: .command)
        waitUntil("The Inbox lists its tasks", in: app) { milk.exists && ideas.exists }
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"))
        app.pressKey(.return, modifierFlags: [])  // The insertion point goes to the title.

        app.pressKey("i", modifierFlags: [.command, .option])  // View › Hide Inspector
        waitUntil("The inspector closes", in: app) { !title.exists }

        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the selected task: the keyboard is in the list", in: app) { !milk.exists }
        XCTAssertTrue(ideas.exists)

        app.pressKey("z", modifierFlags: .command)
        waitUntil("⌘Z brings the task back", in: app) { milk.exists }
    }

    /// After Move to Project…, the selection is on the row that took the task's place and
    /// the keyboard is in the list: Space completes that row.
    @MainActor
    func testMovingAwaySelectsTheNextRow() {
        let app = XCUIApplication.launchMac()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        let title = element("task-title-field", in: app)
        app.pressKey("1", modifierFlags: .command)
        waitUntil("The Inbox lists its tasks", in: app) { milk.exists && ideas.exists }
        app.pressKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(wait(for: title, value: "Buy milk"))

        app.pressKey("m", modifierFlags: [.command, .shift])  // Task › Move to Project…
        XCTAssertTrue(element("move-filter", in: app).waitForExistence(timeout: 5))
        app.typeText("Work")
        app.pressKey(.return, modifierFlags: [])
        waitUntil("The task left the Inbox for Work", in: app) { !milk.exists }
        XCTAssertTrue(wait(for: title, value: "Ideas for the weekend"), "The next row is selected")

        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the next row: the keyboard is in the list", in: app) { !ideas.exists }
    }

    /// Space on a completed row reopens it and selects the completed row below, with the
    /// keyboard still in the list.
    @MainActor
    func testReopeningSelectsTheNextCompletedRow() {
        let app = XCUIApplication.launchMac()
        let plants = element("task-row-fixture-en-water-plants", in: app)
        let flights = element("task-row-fixture-en-book-flights", in: app)
        let title = element("task-title-field", in: app)
        app.pressKey("4", modifierFlags: .command)  // View › Completed
        waitUntil("Completed lists its tasks", in: app) { plants.exists && flights.exists }
        plants.click()
        XCTAssertTrue(wait(for: title, value: "Water the plants"))
        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space reopens the selected task", in: app) { !plants.exists }
        XCTAssertTrue(wait(for: title, value: "Book conference flights"), "The next completed row is selected")

        app.pressKey(.space, modifierFlags: [])
        waitUntil("The keyboard is still in the list", in: app) { !flights.exists }
        XCTAssertTrue(wait(for: title, value: "Fix my bike light"))
    }

    /// A completed task of an archived project: Space changes nothing, and the inspector
    /// still shows it.
    @MainActor
    func testArchivedProjectsCompletedTaskStaysCompleted() {
        let app = XCUIApplication.launchMac(defaults: ["OpenTodoResetWorkCompleted": "YES"])
        clickSidebarItem("sidebar-projects", in: app)
        for id in [
            "project-overview-menu-fixture-en-project-work", "structure-archive-project",
            "structure-archive-confirm",
        ] {
            let item = element(id, in: app)
            waitUntil("\(id) can be clicked", in: app) { item.exists && item.isHittable }
            item.click()
        }
        let archived = element("project-overview-row-fixture-en-project-work", in: app)
        XCTAssertTrue(archived.waitForNonExistence(timeout: 10), "Work is archived")

        let flights = element("task-row-fixture-en-book-flights", in: app)
        // The completed row needs the full screen height after the toggle.
        let window = app.windows.firstMatch
        let originalY = window.frame.minY
        moveClearOfSystemAlert(window, in: app)
        showArchivedProjects(true, in: app)
        restore(window, toY: originalY, in: app)
        checkProjectOverview(app)
        // The completed rows follow ten open tasks. Fold the first seven so
        // XCTest doesn't have to scroll while clicking the archived task.
        let heading = element("section-heading-no-section", in: app)
        if heading.value as? String != "Collapsed" {
            waitUntil("The first section can be folded", in: app) { heading.isHittable }
            heading.click()
            XCTAssertTrue(wait(for: heading, value: "Collapsed"))
        }
        app.pressKey("h", modifierFlags: [.command, .shift])
        waitUntil("The archived task can be clicked", in: app) { flights.exists && flights.isHittable }
        flights.click()
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Book conference flights"), "Its detail opens")
        app.pressKey(.space, modifierFlags: [])
        XCTAssertFalse(flights.waitForNonExistence(timeout: 2), "Space reopens nothing")
    }

    @MainActor
    func testCompletingAnExpandedParentSelectsTheNextSurvivingRow() {
        let app = XCUIApplication.launchMac()
        let (parent, child) = openExpandedHome(in: app)
        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the parent and its subtask", in: app) { !parent.exists && !child.exists }
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Renew passport"))
    }

    /// ⌘⌫ on an expanded parent deletes its subtask with it: the selection goes past the
    /// subtask to the next surviving row, and Space completes that one.
    @MainActor
    func testDeletingAnExpandedParentSelectsTheNextSurvivingRow() {
        let app = XCUIApplication.launchMac()
        let (parent, child) = openExpandedHome(in: app)
        let passport = element("task-row-fixture-en-renew-passport", in: app)

        app.pressKey(.delete, modifierFlags: .command)
        waitUntil("⌘⌫ deletes the task with its subtask", in: app) { !parent.exists && !child.exists }
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Renew passport"), "The next surviving row is selected")

        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the next surviving row", in: app) { !passport.exists }
        XCTAssertTrue(element("task-row-fixture-en-pack-gym-bag", in: app).exists, "Only that row is completed")
    }

    /// Move to Project… takes the subtask along: the same for an expanded parent that leaves
    /// its project.
    @MainActor
    func testMovingAnExpandedParentSelectsTheNextSurvivingRow() {
        let app = XCUIApplication.launchMac()
        let (parent, child) = openExpandedHome(in: app)
        let passport = element("task-row-fixture-en-renew-passport", in: app)

        app.pressKey("m", modifierFlags: [.command, .shift])  // Task › Move to Project…
        XCTAssertTrue(element("move-filter", in: app).waitForExistence(timeout: 5))
        app.typeText("Work")
        app.pressKey(.return, modifierFlags: [])
        waitUntil("The task left Home with its subtask", in: app) { !parent.exists && !child.exists }
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Renew passport"), "The next surviving row is selected")

        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the next surviving row", in: app) { !passport.exists }
    }

    /// Two rows selected with the keyboard, the last one an expanded parent: ⌘⌫ deletes
    /// both with the subtask, and Space completes the row below them.
    @MainActor
    func testDeletingSeveralRowsWithAnExpandedParentSelectsTheNextSurvivingRow() {
        let app = XCUIApplication.launchMac()
        let notes = element("task-row-fixture-en-stand-up-notes", in: app)
        let parent = element("task-row-fixture-en-long-title", in: app)
        let child = element("task-row-fixture-en-label-boxes", in: app)
        let call = element("task-row-fixture-en-tokyo-call", in: app)
        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        waitUntil("Today lists its tasks", in: app) { notes.exists && toggle.exists && call.exists }
        toggle.click()
        waitUntil("The parent shows its subtask", in: app) { child.exists }

        notes.click()
        XCTAssertTrue(wait(for: element("task-title-field", in: app), value: "Write stand-up notes"))
        app.pressKey(.downArrow, modifierFlags: .shift)
        XCTAssertTrue(
            app.staticTexts["2 Tasks Selected"].firstMatch.waitForExistence(timeout: 5), "Shift-↓ adds the parent to the selection")

        app.pressKey(.delete, modifierFlags: .command)
        waitUntil("⌘⌫ deletes both tasks and the subtask", in: app) { !notes.exists && !parent.exists && !child.exists }
        XCTAssertTrue(
            wait(for: element("task-title-field", in: app), value: "Call with the Tokyo office"),
            "The next surviving row is selected")

        app.pressKey(.space, modifierFlags: [])
        waitUntil("Space completes the next surviving row", in: app) { !call.exists }
    }

    /// File › Labels…: New Label… is in the sheet and opens the editor.
    @MainActor
    func testLabelsSheetOffersNewLabel() {
        let app = XCUIApplication.launchMac()
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        waitUntil("Today lists its tasks", in: app) { plumber.exists }

        let fileMenu = app.menuBars.menuBarItems["File"]
        fileMenu.click()
        let labels = fileMenu.menuItems["Labels…"]
        XCTAssertTrue(labels.waitForPresence(timeout: 5))
        labels.click()

        let newLabel = element("labels-new", in: app)
        waitUntil("The labels sheet offers New Label…", in: app) { newLabel.exists && newLabel.isHittable }
        newLabel.click()

        let name = element("structure-name-field", in: app)
        waitUntil("New Label… opens the editor", in: app) { name.exists }
    }

    // MARK: - Helpers

    /// AppKit can reopen the main window with the sidebar behind a system alert.
    /// Move only for the covered click, then leave room for the rows below it.
    @MainActor
    private func clickSidebarItem(_ id: String, in app: XCUIApplication) {
        let item = element(id, in: app)
        XCTAssertTrue(item.waitForPresence(timeout: 10))
        let window = app.windows.firstMatch
        let originalY = window.frame.minY
        if !item.isHittable { moveClearOfSystemAlert(window, in: app) }
        guard waitUntil("\(id) can be clicked", in: app, { item.exists && item.isHittable }) else { return }
        item.click()
        restore(window, toY: originalY, in: app)
    }

    @MainActor
    private func restore(_ window: XCUIElement, toY originalY: CGFloat, in app: XCUIApplication) {
        if abs(window.frame.minY - originalY) > 8 {
            dragWindow(window, toY: originalY, in: app) { abs($0.minY - originalY) <= 8 }
        }
    }

    /// Opens the Home project, expands "Sort through the boxes…" to show its only subtask,
    /// and selects it. The row below the two is "Renew passport".
    @MainActor
    private func openExpandedHome(in app: XCUIApplication) -> (parent: XCUIElement, child: XCUIElement) {
        clickSidebarItem("sidebar-project:fixture-en-project-home", in: app)
        let parent = element("task-row-fixture-en-long-title", in: app)
        let child = element("task-row-fixture-en-label-boxes", in: app)
        let passport = element("task-row-fixture-en-renew-passport", in: app)
        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        // Home has tasks Today doesn't: the shed is planned for later.
        let shed = element("task-row-fixture-en-paint-shed", in: app)
        waitUntil("Home lists its tasks", in: app) { shed.exists && toggle.exists && passport.exists }
        // The sidebar and the middle of the list can be covered independently.
        // Keep both row clicks clear, then restore the window for the next test.
        let window = app.windows.firstMatch
        let originalY = window.frame.minY
        defer { restore(window, toY: originalY, in: app) }
        if !toggle.isHittable || !parent.isHittable { moveClearOfSystemAlert(window, in: app) }
        guard waitUntil("The disclosure button can be clicked", in: app, { toggle.isHittable }) else {
            return (parent, child)
        }
        toggle.click()
        guard waitUntil("The expanded parent can be selected", in: app, { child.exists && parent.isHittable }) else {
            return (parent, child)
        }
        parent.click()
        let title = element("task-title-field", in: app)
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value BEGINSWITH %@", "Sort through the boxes"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, "The parent is selected")
        return (parent, child)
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
}
#endif
