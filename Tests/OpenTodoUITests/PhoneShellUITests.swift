import XCTest

#if os(iOS)
/// iPhone flows on the English fixture data (WP-11, WP-18): the five tabs, complete
/// and undo from the bottom accessory, navigation paths kept per tab, a detail edit
/// with undo, the accessory off on a pushed detail, and Settings from the account
/// button.
final class PhoneShellUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCompleteAndUndoFromAccessory() {
        let app = launch()
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))

        // The checkmark sits at the leading edge of the row, 44 pt wide, inside the
        // 16 pt row inset; the rest of the row opens the detail.
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()

        let undo = app.buttons["undo-button"]
        waitForScreen("Completion replaces the row with its message, Undo and Add task", in: app) { screen in
            screen["task-row-fixture-en-call-plumber"] == nil
                && screen["undo-status-message"]?.label.hasPrefix("Completed: ") == true
                && screen["undo-button"] != nil && screen["quick-add-open"] != nil
        }
        guard waitForStableControl(undo, "Undo settles in the accessory", in: app) else { return }
        undo.tap()
        waitForScreen("Undo brings the task back, says so and offers Redo", in: app) { screen in
            screen["task-row-fixture-en-call-plumber"] != nil
                && screen["undo-status-message"]?.label.hasPrefix("Marked as not done: ") == true
                && screen["undo-button"] == nil && screen["redo-button"] != nil && screen["quick-add-open"] != nil
        }
        let redo = app.buttons["redo-button"]
        guard waitForStableControl(redo, "Redo settles in the accessory", in: app) else { return }
        redo.tap()
        waitForScreen("Redo completes the task again", in: app) { screen in
            screen["task-row-fixture-en-call-plumber"] == nil
                && screen["undo-button"] != nil && screen["redo-button"] == nil
        }
    }

    /// ⌘N on a hardware keyboard opens Quick Add for the list on screen (issue #413).
    @MainActor
    func testCommandNOpensQuickAdd() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch()
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForPresence(timeout: 10))

        typeShortcut("n", modifierFlags: .command, in: app)
        let title = element("quick-add-title", in: app)
        XCTAssertTrue(title.waitForPresence(timeout: 10), "Command-N opens Quick Add")

        // A hardware shortcut can leave the software keyboard hidden. Check that the
        // title is ready for typing and Cancel has settled in either keyboard mode.
        waitUntil("Command-N focuses the Quick Add title", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        let cancel = app.buttons["quick-add-cancel"].firstMatch
        guard waitForStableControl(cancel, "Cancel settles in Quick Add", in: app) else { return }
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertFalse(cancel.frame.intersects(keyboard.frame), "The keyboard does not cover Cancel")
        }
        cancel.tap()
        waitForScreen("Cancel closes Quick Add and returns to Today", in: app) { screen in
            screen["quick-add-title"] == nil && screen["task-row-fixture-en-call-plumber"] != nil
        }
        draftCleanup.draftWasDiscarded()
    }

    @MainActor
    func testCompleteThreeSelectedInboxTasksAndUndo() {
        let app = launch()
        selectTab("Inbox", in: app)
        let rows = ["buy-milk", "weekend-ideas", "print-photos"].map { element("task-row-fixture-en-\($0)", in: app) }
        XCTAssertTrue(rows[0].waitForPresence(timeout: 10))
        rows[0].press(forDuration: 1.2)
        let menuItem = NSPredicate(format: "identifier == %@ OR label == %@", "batch-select", "Select")
        let select = app.buttons.matching(menuItem).firstMatch
        XCTAssertTrue(select.waitForPresence(timeout: 5))
        select.tap()

        let done = app.buttons["batch-done"].firstMatch
        XCTAssertTrue(done.waitForPresence(timeout: 5), "Select opens the batch toolbar")
        for row in rows.dropFirst() {
            XCTAssertTrue(row.waitForPresence(timeout: 5))
            row.tap()
        }
        XCTAssertEqual(app.staticTexts["batch-selection-count"].label, "3 selected")

        app.buttons["batch-complete"].tap()
        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        for row in rows { XCTAssertTrue(row.waitForNonExistence(timeout: 5)) }

        undo.tap()
        for row in rows { XCTAssertTrue(row.waitForPresence(timeout: 5)) }
    }

    /// Select mode shows one bar: its own. The tab bar and the Add Task bar above it step
    /// aside until Done, so three glass bars no longer stack (audit E-15/H-6).
    @MainActor
    func testSelectModeShowsOneBar() {
        let app = launch()
        selectTab("Inbox", in: app)
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        let addTask = element("quick-add-open", in: app)
        XCTAssertTrue(addTask.waitForPresence(timeout: 5))
        XCTAssertTrue(app.tabBars.firstMatch.exists)

        row.press(forDuration: 1.2)
        let menuItem = NSPredicate(format: "identifier == %@ OR label == %@", "batch-select", "Select")
        let select = app.buttons.matching(menuItem).firstMatch
        XCTAssertTrue(select.waitForPresence(timeout: 5))
        select.tap()
        let done = app.buttons["batch-done"].firstMatch
        XCTAssertTrue(done.waitForPresence(timeout: 5), "Select opens the batch toolbar")
        waitUntil("The tab bar steps aside", in: app) {
            !(app.tabBars.firstMatch.exists && app.tabBars.firstMatch.isHittable)
        }
        waitUntil("Add Task steps aside", in: app) { !addTask.exists || !addTask.isHittable }

        tapSelectionDone(done, in: app)
        XCTAssertTrue(addTask.waitForPresence(timeout: 5), "Add Task comes back after Done")
        waitUntil("Selection closes and the tab bar comes back after Done", in: app) {
            !done.exists && app.tabBars.firstMatch.exists && app.tabBars.firstMatch.isHittable && addTask.isHittable
        }
    }

    @MainActor
    func testPlanTodayWithoutCalendarAccess() {
        let app = launch()
        // At AX5 only the first overdue rows are loaded. The planner needs any task.
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task-row-fixture-'")).firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        let more = app.buttons["list-more-menu"].firstMatch
        XCTAssertTrue(more.waitForPresence(timeout: 5))
        more.tap()
        let label = NSPredicate(format: "identifier == %@ OR label == %@", "plan-today", "Plan Today…")
        let plan = app.buttons.matching(label).firstMatch
        XCTAssertTrue(plan.waitForPresence(timeout: 5))
        plan.tap()
        let close = element("plan-today-close", in: app)
        XCTAssertTrue(close.waitForPresence(timeout: 5))
        XCTAssertFalse(element("plan-today-slot", in: app).exists)
        let explanation = element("plan-today-workload-only", in: app)
        for _ in 0..<5 {
            if explanation.waitForExistence(timeout: 1), explanation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(explanation.waitForPresence(timeout: 5))
        XCTAssertTrue(explanation.isHittable)
        let workload = XCTAttachment(screenshot: app.screenshot())
        workload.name = "Plan Today without calendar access"
        workload.lifetime = .keepAlways
        add(workload)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.waitForPresence(timeout: 5))
    }

    /// Select in the list's "…" menu starts with nothing selected: no action until a tap.
    @MainActor
    func testSelectFromTheListMenuStartsEmpty() {
        let app = launch()
        selectTab("Inbox", in: app)
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        let more = app.buttons["list-more-menu"].firstMatch
        XCTAssertTrue(more.waitForPresence(timeout: 5))
        more.tap()
        let menuItem = NSPredicate(format: "identifier == %@ OR label == %@", "list-select", "Select")
        let select = app.buttons.matching(menuItem).firstMatch
        XCTAssertTrue(select.waitForPresence(timeout: 5))
        select.tap()

        let done = app.buttons["batch-done"].firstMatch
        XCTAssertTrue(done.waitForPresence(timeout: 5), "Select opens the batch toolbar")
        let count = app.staticTexts["batch-selection-count"]
        XCTAssertEqual(count.label, "Select Tasks")
        let complete = app.buttons["batch-complete"]
        XCTAssertFalse(complete.isEnabled, "Nothing is selected yet")

        row.tap()
        XCTAssertEqual(count.label, "1 selected")
        XCTAssertTrue(complete.isEnabled)

        tapSelectionDone(done, in: app)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.exists, "Done leaves the tasks as they were")
    }

    /// The status message times out at the standard duration. Undo stays as a symbol beside the
    /// full Add Task control and names the change before it takes it back (issue #135).
    @MainActor
    func testUndoRemainsAfterStatusGoesAway() {
        let app = launch(keepsTransientUI: false)
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()

        let undo = app.buttons["undo-button"]
        // A separate query for Undo can consume the whole six-second status lifetime.
        waitForScreen("The accessory initially shows Undo and what changed", in: app) { screen in
            screen["undo-button"] != nil && screen["undo-status-message"] != nil
        }
        waitForScreen("The status goes away while Undo stays visible", in: app, timeout: 20) { screen in
            screen["undo-button"] != nil && screen["undo-status-message"] == nil
        }
        XCTAssertTrue(undo.isHittable, "Undo remains available after the status disappears")
        XCTAssertTrue(app.buttons["quick-add-open"].firstMatch.exists, "Add task is still available")
        XCTAssertFalse(row.exists, "The task stays completed")
        undo.tap()
        let names = NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Undo", "Completed: ")
        let confirm = app.buttons.matching(names).firstMatch
        XCTAssertTrue(confirm.waitForPresence(timeout: 5), "The symbol names the change first")
        XCTAssertFalse(row.exists, "One tap on the symbol undoes nothing")
        confirm.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo in the menu reopens the task")
    }

    /// At the largest text size the accessory's status leaves its one line for a bar above
    /// it, where it wraps (plan U2): the whole status is on screen, Undo carries it for
    /// VoiceOver, and Undo and Add task stay side by side in the accessory.
    @MainActor
    func testStatusWrapsAboveTheAccessoryAtLargestTextSize() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
        // Use the first Inbox row, as in the accessory snapshots. At AX5 Today can
        // leave its later rows outside the list's initial set of loaded cells.
        selectTab("Inbox", in: app)
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        scrollClearOfBottomBars(row, in: app)
        let checkmark = row.buttons.matching(identifier: "completion-button").firstMatch
        guard waitForStableControl(checkmark, "The checkmark settles after scrolling", in: app) else { return }
        checkmark.tap()

        let undo = app.buttons["undo-button"]
        let status = element("accessory-status-above", in: app)
        waitForScreen("The completed row gives way to the large status and Undo", in: app) { screen in
            screen["task-row-fixture-en-buy-milk"] == nil && screen["undo-status-message"] == nil
                && screen["accessory-status-above"]?.label == "Completed: Buy milk"
                && screen["undo-button"]?.value as? String == "Completed: Buy milk"
                && screen["quick-add-open"] != nil
        }
        guard waitForStableControl(undo, "Undo settles below the status", in: app) else { return }
        XCTAssertLessThanOrEqual(
            status.frame.maxY, undo.frame.minY + 1, "The status sits above the accessory (\(status.frame))")
        XCTAssertTrue(app.buttons["quick-add-open"].firstMatch.isHittable, "Add task stays next to Undo")
        undo.tap()
        waitForScreen("Undo restores the row and says what it took back", in: app) { screen in
            screen["task-row-fixture-en-buy-milk"] != nil && screen["undo-button"] == nil
                && screen["accessory-status-above"]?.label == "Marked as not done: Buy milk"
                && screen["redo-button"]?.value as? String == "Marked as not done: Buy milk"
        }
    }

    @MainActor
    func testFiveTabsAndUpcomingReachable() {
        let app = launch()
        for name in ["Inbox", "Today", "Upcoming", "Projects"] {
            XCTAssertTrue(tab(name, in: app).waitForPresence(timeout: 10), "\(name) is a tab")
        }

        selectTab("Upcoming", in: app)
        XCTAssertTrue(
            element("task-row-fixture-en-prepare-slides", in: app).waitForPresence(timeout: 5),
            "Upcoming lists tomorrow's task")
        XCTAssertTrue(element("upcoming-week-strip", in: app).exists, "The week strip sits under the title")

        selectTab("Today", in: app)
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForPresence(timeout: 5))
    }

    @MainActor
    func testAccessoryIsOffOnTaskDetail() {
        let app = launch()
        selectTab("Inbox", in: app)
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        let add = app.buttons["quick-add-open"].firstMatch
        XCTAssertTrue(add.waitForPresence(timeout: 5), "Lists show Add task")

        row.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForPresence(timeout: 5))
        XCTAssertTrue(add.waitForNonExistence(timeout: 5), "No accessory over the pushed detail (F4)")

        goBack(in: app)
        XCTAssertTrue(add.waitForPresence(timeout: 5), "Back on the list, Add task returns")
    }

    @MainActor
    func testAccountButtonOpensSettings() {
        let app = launch()
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 10), "Today has the account button")
        account.tap()

        // Sign Out is at the bottom of Account & Server (design review S-2).
        let accountPage = app.buttons["settings-page-account"].firstMatch
        XCTAssertTrue(accountPage.waitForPresence(timeout: 5), "Settings opens as a sheet")
        accountPage.tap()
        let signOut = app.buttons["settings-sign-out"].firstMatch
        XCTAssertTrue(signOut.waitForPresence(timeout: 5), "Account & Server has Sign Out")
        let host = "opentodo.example.com"
        let server = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", host, host))
        XCTAssertTrue(server.firstMatch.exists, "Settings names the server")

        // Sign Out closes Settings and asks first; cancelling keeps the account.
        signOut.tap()
        let confirm = app.buttons["signOut.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Signing out asks first")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            // A dialog without a Cancel button closes from a tap outside it.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(account.waitForExistence(timeout: 5), "Still signed in")

        // Every root screen has the button.
        for name in ["Inbox", "Upcoming", "Projects"] {
            selectTab(name, in: app)
            XCTAssertTrue(account.waitForPresence(timeout: 5), "\(name) has the account button")
        }
        account.tap()
        XCTAssertTrue(accountPage.waitForPresence(timeout: 5))
        app.buttons["settings-close"].firstMatch.tap()
        waitUntil("Close dismisses Settings", in: app) {
            !app.buttons["settings-page-account"].firstMatch.exists && account.isHittable
        }
    }

    @MainActor
    func testSwitchingTabsKeepsEachNavigationPath() {
        let app = launch()
        selectTab("Projects", in: app)
        let home = element("project-row-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForPresence(timeout: 10))
        home.tap()

        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        XCTAssertTrue(toggle.waitForPresence(timeout: 5))
        toggle.tap()
        let boxes = element("task-row-fixture-en-label-boxes", in: app)
        XCTAssertTrue(boxes.waitForPresence(timeout: 5))
        boxes.tap()
        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForPresence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Label the boxes")

        selectTab("Inbox", in: app)
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForPresence(timeout: 5))

        selectTab("Projects", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Projects still shows the pushed task")
        XCTAssertEqual(title.value as? String, "Label the boxes")

        goBack(in: app)
        XCTAssertTrue(boxes.waitForPresence(timeout: 5), "Back leads to the project")
    }

    /// Switching the workspace in the account menu closes the details the other tabs still had
    /// open, so neither returning to a tab nor switching back shows one again.
    @MainActor
    func testWorkspaceSwitchClosesDetailsInOtherTabs() {
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": "workspaces"])
        let title = element("task-title-field", in: app)
        let personal = [
            ("Today", "call-plumber"), ("Inbox", "buy-milk"), ("Upcoming", "book-table"),
        ]
        for (name, task) in personal {
            selectTab(name, in: app)
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("\(name) lists \(task)", in: app) { row.exists && row.isHittable }
            row.tap()
            waitUntil("\(name) opens the detail of \(task)", in: app) { title.exists && !row.exists }
        }

        selectTab("Projects", in: app)
        switchWorkspace(to: "team", named: "Team", in: app)
        waitUntil("Projects lists Team's project only", in: app) {
            element("project-row-fixture-en-project-work", in: app).exists
                && !element("project-row-fixture-en-project-home", in: app).exists
        }
        for (name, task) in [("Today", "expense-report"), ("Inbox", "plan-offsite"), ("Upcoming", "prepare-slides")] {
            selectTab(name, in: app)
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("\(name) is at its root with Team's tasks", in: app) { row.exists && row.isHittable }
            XCTAssertFalse(title.exists, "\(name) has no detail of the previous workspace")
            XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists, "\(name) has nothing to go back to")
        }

        selectTab("Projects", in: app)
        switchWorkspace(to: "personal", named: "Personal", in: app)
        for (name, task) in personal {
            selectTab(name, in: app)
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("\(name) lists \(task) again", in: app) { row.exists && row.isHittable }
            XCTAssertFalse(title.exists, "Switching back doesn't reopen the detail in \(name)")
        }
    }

    /// The fixtures forget the chosen workspace when the app quits, so the relaunch restores
    /// Team's navigation into Personal: the tab comes back, the task of Team doesn't.
    @MainActor
    func testRelaunchInAnotherWorkspaceDropsTheStoredDetail() {
        let scenario: KeyValuePairs = ["OpenTodoFixtureScenario": "workspaces"]
        let app = XCUIApplication.launchWithFixtures(defaults: scenario)
        selectTab("Projects", in: app)
        switchWorkspace(to: "team", named: "Team", in: app)
        selectTab("Inbox", in: app)
        let offsite = element("task-row-fixture-en-plan-offsite", in: app)
        waitUntil("The Inbox is Team's", in: app) { offsite.exists && offsite.isHittable }
        offsite.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }

        // As when the user swipes the app away: it leaves the foreground, then it is killed.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()

        let relaunched = XCUIApplication.launchWithFixtures(defaults: scenario, resetsNavigation: false)
        let milk = element("task-row-fixture-en-buy-milk", in: relaunched)
        waitUntil("The Inbox is restored, at its root and with Personal's tasks", in: relaunched) {
            milk.exists && milk.isHittable
        }
        XCTAssertFalse(element("task-title-field", in: relaunched).exists, "Team's task isn't restored")
        XCTAssertFalse(element("task-row-fixture-en-plan-offsite", in: relaunched).exists)
    }

    @MainActor
    func testDetailEditSavesImmediatelyAndUndoes() {
        let app = launch()
        selectTab("Inbox", in: app)
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()

        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForPresence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Buy milk")

        // Put the cursor after the text, then type; Return saves.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        title.typeText(" and bread\n")

        // The typed text first: on a loaded runner the keys can reach the app seconds
        // after typeText returns (TextValue.swift).
        waitForValue("Buy milk and bread", of: title)

        // The accessory is off on the detail; Undo is in its toolbar.
        let undo = app.buttons["undo-button"]
        XCTAssertTrue(undo.waitForPresence(timeout: 5), "The edit was saved and can be undone")

        undo.tap()
        waitForValue("Buy milk", of: title, "Undo restores the title")
    }

    // MARK: - Helpers

    /// XCTest can return an invalid hit point for the visible Done button in the
    /// selection bar. Tap its centre once the button is enabled and still on screen.
    @MainActor
    private func tapSelectionDone(_ done: XCUIElement, in app: XCUIApplication) {
        let screen = app.frame
        var previous: CGRect?
        let settled = waitUntil("Done settles on screen", in: app, timeout: 5) {
            guard let button = try? done.snapshot(), button.isEnabled,
                !button.frame.isEmpty, screen.contains(button.frame)
            else {
                previous = nil
                return false
            }
            defer { previous = button.frame }
            return previous == button.frame
        }
        guard settled else { return }
        done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// English fixture data on Today with empty paths, whatever an earlier run left behind.
    /// - Parameter keepsTransientUI: Whether the undo toast stays a minute, as in every
    ///   other UI test (``AppLaunchArguments``); `false` keeps the standard six seconds.
    @MainActor
    private func launch(keepsTransientUI: Bool = true) -> XCUIApplication {
        .launchWithFixtures(keepsTransientUI: keepsTransientUI)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        tab(name, in: app).tap()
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
