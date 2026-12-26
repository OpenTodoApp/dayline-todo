import XCTest

#if os(iOS)
/// The shell's regular-width layout (`WideSidebarLayout`, issue #314) on a device that
/// shows it: an iPad or an open iPhone Duo. On the English fixture data: the sidebar keeps
/// its rows while it scrolls, the system's button hides it and brings it back, a list's rows
/// stand beside it, a task's detail stands beside its list, and the circle completes a task
/// there.
///
/// Where the window is too narrow for the sidebar, the list and a task (an iPad in portrait,
/// the open Duo), the sidebar goes away while the task is open; showing it again closes the
/// task.
///
/// XCUITest cannot open a folded iPhone Duo, so a test that finds the tab bar turns the
/// device to landscape, where the largest iPhones have regular width too, and is skipped
/// when the layout still is not on screen (an iPhone that is compact both ways, the Duo
/// folded): `PhoneShellUITests` covers the tab bar's layout.
final class WideSidebarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    /// Two servers have the same Inbox task ID. Opening the inactive server's row
    /// must replace both the list and the detail in the split view.
    @MainActor
    func testCombinedListOpensTheOtherServersTask() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        // On a landscape iPhone the lazy list may not have made Today yet. The footer
        // stays pinned at every height.
        try requireWideSidebar(element("sidebar-help", in: app))
        guard openCombinedLists(in: app) else { return }
        let beta = element("combined-task-account:switch-qa-Beta-team-inbox", in: app)
        XCTAssertTrue(element("combined-new", in: app).waitForPresence(timeout: 8))
        // A full-screen swipe can start in the search toolbar in landscape.
        // Keep both ends of the drag inside the sheet's list.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        // A partly covered row still reports as hittable, but tapping its
        // centre can focus the floating search bar instead of opening the task.
        let search = app.searchFields.firstMatch
        for _ in 0..<6 {
            if beta.exists, beta.isHittable,
                !search.exists || !beta.frame.intersects(search.frame)
            {
                break
            }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
        }
        waitUntil("Beta's team task is visible", in: app) { beta.exists && beta.isHittable }
        XCTAssertTrue(beta.label.contains("Beta team only"))
        let lists = XCTAttachment(screenshot: app.screenshot())
        lists.name = "Wide combined lists"
        lists.lifetime = .keepAlways
        add(lists)
        beta.tap()
        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForPresence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Beta team only")
        let row = element("task-row-team-inbox", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 8))
        XCTAssertTrue(row.label.contains("Beta team only"))
    }

    /// The footer is pinned independently of the groups and their open state.
    @MainActor
    func testSidebarKeepsItsRowsWhileItScrolls() throws {
        let app = try launchWide()
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        let trash = element("wide-sidebar-trash", in: app)
        XCTAssertTrue(trash.isHittable)
        let bottom = trash.frame.midY
        let point = sidebarPoint(in: app)
        let archive = element("wide-group-archived", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        for _ in 0..<8 where !archive.isHittable { drag(from: point, by: -160) }
        XCTAssertTrue(archive.exists)
        XCTAssertNotEqual(archive.elementType, .button, "An empty group has no disclosure action")
        XCTAssertFalse(archive.label.isEmpty, "The empty group still has a spoken heading")
        XCTAssertTrue(element("wide-sidebar-completed", in: app).isHittable)
        XCTAssertTrue(element("sidebar-help", in: app).isHittable)
        XCTAssertEqual(trash.frame.midY, bottom, accuracy: 1)
        for _ in 0..<8 where !inbox.isHittable { drag(from: point, by: 160) }
        XCTAssertTrue(inbox.isHittable)
        XCTAssertTrue(home.exists)
        trash.tap()
        waitUntil("Trash opens", in: app) { trash.isSelected }
    }

    /// With the sidebar hidden, its rows are gone and the list stays, without a tab bar.
    /// Showing the sidebar again brings every row back.
    @MainActor
    func testHidingTheSidebarKeepsTheListAndBringsTheRowsBack() throws {
        let app = try launchWide()
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        let row = element("task-row-fixture-en-electricity-bill", in: app)

        try sidebarToggle(in: app).tap()
        waitUntil("The sidebar goes away", in: app) { !self.isOnScreen(home, in: app) }
        XCTAssertTrue(row.exists, "Today stays in the list column")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "The layout keeps the system's sidebar, not the iPhone's tabs")

        try sidebarToggle(in: app).tap()
        waitUntil("The sidebar comes back with its projects", in: app) { self.isOnScreen(home, in: app) }
        let inbox = element("wide-sidebar-inbox", in: app)
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), "The Inbox is back in the sidebar")
        // The sidebar creates rows lazily. Reveal the second project on a short landscape screen.
        let work = element("wide-sidebar-project-fixture-en-project-work", in: app)
        let point = sidebarPoint(in: app)
        for _ in 0..<4 where !isOnScreen(work, in: app) { drag(from: point, by: -160) }
        XCTAssertTrue(isOnScreen(work, in: app), "Work is back in the sidebar")
    }

    /// A list's rows start after the sidebar, and the circle completes the task: the row
    /// leaves and Undo brings it back.
    @MainActor
    func testRowsStandBesideTheSidebarAndCompleteFromTheCircle() throws {
        let app = try launchWide()
        let sidebarRow = element("wide-sidebar-today", in: app)
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let circle = row.buttons.matching(identifier: "completion-button").firstMatch
        let title = row.staticTexts["Pay the electricity bill"].firstMatch

        // The row's cell reaches under the floating sidebar (its background does); what
        // the row shows starts after the sidebar's rows.
        attach(
            "sidebar row \(sidebarRow.frame), task row \(row.frame), circle \(circle.frame), title \(title.frame)",
            named: "Frames beside the sidebar")
        // A flush circle still clears the sidebar row by its own 16–20 pt inset.
        // Measure the centre so the button's larger hit target doesn't affect the gap.
        // Allow 16 pt on either side of the divider plus the 12 pt circle radius.
        XCTAssertGreaterThanOrEqual(
            circle.frame.midX - sidebarRow.frame.maxX, 44,
            "The completion circle needs a margin inside the list column")
        XCTAssertTrue(circle.isHittable, "The circle can be tapped")

        circle.tap()
        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "Completing offers Undo in the Add Task bar")
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The completed task leaves Today")
        XCTAssertTrue(sidebarRow.exists, "The sidebar stays")

        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings the task back")
    }

    /// Changing lists keeps the completion circles in the same column, including
    /// under Upcoming's week strip. Compare centres to ignore the expanded hit areas.
    @MainActor
    func testCompletionCirclesStayAlignedAcrossLists() throws {
        let app = try launchWide()
        func circle(_ task: String) -> XCUIElement {
            element("task-row-fixture-en-\(task)", in: app)
                .buttons.matching(identifier: "completion-button").firstMatch
        }

        let today = circle("electricity-bill")
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        let centre = today.frame.midX
        for (list, task) in [("inbox", "buy-milk"), ("upcoming", "prepare-slides")] {
            let tab = element("wide-sidebar-\(list)", in: app)
            waitUntil("The \(list) sidebar row is ready", in: app) { tab.isHittable }
            tab.tap()
            let button = circle(task)
            waitUntil("The \(list) circle lines up with Today", in: app) {
                button.exists && abs(button.frame.midX - centre) <= 1
            }
        }
    }

    /// A task's detail opens beside its list: the row stays, the title starts after it, and
    /// another row replaces the task. Close Task leaves the list as it was.
    @MainActor
    func testTaskDetailOpensBesideTheSidebar() throws {
        let app = try launchWide()
        let sidebarRow = element("wide-sidebar-today", in: app)
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let rowTitle = row.staticTexts["Pay the electricity bill"].firstMatch
        rowTitle.tap()

        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists && title.isHittable }
        attach(
            "window \(app.frame), sidebar \(sidebarRow.exists ? "\(sidebarRow.frame)" : "hidden"), row \(rowTitle.frame), title \(title.frame)",
            named: "Detail frames beside the list")
        XCTAssertTrue(rowTitle.isHittable, "The list stays beside the detail")
        XCTAssertGreaterThan(
            title.frame.minX, rowTitle.frame.minX + 100,
            "The detail's title (\(title.frame)) starts after the list (\(rowTitle.frame))")
        if isOnScreen(sidebarRow, in: app) {
            XCTAssertGreaterThan(rowTitle.frame.minX, sidebarRow.frame.maxX, "The sidebar never covers the list")
        }

        // The second row stays visible even in a short landscape window.
        let other = element("task-row-fixture-en-renew-passport", in: app)
        other.staticTexts.firstMatch.tap()
        waitUntil("Another row replaces the open task", in: app) {
            title.exists && (title.value as? String)?.contains("passport") == true
        }

        closeTask(in: app)
        waitUntil("The detail closes", in: app) { !title.exists }
        XCTAssertTrue(row.exists, "Today stays")
        waitUntil("The sidebar is there again", in: app) { self.isOnScreen(sidebarRow, in: app) }
    }

    /// The iPad's menu commands (``PadCommands``): ⌘1 and ⌘2 show lists, ⌘F puts the cursor
    /// into the search field, ⌘D completes the open task and the next row opens, ⌥⌘I closes
    /// it. An iPhone has none of them, also at regular width: ⌘1 leaves its list alone.
    @MainActor
    func testKeyboardCommandsActOnTheListAndTheOpenTask() throws {
        let app = try launchWide()
        typeShortcut("1", modifierFlags: .command, in: app)
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            XCTAssertFalse(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 2))
            XCTAssertTrue(element("wide-sidebar-today", in: app).isSelected, "Today stays")
            return
        }
        waitUntil("The Inbox opens", in: app) {
            self.element("task-row-fixture-en-buy-milk", in: app).exists
        }
        typeShortcut("2", modifierFlags: .command, in: app)
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        waitUntil("Today opens", in: app) { row.exists }

        row.staticTexts["Pay the electricity bill"].firstMatch.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }
        typeShortcut("d", modifierFlags: .command, in: app)
        waitUntil("The completed task leaves Today and the next one opens", in: app) {
            !row.exists && title.exists && (title.value as? String)?.contains("electricity") == false
        }
        typeShortcut("i", modifierFlags: [.command, .option], in: app)
        waitUntil("The detail closes", in: app) { !title.exists }

        typeShortcut("f", modifierFlags: .command, in: app)
        waitUntil("Search has the keyboard", in: app) { app.searchFields.firstMatch.exists }
        app.typeText("milk")
        waitUntil("The typed word is searched", in: app) {
            (app.searchFields.firstMatch.value as? String) == "milk"
        }
    }

    /// After the title, the keyboard goes back to the list (audit E-4): Escape puts back the
    /// saved title, Return saves it, and either way the arrow keys move on through the list.
    /// Escape is ⌘. here, as on the Magic Keyboard, which has no Esc key: the simulator
    /// doesn't pass the Esc key on to a text field.
    @MainActor
    func testKeyboardReturnsToTheListAfterTheTitle() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The list keys of a hardware keyboard are tested on iPad")
        }
        let app = try launchWide()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.staticTexts["Pay the electricity bill"].firstMatch.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }

        title.tap()
        waitUntil("The title has the keyboard", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        // Use digits so autocorrection cannot replace a letter before the period.
        for key in ["4", ".", "5"] { app.typeKey(key, modifierFlags: []) }
        waitUntil("A period without Command edits the title", in: app) {
            (title.value as? String)?.contains("4.5") == true
        }
        typeShortcut(".", modifierFlags: .command, in: app)
        waitUntil("Escape puts back the saved title", in: app) {
            (title.value as? String) == "Pay the electricity bill"
                && (title.value(forKey: "hasKeyboardFocus") as? Bool) != true
        }
        try press(.down, in: app)
        waitUntil("The list has the keyboard: the next task opens", in: app) {
            title.exists && (title.value as? String)?.contains("passport") == true
        }

        title.tap()
        waitUntil("The title has the keyboard", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        app.typeText("45\n")
        waitUntil("Return saves the title", in: app) {
            (title.value as? String)?.contains("45") == true
                && (title.value(forKey: "hasKeyboardFocus") as? Bool) != true
        }
        try press(.up, in: app)
        waitUntil("The list has the keyboard: the task above opens", in: app) {
            title.exists && (title.value as? String)?.contains("electricity") == true
        }
    }

    /// Esc in the list closes the open task, as Close Task does: Esc in the title gives the
    /// keyboard back to the list, a second Esc closes the task.
    /// The title uses ⌘. because XCTest cannot send Escape to the text field;
    /// `ShellCommandsTests.escapeInTheList` covers the command behind both.
    @MainActor
    func testEscapeInTheListClosesTheOpenTask() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The list keys of a hardware keyboard are tested on iPad")
        }
        let app = try launchWide()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.staticTexts["Pay the electricity bill"].firstMatch.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }

        title.tap()
        waitUntil("The title has the keyboard", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        typeShortcut(".", modifierFlags: .command, in: app)
        waitUntil("The list has the keyboard again", in: app) {
            title.exists && (title.value(forKey: "hasKeyboardFocus") as? Bool) != true
        }
        try press(.escape, in: app)
        waitUntil("The detail closes", in: app) { !title.exists }
        XCTAssertTrue(row.exists, "Today stays")
    }

    /// The keyboard reaches the sidebar's groups (audit E-9). Below the closed Projects the
    /// down arrow stops on the Labels heading without leaving the shown list; the right arrow
    /// opens the labels, the left arrow closes them and the space bar opens them again. Back
    /// on Projects, the right arrow opens its projects.
    @MainActor
    func testKeyboardOpensTheSidebarGroups() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The sidebar keys of a hardware keyboard are tested on iPad")
        }
        let app = try launchWide()
        let projects = element("wide-sidebar-projects", in: app)
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        element("wide-group-projects", in: app).tap()
        XCTAssertTrue(home.waitForNonExistence(timeout: 5), "The projects close")
        projects.tap()
        waitUntil("Projects opens", in: app) {
            projects.isSelected && app.navigationBars["Projects"].exists
        }

        let labels = element("wide-group-labels", in: app)
        let errands = element("wide-sidebar-label-fixture-en-label-errands", in: app)
        XCTAssertFalse(errands.exists)
        try press(.down, in: app)
        waitUntil("The down arrow stops on the closed Labels heading", in: app) {
            labels.isSelected && labels.isEnabled && (labels.value as? String) == "Collapsed"
        }
        XCTAssertTrue(app.navigationBars["Projects"].exists, "The shown list stays")
        try press(.right, in: app)
        waitUntil("The right arrow opens the labels", in: app) { errands.exists }
        try press(.left, in: app)
        XCTAssertTrue(errands.waitForNonExistence(timeout: 5), "The left arrow closes them")
        try press(.space, in: app)
        waitUntil("The space bar opens them again", in: app) { errands.exists }

        try press(.up, in: app)
        waitUntil("The up arrow goes back to Projects", in: app) { projects.isSelected && !labels.isSelected }
        try press(.right, in: app)
        waitUntil("The right arrow opens the projects", in: app) { home.exists }
    }

    /// Select mode beside the sidebar shows one bar: the Add Task bar under the list steps
    /// aside until Done (audit E-15/H-6).
    @MainActor
    func testSelectModeShowsOneBar() throws {
        let app = try launchWide()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let addTask = element("quick-add-open", in: app)
        XCTAssertTrue(addTask.waitForExistence(timeout: 5))

        row.staticTexts["Pay the electricity bill"].firstMatch.press(forDuration: 1.2)
        let menuItem = NSPredicate(format: "identifier == %@ OR label == %@", "batch-select", "Select")
        let select = app.buttons.matching(menuItem).firstMatch
        XCTAssertTrue(select.waitForPresence(timeout: 5))
        select.tap()
        let done = app.buttons["batch-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Select opens the batch toolbar")
        waitUntil("Add Task steps aside", in: app) { !addTask.exists || !addTask.isHittable }

        done.tap()
        waitUntil("Add Task comes back after Done", in: app) { addTask.exists && addTask.isHittable }
    }

    /// Command is dimmed under the When sheet: while the detail's own When sheet covers the
    /// window, ⌘D and ⌘1 do nothing (docs/help/ipad-keyboard.md). Once the sheet is closed
    /// ⌘D completes the task again.
    @MainActor
    func testCommandIsDimmedUnderTheWhenSheet() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Only the iPad has the menu bar's commands")
        }
        let app = try launchWide()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.staticTexts["Pay the electricity bill"].firstMatch.tap()
        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }

        let when = element("task-detail-when", in: app)
        waitUntil("The When chip can be tapped", in: app) { when.exists && when.isHittable }
        when.tap()
        let picker = element("when-picker", in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The When chip opens the When sheet")

        try press(.commandD, in: app)
        try press(.command1, in: app)
        XCTAssertFalse(
            element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 2),
            "Inbox is dimmed under the sheet")
        XCTAssertTrue(picker.exists, "The sheet stays")

        app.buttons["when-cancel"].firstMatch.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "Cancel closes the sheet")
        XCTAssertTrue(row.exists, "Complete was dimmed under the sheet: the task is still in Today")
        XCTAssertTrue(element("wide-sidebar-today", in: app).isSelected, "Today stays")

        // The picker can leave the accessibility tree during dismissal. Use the
        // returning inspector before sending the positive control exactly once.
        guard waitForStableControl(when, "The inspector is interactive again", in: app) else { return }
        try press(.commandD, in: app)
        waitForScreen("Without the sheet ⌘D completes the task", in: app) { screen in
            screen["wide-sidebar-today"]?.isSelected == true
                && screen["task-row-fixture-en-call-plumber"] != nil
                && screen["task-row-fixture-en-electricity-bill"] == nil
        }
    }

    /// The detail's When sheet stays open while the window changes its width class: turning
    /// a large iPhone moves the detail from the tab's stack into the inspector and back, as
    /// Stage Manager and Split View do on iPad. Skipped where turning keeps the width class
    /// (an iPad, an iPhone that is compact both ways).
    @MainActor
    func testWhenSheetStaysOpenWhileTheLayoutChanges() throws {
        let app = XCUIApplication.launchWithFixtures()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Today shows its tasks after the launch")
        let sidebar = element("wide-sidebar-today", in: app)
        if sidebar.waitForExistence(timeout: 3) {
            throw XCTSkip("The window is wide either way")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        guard sidebar.waitForExistence(timeout: 5) else {
            throw XCTSkip("Turning keeps the compact width")
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(sidebar.waitForNonExistence(timeout: 5), "Portrait is compact again")

        row.staticTexts["Pay the electricity bill"].firstMatch.tap()
        let when = element("task-detail-when", in: app)
        waitUntil("The pushed detail shows its When chip", in: app) { when.exists && when.isHittable }
        when.tap()
        let picker = element("when-picker", in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The When chip opens the When sheet")

        // Landscape is the wide layout (checked above): the detail moves into the inspector.
        XCUIDevice.shared.orientation = .landscapeLeft
        waitUntil("The window turns", in: app) { app.frame.width > app.frame.height }
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The When sheet stays open in the wide layout")
        XCTAssertFalse(picker.waitForNonExistence(timeout: 3), "The When sheet doesn't close afterwards")

        XCUIDevice.shared.orientation = .portrait
        waitUntil("The window turns back", in: app) { app.frame.height > app.frame.width }
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The When sheet stays open in the tab bar's layout")
        XCTAssertFalse(picker.waitForNonExistence(timeout: 3), "The When sheet doesn't close afterwards")

        app.buttons["when-cancel"].firstMatch.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "Cancel closes the sheet")
        XCTAssertTrue(element("task-title-field", in: app).exists, "The detail stays")
    }

    /// Turning a large iPhone to portrait and back leaves the sidebar as it was: shown while nobody
    /// hid it, and hidden or shown as the system's button left it. Skipped where turning doesn't
    /// change the layout.
    @MainActor
    func testTurningKeepsTheSidebarsChoice() throws {
        let app = XCUIApplication.launchWithFixtures()
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 15), "Today shows its tasks after the launch")
        let sidebar = element("wide-sidebar-today", in: app)
        if sidebar.waitForExistence(timeout: 3) {
            throw XCTSkip("The window is wide either way")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        guard sidebar.waitForExistence(timeout: 5) else {
            throw XCTSkip("Turning keeps the compact width")
        }
        turnToPortraitAndBack(in: app)
        checkSidebar(isShown: true, "Nobody hid the sidebar", in: app)

        try sidebarToggle(in: app).tap()
        checkSidebar(isShown: false, "The button hides the sidebar", in: app)
        turnToPortraitAndBack(in: app)
        checkSidebar(isShown: false, "The sidebar stays hidden", in: app)

        try sidebarToggle(in: app).tap()
        checkSidebar(isShown: true, "The button shows the sidebar", in: app)
        turnToPortraitAndBack(in: app)
        checkSidebar(isShown: true, "The sidebar stays shown", in: app)
    }

    @MainActor
    private func turnToPortraitAndBack(in app: XCUIApplication) {
        XCUIDevice.shared.orientation = .portrait
        waitUntil("Portrait has the tab bar", in: app) { app.tabBars.firstMatch.exists }
        XCUIDevice.shared.orientation = .landscapeLeft
        waitUntil("Landscape has no tab bar", in: app) {
            app.frame.width > app.frame.height && !app.tabBars.firstMatch.exists
        }
    }

    /// The sidebar comes to be as expected and is still so after the split view's own animation.
    @MainActor
    private func checkSidebar(
        isShown: Bool, _ what: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let row = element("wide-sidebar-today", in: app)
        waitUntil(what, in: app, file: file, line: line) { self.isOnScreen(row, in: app) == isShown }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(isOnScreen(row, in: app), isShown, "\(what), also afterwards", file: file, line: line)
    }

    /// Compare Versions… (issue #27) is a sheet of the open task as well: like the When sheet
    /// above, it stays open with both versions while the layout changes, and Cancel keeps
    /// both. Skipped where turning doesn't change the layout.
    @MainActor
    func testNoteComparisonStaysOpenWhileTheLayoutChanges() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--fixture-note-conflict"])
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Today shows its tasks after the launch")
        let sidebar = element("wide-sidebar-today", in: app)
        if sidebar.waitForExistence(timeout: 3) {
            throw XCTSkip("The window is wide either way")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        guard sidebar.waitForExistence(timeout: 5) else {
            throw XCTSkip("Turning keeps the compact width")
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(sidebar.waitForNonExistence(timeout: 5), "Portrait is compact again")

        row.tap()
        let compare = app.buttons["note-draft-compare"].firstMatch
        XCTAssertTrue(compare.waitForPresence(timeout: 10), "Another device changed the note during editing")
        compare.tap()
        let cancel = app.buttons["note-draft-cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Compare Versions… opens the sheet")

        XCUIDevice.shared.orientation = .landscapeLeft
        waitUntil("The window turns", in: app) { app.frame.width > app.frame.height }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "The sheet stays open in the wide layout")
        XCTAssertFalse(cancel.waitForNonExistence(timeout: 3), "The sheet doesn't close afterwards")

        XCUIDevice.shared.orientation = .portrait
        waitUntil("The window turns back", in: app) { app.frame.height > app.frame.width }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "The sheet stays open in the tab bar's layout")
        XCTAssertFalse(cancel.waitForNonExistence(timeout: 3), "The sheet doesn't close afterwards")
        XCTAssertTrue(app.staticTexts["Water before breakfast"].firstMatch.exists, "The draft is still shown")
        XCTAssertTrue(app.staticTexts["Water after sunset"].firstMatch.exists, "The other version is still shown")

        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "Cancel closes the sheet")
        XCTAssertTrue(compare.waitForExistence(timeout: 5), "Both versions are kept")
    }

    /// A label chosen in the sidebar is the stored list of the next launch. The sidebar's
    /// labels load after the first layout, so for a moment the chosen tab is one the tab
    /// view does not have yet: the app starts all the same and shows the label's list.
    @MainActor
    func testRelaunchKeepsTheLabelChosenInTheSidebar() throws {
        let app = try launchWide()
        let label = element("wide-sidebar-label-fixture-en-label-errands", in: app)
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        let sidebar = sidebarPoint(in: app)
        let group = element("wide-group-labels", in: app)
        reveal(group, from: sidebar, in: app)
        XCTAssertTrue(group.isHittable)
        XCTAssertFalse(label.exists)
        group.tap()
        XCTAssertTrue(home.exists)
        // The sidebar creates the label only once it scrolls into view.
        reveal(label, from: sidebar, in: app)
        XCTAssertTrue(isOnScreen(label, in: app), "The sidebar lists the labels")
        label.tap()
        let title = app.navigationBars["Errands"].firstMatch
        waitUntil("The label's list opens", in: app) { title.exists || app.staticTexts["Errands"].exists }
        let today = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(today.waitForNonExistence(timeout: 5), "Today left the list column")

        // As when the user swipes the app away: it leaves the foreground, then it is killed.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()
        let relaunched = XCUIApplication.launchWithFixtures(resetsNavigation: false)

        let restored = element("wide-sidebar-label-fixture-en-label-errands", in: relaunched)
        waitUntil("The sidebar comes back with the label", in: relaunched) {
            restored.exists || element("wide-sidebar-today", in: relaunched).exists
        }
        XCTAssertEqual(relaunched.state, .runningForeground, "The app keeps running")
        XCTAssertFalse(
            element("task-row-fixture-en-electricity-bill", in: relaunched).waitForExistence(timeout: 3),
            "The label's list is restored, not Today")
    }

    /// Switching the workspace beside an open detail closes it and keeps Today; the Inbox's
    /// detail, out of sight, closes too, and switching back reopens neither.
    @MainActor
    func testWorkspaceSwitchClosesDetailsAndKeepsToday() throws {
        let app = try launchWide(defaults: ["OpenTodoFixtureScenario": "workspaces"])
        let title = element("task-title-field", in: app)
        let today = element("wide-sidebar-today", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        let work = element("wide-sidebar-project-fixture-en-project-work", in: app)
        for (list, task) in [(inbox, "buy-milk"), (today, "electricity-bill")] {
            showSidebar(in: app)
            waitUntil("The sidebar row above \(task) is ready", in: app) { list.isHittable }
            list.tap()
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("The list shows \(task)", in: app) { row.exists && row.isHittable }
            row.staticTexts.firstMatch.tap()
            waitUntil("The detail of \(task) opens", in: app) { title.exists }
        }
        // In a narrow window this closes Today's detail; the Inbox's is still on its path.
        showSidebar(in: app)
        waitUntil("The sidebar lists Home", in: app) { home.exists }

        switchWorkspace(to: "team", named: "Team", in: app)
        let report = element("task-row-fixture-en-expense-report", in: app)
        waitUntil("Today stays, at its root and with Team's tasks", in: app) {
            report.exists && !title.exists && work.exists && !home.exists
        }
        XCTAssertTrue(today.isSelected, "Every workspace has Today")
        inbox.tap()
        let offsite = element("task-row-fixture-en-plan-offsite", in: app)
        waitUntil("The Inbox is Team's", in: app) { offsite.exists }
        XCTAssertFalse(title.exists, "The Inbox doesn't reopen the previous workspace's detail")

        switchWorkspace(to: "personal", named: "Personal", in: app)
        for (list, task) in [(inbox, "buy-milk"), (today, "electricity-bill")] {
            list.tap()
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("The list shows \(task) again", in: app) { row.exists }
            XCTAssertFalse(title.exists, "Switching back doesn't reopen \(task)")
        }
    }

    /// A project belongs to one workspace: switching away from it opens the Inbox, and the
    /// Projects row then starts at its own list.
    @MainActor
    func testWorkspaceSwitchLeavesTheOpenProjectForTheInbox() throws {
        let app = try launchWide(defaults: ["OpenTodoFixtureScenario": "workspaces"])
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        let sidebar = sidebarPoint(in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        reveal(home, from: sidebar, in: app)
        home.tap()
        waitUntil("Home is open", in: app) { home.isSelected }

        switchWorkspace(to: "team", named: "Team", in: app)
        let offsite = element("task-row-fixture-en-plan-offsite", in: app)
        waitUntil("The Inbox opens with Team's task", in: app) { offsite.exists && inbox.isSelected }
        XCTAssertFalse(home.exists, "Home isn't in Team")

        let projects = element("wide-sidebar-projects", in: app)
        reveal(projects, from: sidebar, in: app)
        projects.tap()
        waitUntil("Projects starts at its own list", in: app) {
            projects.isSelected && element("project-row-fixture-en-project-work", in: app).exists
        }
    }

    // MARK: - Helpers

    private enum ListKey: String {
        case up, down, left, right, space, escape, commandD, command1
    }

    /// The CI helper keeps a simulator keyboard connected across list navigation.
    /// Local runs from Xcode still use XCTest. Never repeat a key on a timeout.
    @MainActor
    private func press(_ key: ListKey, in app: XCUIApplication) throws {
        if let folder = ProcessInfo.processInfo.environment["DAYLINE_KEYBOARD"] {
            let path = URL(fileURLWithPath: folder).appendingPathComponent("key")
            try key.rawValue.write(to: path, atomically: true, encoding: .utf8)
            waitUntil("Simulator delivered \(key)", in: app) { !FileManager.default.fileExists(atPath: path.path) }
            return
        }
        switch key {
        case .down: app.typeKey(.downArrow, modifierFlags: [])
        case .up: app.typeKey(.upArrow, modifierFlags: [])
        case .left: app.typeKey(.leftArrow, modifierFlags: [])
        case .right: app.typeKey(.rightArrow, modifierFlags: [])
        case .space: app.typeKey(" ", modifierFlags: [])
        case .escape: typeShortcut(".", modifierFlags: .command, in: app)
        case .commandD: typeShortcut("d", modifierFlags: .command, in: app)
        case .command1: typeShortcut("1", modifierFlags: .command, in: app)
        }
    }

    /// Launches on the fixtures and skips the test unless the regular-width layout shows.
    @MainActor
    private func launchWide(defaults: KeyValuePairs<String, String> = [:]) throws -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(defaults: defaults)
        XCTAssertTrue(
            element("task-row-fixture-en-call-plumber", in: app).waitForPresence(timeout: 15),
            "Today shows its tasks after the launch")
        let sidebarRow = element("wide-sidebar-today", in: app)
        try requireWideSidebar(sidebarRow)
        return app
    }

    @MainActor
    private func sidebarToggle(in app: XCUIApplication) throws -> XCUIElement {
        // The system's button. Its identifier is UIKit's; the label is the fallback.
        let toggle = app.buttons.matching(
            NSPredicate(format: "identifier == 'ToggleSidebar' OR label IN {'Show Sidebar', 'Hide Sidebar', 'Toggle Sidebar'}")
        ).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        return toggle
    }

    /// Brings the sidebar back where an open task took its place.
    @MainActor
    private func showSidebar(in app: XCUIApplication) {
        let row = element("wide-sidebar-today", in: app)
        guard !isOnScreen(row, in: app), let toggle = try? sidebarToggle(in: app) else { return }
        toggle.tap()
        waitUntil("The sidebar shows", in: app) { self.isOnScreen(row, in: app) && row.isHittable }
    }

    @MainActor
    private func closeTask(in app: XCUIApplication) {
        let close = app.buttons["wide-inspector-close"].firstMatch
        waitUntil("The detail can be closed", in: app) { close.exists && close.isHittable }
        close.tap()
    }

    /// A point of the sidebar that stays on screen while its rows scroll: the middle of
    /// the Today row as it stands after the launch.
    @MainActor
    private func sidebarPoint(in app: XCUIApplication) -> XCUICoordinate {
        let frame = element("wide-sidebar-today", in: app).frame
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
    }

    /// A partially visible row can report as hittable while its centre is under the pinned footer.
    @MainActor
    private func reveal(_ row: XCUIElement, from point: XCUICoordinate, in app: XCUIApplication) {
        let footer = element("wide-sidebar-trash", in: app)
        for _ in 0..<8 {
            if row.exists, row.isHittable, row.frame.maxY <= footer.frame.minY { return }
            drag(from: point, by: -120)
        }
        XCTAssertTrue(row.exists && row.isHittable)
    }

    /// Drags the sidebar's rows by `dy` points (negative: up), holding at the end so they
    /// do not glide on.
    @MainActor
    private func drag(from point: XCUICoordinate, by dy: CGFloat) {
        // An upward drag starts lower, so that it ends inside the sidebar too.
        let start = dy < 0 ? point.withOffset(CGVector(dx: 0, dy: 140)) : point
        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow,
            thenHoldForDuration: 0.3)
    }

    /// Whether `element` is in the hierarchy with its middle inside the window. The
    /// sidebar builds its rows lazily, so a row that is scrolled away may not exist.
    @MainActor
    private func isOnScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        let bounds = app.frame
        return frame.height > 0 && frame.midY > bounds.minY && frame.midY < bounds.maxY
            && frame.midX > bounds.minX && frame.midX < bounds.maxX
    }

    @MainActor
    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
