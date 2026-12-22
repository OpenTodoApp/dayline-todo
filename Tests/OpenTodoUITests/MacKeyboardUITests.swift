#if os(macOS)
import XCTest

/// The command palette (⌘K) and Move to Project… (⇧⌘M) with key presses in the real window, on
/// the English fixture data (issue #47): Return runs nothing until a row is picked, the palette
/// schedules, prioritizes, moves and searches, Esc changes nothing, and the changes undo as one
/// step. The rules behind the rows are in `MacCommandPaletteTests`.
///
/// Only the check of Edit › Undo's name and one of the two tests of View › Favorites use the
/// pointer, to open the menu. Return on an empty filter is followed by typing: the text only
/// arrives in the filter if the sheet is still open, so no test waits a fixed time to see that
/// nothing happened.
///
/// The macOS CI job runs these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`,
/// docs/workflow.md, "macOS UI tests").
final class MacKeyboardUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - Command palette

    /// ⌘K and Return change nothing, also after typing and deleting the text. ↓ then picks the
    /// first row, Schedule › Today, and Return runs it.
    @MainActor
    func testPaletteReturnRunsNothingUntilARowIsPicked() {
        let app = XCUIApplication.launchMac()
        let milk = selectMilkInInbox(in: app)

        openPalette(for: "Buy milk", in: app)
        app.pressKey(.return, modifierFlags: [])
        pick("tomorrow", in: app)
        clearPaletteFilter(in: app)
        app.pressKey(.return, modifierFlags: [])
        app.pressKey(.downArrow, modifierFlags: [])
        waitUntil("↓ picks the first row: the palette is still open", in: app) { canRun(in: app) }
        XCTAssertTrue(milk.exists, "Neither Return scheduled the task")

        runPickedRow(in: app)
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "The task is scheduled and leaves the Inbox")
        assertUndoIsNamed("Undo Due Date Change", in: app)
        app.pressKey("2", modifierFlags: .command)  // View › Today
        XCTAssertTrue(milk.waitForExistence(timeout: 10), "The first row is Today")

        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "⌘Z takes it out of Today")
        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        XCTAssertTrue(milk.waitForExistence(timeout: 10), "It is in the Inbox again")
    }

    /// ⌘K, "tomorrow", Return: scheduled, undone and redone with the keyboard.
    @MainActor
    func testPaletteSchedulesWithUndoAndRedo() {
        let app = XCUIApplication.launchMac()
        let milk = selectMilkInInbox(in: app)

        openPalette(for: "Buy milk", in: app)
        pick("tomorrow", in: app)
        runPickedRow(in: app)
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "The scheduled task leaves the Inbox")

        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "⌘Z brings it back")
        app.pressKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "⇧⌘Z schedules it again")

        app.pressKey("3", modifierFlags: .command)  // View › Upcoming
        XCTAssertTrue(milk.waitForExistence(timeout: 10), "Upcoming lists it for tomorrow")
    }

    /// Typing picks Priority 1, ↓ goes on to Priority 2. Afterwards the keyboard is in the list
    /// again: ↓ selects the next task.
    @MainActor
    func testPaletteArrowPicksAnotherPriorityAndReturnsToTheList() {
        let app = XCUIApplication.launchMac()
        let milk = selectMilkInInbox(in: app)
        // The row's VoiceOver label reads the priority; Buy milk has none.
        XCTAssertFalse(milk.label.contains("Priority"))

        openPalette(for: "Buy milk", in: app)
        pick("priority", in: app)
        app.pressKey(.downArrow, modifierFlags: [])
        runPickedRow(in: app)
        waitUntil("Return runs the row ↓ picked", in: app) { milk.exists && milk.label.contains("Priority 2") }

        app.pressKey(.downArrow, modifierFlags: [])
        waitForValue(
            "Ideas for the weekend", of: element("task-title-field", in: app), "The keyboard is back in the list")

        assertUndoIsNamed("Undo Priority", in: app)
        app.pressKey("z", modifierFlags: .command)
        waitUntil("⌘Z removes the priority", in: app) { milk.exists && !milk.label.contains("Priority") }
        app.pressKey("z", modifierFlags: [.command, .shift])
        waitUntil("⇧⌘Z sets it again", in: app) { milk.exists && milk.label.contains("Priority 2") }
    }

    /// Esc with a row picked closes the palette, and the two tasks keep their priority and stay
    /// selected. The keyboard is in the list then: the next Esc clears the selection.
    @MainActor
    func testEscapeClosesThePaletteThenClearsTheSelection() {
        let app = XCUIApplication.launchMac()
        let milk = selectMilkInInbox(in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        let selected = extendSelectionToIdeas(in: app)
        let labels = [milk.label, ideas.label]

        openPalette(for: "2 Tasks Selected", in: app)
        pick("priority 1", in: app)
        app.pressKey(.escape, modifierFlags: [])
        waitForPaletteToClose(in: app)
        XCTAssertTrue(selected.exists, "Both tasks are still selected")
        XCTAssertEqual([milk.label, ideas.label], labels, "Esc runs nothing")

        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(selected.waitForNonExistence(timeout: 5), "Esc in the list clears the selection")
        openPalette(for: "No Task Selected", in: app)
    }

    /// Without a selection the palette still searches, and ↓ then selects the match.
    @MainActor
    func testPaletteSearchesWithoutASelection() {
        let app = XCUIApplication.launchMac()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let plumber = element("task-row-fixture-en-call-plumber", in: app)

        searchFromPalette("milk", in: app)
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "Search lists the match")
        XCTAssertTrue(plumber.waitForNonExistence(timeout: 5), "Only matches are listed")

        app.pressKey(.downArrow, modifierFlags: [])
        waitForValue("Buy milk", of: element("task-title-field", in: app), "The keyboard is in the results")
    }

    @MainActor
    private func hideSidebar(in app: XCUIApplication) {
        let sidebarRow = element("sidebar-inbox", in: app)
        XCTAssertTrue(sidebarRow.waitForPresence(timeout: 10))
        // Under a system alert the row would count as hidden.
        if !sidebarRow.isHittable { moveClearOfSystemAlert(app.windows.firstMatch, in: app) }
        waitUntil("The sidebar is shown", in: app) { sidebarRow.exists && sidebarRow.isHittable }
        app.pressKey("s", modifierFlags: [.command, .control])
        waitUntil("⌃⌘S hides the sidebar", in: app) { !(sidebarRow.exists && sidebarRow.isHittable) }
    }

    /// Both projects and both tasks have identical IDs. Only the title tells them apart.
    @MainActor
    func testViewMenuOpensTheOtherServersFavoriteWithTheSidebarHidden() {
        let app = launchWithHiddenSidebar()
        let sidebarRow = element("sidebar-inbox", in: app)
        for server in ["Beta", "Alpha"] {
            app.menuBars.menuBarItems["View"].click()
            let favorites = app.menuItems["Favorites"].firstMatch
            XCTAssertTrue(favorites.waitForExistence(timeout: 5))
            favorites.hover()
            let item = app.menuItems["Launch · " + server].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.click()
            let task = element("task-row-one", in: app)
            waitUntil("The favorite opened on " + server, in: app) {
                task.exists && task.label.contains(server + " only")
            }
            XCTAssertFalse(sidebarRow.exists && sidebarRow.isHittable, "The sidebar is still hidden on \(server)")
        }
        app.pressKey("s", modifierFlags: [.command, .control])
        waitUntil("⌃⌘S shows the sidebar again", in: app) { sidebarRow.exists && sidebarRow.isHittable }
    }

    /// The same with key presses only, from the menu bar (⌃F2) to Return. ↓ then selects the
    /// task of the server that was asked for, so the keyboard is in its list.
    @MainActor
    func testKeyboardOpensTheOtherServersFavoriteWithTheSidebarHidden() {
        let app = launchWithHiddenSidebar()
        let window = app.windows.firstMatch
        let sidebarRow = element("sidebar-inbox", in: app)
        let task = element("task-row-one", in: app)
        let title = element("task-title-field", in: app)

        for server in ["Beta", "Alpha"] {
            openFavoriteFromMenuBar(on: server, in: app)
            waitUntil("Launch on \(server) opens with nothing selected", in: app) {
                window.title.hasPrefix("Launch") && task.exists && task.label.contains(server + " only")
                    && !title.exists
            }
            // Pressed once: a second ↓ would hide that the first one went nowhere.
            app.pressKey(.downArrow, modifierFlags: [])
            waitForValue(server + " only", of: title, "The keyboard is in the list of Launch on \(server)")
            XCTAssertFalse(sidebarRow.exists && sidebarRow.isHittable, "The sidebar is still hidden on \(server)")
        }

        app.pressKey("s", modifierFlags: [.command, .control])
        waitUntil("⌃⌘S shows the sidebar again", in: app) { sidebarRow.exists && sidebarRow.isHittable }
    }

    /// With the sidebar hidden (⌃⌘S), ⌘1, ⇧↓ and ⌘K select two tasks and move both to Work as
    /// one undo step. The sidebar stays hidden until ⌃⌘S.
    @MainActor
    func testPaletteMovesSeveralTasksWithTheSidebarHidden() {
        let app = XCUIApplication.launchMac()
        hideSidebar(in: app)

        let milk = selectMilkInInbox(in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        extendSelectionToIdeas(in: app)

        openPalette(for: "2 Tasks Selected", in: app)
        pick("move work", in: app)
        runPickedRow(in: app)
        waitUntil("Both tasks leave the Inbox for Work", in: app) { !milk.exists && !ideas.exists }

        assertUndoIsNamed("Undo Move", in: app)
        app.pressKey("z", modifierFlags: .command)
        waitUntil("One ⌘Z moves both back", in: app) { milk.exists && ideas.exists }
        app.pressKey("z", modifierFlags: [.command, .shift])
        waitUntil("One ⇧⌘Z moves both again", in: app) { !milk.exists && !ideas.exists }

        let sidebarRow = element("sidebar-inbox", in: app)
        XCTAssertFalse(sidebarRow.exists && sidebarRow.isHittable, "The sidebar is still hidden")
        app.pressKey("s", modifierFlags: [.command, .control])
        waitUntil("⌃⌘S shows the sidebar again", in: app) { sidebarRow.exists && sidebarRow.isHittable }
    }

    // MARK: - Move to Project…

    /// ⇧⌘M and Return on an empty filter leave a task in its project, also after typing and
    /// deleting a name, and Esc closes the sheet. `MacShellUITests` moves an Inbox task, where a
    /// Return that took No Project would go unnoticed.
    @MainActor
    func testMoveSheetReturnAndEscapeLeaveTheTaskInItsProject() {
        let app = XCUIApplication.launchMac()
        let expense = element("task-row-fixture-en-expense-report", in: app)
        searchFromPalette("expense report", in: app)
        XCTAssertTrue(
            element("task-row-fixture-en-call-plumber", in: app).waitForNonExistence(timeout: 5),
            "Only matches are listed")
        XCTAssertTrue(expense.waitForExistence(timeout: 5))
        app.pressKey(.downArrow, modifierFlags: [])
        waitForValue("Submit expense report", of: element("task-title-field", in: app))
        XCTAssertTrue(expense.label.contains("Work"), "The row names its project: \(expense.label)")

        app.pressKey("m", modifierFlags: [.command, .shift])  // Task › Move to Project…
        let filter = element("move-filter", in: app)
        let move = element("move-confirm", in: app)
        waitUntil("⇧⌘M opens the sheet with nothing picked", in: app) {
            filter.exists && move.exists && !move.isEnabled
        }
        app.pressKey(.return, modifierFlags: [])
        app.typeText("Home")
        waitForValue("Home", of: filter, "The sheet is still open after Return")
        waitUntil("Typing picks Home", in: app) { move.exists && move.isEnabled }
        app.pressKey("a", modifierFlags: .command)
        app.pressKey(.delete, modifierFlags: [])
        waitUntil("An empty filter picks nothing", in: app) { move.exists && !move.isEnabled }
        app.pressKey(.return, modifierFlags: [])
        app.typeText("Home")
        waitForValue("Home", of: filter, "The sheet is still open after the second Return")

        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5), "Esc closes the sheet")
        XCTAssertTrue(expense.label.contains("Work"), "The task is still in Work: \(expense.label)")
        XCTAssertFalse(expense.label.contains("Home"), "Esc moves nothing: \(expense.label)")
    }

    // MARK: - Helpers

    /// The launch keeps the app's own restoration on (`resetsNavigation: false`), as in
    /// `MacWindowAccountUITests`: a switch builds the window's content again. With the reset that
    /// brings the sidebar back, and the app then leaves the keyboard alone.
    @MainActor
    private func launchWithHiddenSidebar() -> XCUIApplication {
        let app = XCUIApplication.launchMac(
            defaults: [
                "OpenTodoResetQuickAddDraft": "YES",
                "startPage.account:switch-qa-Alpha": "today",
                "startPage.account:switch-qa-Beta": "today",
            ],
            flags: ["--switching-fixture"], resetsNavigation: false)
        hideSidebar(in: app)
        return app
    }

    /// View › Favorites › Launch of `server` with key presses only. Favorites have no shortcut of
    /// their own, so without the sidebar the way there is ⌃F2, the system's "Move focus to the
    /// menu bar". Each step waits for the highlight, so Return runs no other command.
    @MainActor
    private func openFavoriteFromMenuBar(
        on server: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        func waitForHighlight(_ item: XCUIElement, _ what: String) {
            waitUntil(what, in: app, file: file, line: line) { item.exists && item.isSelected }
        }
        let menus = app.menuBars.menuBarItems
        // F2 (`NSF2FunctionKey`). A keyboard sets fn with every function key, and the system's
        // shortcut is stored with it.
        app.pressKey("\u{F705}", modifierFlags: [.control, .function])
        waitForHighlight(
            menus["Apple"].firstMatch,
            "⌃F2 goes to the menu bar (System Settings › Keyboard › Keyboard Shortcuts › Keyboard)")
        // Dayline, File, Edit, View
        for _ in 0..<4 { app.pressKey(.rightArrow, modifierFlags: []) }
        waitForHighlight(menus["View"].firstMatch, "→ goes on to View")

        app.pressKey(.downArrow, modifierFlags: [])  // Opens the menu.
        app.pressKey("f", modifierFlags: [])
        waitForHighlight(app.menuItems["Favorites"].firstMatch, "F goes to Favorites in the open menu")
        app.pressKey(.rightArrow, modifierFlags: [])
        // The fixture pins Alpha's project first.
        waitForHighlight(app.menuItems["Launch · Alpha"].firstMatch, "→ opens Favorites on its first row")
        if server != "Alpha" {
            app.pressKey(.downArrow, modifierFlags: [])
            waitForHighlight(app.menuItems["Launch · " + server].firstMatch, "↓ goes on to \(server)")
        }
        app.pressKey(.return, modifierFlags: [])
    }

    /// ⌘1 and ↓: the Inbox with its first task selected.
    @MainActor
    private func selectMilkInInbox(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        app.pressKey("1", modifierFlags: .command)  // View › Inbox, focuses the list
        waitUntil("The Inbox lists its tasks", in: app, file: file, line: line) { milk.exists }
        app.pressKey(.downArrow, modifierFlags: [])
        waitForValue("Buy milk", of: element("task-title-field", in: app), file: file, line: line)
        return milk
    }

    /// ⇧↓ from Buy milk. Returns the inspector's "2 Tasks Selected".
    @MainActor
    @discardableResult
    private func extendSelectionToIdeas(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        app.pressKey(.downArrow, modifierFlags: .shift)
        let selected = app.staticTexts["2 Tasks Selected"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), "⇧↓ selects the next task too", file: file, line: line)
        return selected
    }

    /// ⌘K: the palette names what it acts on, and nothing is picked.
    @MainActor
    private func openPalette(
        for target: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        app.pressKey("k", modifierFlags: .command)
        let filter = element("palette-filter", in: app)
        waitUntil("⌘K opens the palette", in: app, file: file, line: line) { filter.exists }
        let heading = element("palette-target", in: app)
        waitUntil("The palette's heading says “\(target)”", in: app, file: file, line: line) {
            // Which of the three holds a text depends on the element the Mac makes of it.
            heading.exists
                && [heading.label, heading.title, heading.value as? String ?? ""].contains { $0.contains(target) }
        }
        XCTAssertFalse(canRun(in: app), "Nothing is picked while the filter is empty", file: file, line: line)
    }

    /// Types `text` into the open palette, which picks its first match.
    @MainActor
    private func pick(
        _ text: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        app.typeText(text)
        waitForValue(
            text, of: element("palette-filter", in: app), "The palette is open and has the keyboard", file: file,
            line: line)
        waitUntil("“\(text)” picks a row", in: app, file: file, line: line) { canRun(in: app) }
    }

    @MainActor
    private func clearPaletteFilter(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        app.pressKey("a", modifierFlags: .command)
        app.pressKey(.delete, modifierFlags: [])
        let run = runButton(in: app)
        waitUntil("An empty filter picks nothing", in: app, file: file, line: line) { run.exists && !run.isEnabled }
    }

    /// Return on the picked row, which closes the palette.
    @MainActor
    private func runPickedRow(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.pressKey(.return, modifierFlags: [])
        waitForPaletteToClose(in: app, file: file, line: line)
    }

    @MainActor
    private func waitForPaletteToClose(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(
            element("palette-filter", in: app).waitForNonExistence(timeout: 5), "The palette closes", file: file,
            line: line)
    }

    /// ⌘2, which leaves no task selected, then ⌘K, `text` and Return.
    @MainActor
    private func searchFromPalette(
        _ text: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        app.pressKey("2", modifierFlags: .command)  // View › Today, focuses the list
        waitUntil("Today lists its tasks", in: app, file: file, line: line) { plumber.exists }
        openPalette(for: "No Task Selected", in: app, file: file, line: line)
        pick(text, in: app, file: file, line: line)
        runPickedRow(in: app, file: file, line: line)
    }

    /// Opens the Edit menu to read what Undo names, and closes it again.
    @MainActor
    private func assertUndoIsNamed(
        _ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        app.menuBars.menuBarItems["Edit"].click()
        XCTAssertTrue(
            app.menuItems[title].firstMatch.waitForExistence(timeout: 5), "Edit › Undo names the change", file: file,
            line: line)
        app.pressKey(.escape, modifierFlags: [])
    }

    /// The palette's Run button, enabled only while a row is picked.
    @MainActor
    private func runButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons["Run"].firstMatch
    }

    @MainActor
    private func canRun(in app: XCUIApplication) -> Bool {
        let run = runButton(in: app)
        return run.exists && run.isEnabled
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
